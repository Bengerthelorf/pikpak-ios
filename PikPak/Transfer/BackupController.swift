#if os(iOS)
import UIKit
import Combine
import Network

/// Store the security-scoped bookmark and its destination atomically. Changing
/// either end pauses scheduling until the new transfer is explicitly confirmed.
@MainActor
final class BackupController: ObservableObject {
    private struct Configuration: Codable, Equatable {
        var source: BackupSource?
        var plan = BackupSchedule()
    }
    private weak var services: NativeServices?
    private let key: String
    private let disk: LocalFiles
    private let reportPath = "backup-report.json"
    private let receiptsPath = "backup-receipts.json"
    @Published private var saved = Configuration()
    @Published private(set) var report: BackupReport?
    @Published private(set) var pending = 0
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    @Published private(set) var scheduled = false
    private var worker: Task<BackupReport, Never>?

    var source: BackupSource? { saved.source }
    var plan: BackupSchedule { saved.plan }
    var ready: Bool { source != nil && plan.valid }

    init(services: NativeServices) {
        self.services = services
        key = "folder-backup." + services.namespace
        disk = services.disk
        do {
            saved = try Keychain.read(Configuration.self, key: key) ?? Configuration()
            report = try disk.read(BackupReport.self, name: reportPath)
            pending = try disk.read(FolderReceipts.self, name: receiptsPath)?.pending ?? 0
        } catch { self.error = error.localizedDescription }
    }

    func pick(_ url: URL) {
        guard !busy else { return }
        do {
            guard url.isFileURL, url.startAccessingSecurityScopedResource() else { throw PikError.denied }
            defer { url.stopAccessingSecurityScopedResource() }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw PikError.unsafeFile }
            let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            var next = saved
            next.source = BackupSource(id: UUID(), name: url.lastPathComponent, bookmark: bookmark)
            next.plan.enabled = false
            try save(next)
        } catch { self.error = error.localizedDescription }
    }

    func pick(_ album: AlbumChoice) throws {
        guard !busy, AlbumChoice.authorized, !album.id.isEmpty, album.id.utf8.count <= 1024 else { throw PikError.denied }
        var next = saved
        next.source = BackupSource(id: UUID(), name: album.name, bookmark: Data(), album: album.id)
        next.plan.enabled = false
        try save(next)
    }

    func forget() {
        guard !busy else { return }
        do {
            try Keychain.delete(key)
            saved = Configuration()
            schedule()
            try disk.save(FolderReceipts(), name: receiptsPath)
            pending = 0
            let path = disk.root.appendingPathComponent(reportPath)
            if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
            report = nil
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func set(_ plan: BackupSchedule) {
        guard !busy else { return }
        do {
            if plan.enabled {
                if source?.album != nil && !AlbumChoice.authorized { throw PikError.denied }
                guard let services, services.accounts?.requiresUnlock == false, plan.valid, source != nil else { throw PikError.denied }
            }
            var next = saved
            next.plan = plan
            if plan.target != saved.plan.target { next.plan.enabled = false }
            try save(next)
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ next: Configuration) throws {
        guard let services, !services.closed, services.accounts?.current?.native === services else { throw PikError.ownerChanged }
        try Keychain.write(next, key: key)
        saved = next
        error = nil
        schedule()
    }

    func review() {
        guard !busy else { return }
        do {
            var ledger = try disk.read(FolderReceipts.self, name: receiptsPath) ?? FolderReceipts()
            ledger.allowReview()
            try disk.save(ledger, name: receiptsPath)
            pending = 0
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func schedule() {
        scheduled = false
        guard ready, plan.enabled, let services, !services.closed,
              services.accounts?.current?.native === services, services.accounts?.requiresUnlock == false else {
            ScheduledWork.cancel(.backup)
            return
        }
        do { try ScheduledWork.requestBackup(plan); scheduled = true }
        catch { self.error = L("系统暂未接受后台任务。仍可在这里手动运行。") }
    }

    func cancel() { worker?.cancel() }
    func stop() async {
        scheduled = false
        ScheduledWork.cancel(.backup)
        worker?.cancel()
        _ = await worker?.value
    }

    @discardableResult
    func run(manual: Bool) async -> Bool {
        guard let services, !services.closed, !busy, let source, let target = plan.target,
              plan.enabled, !Task.isCancelled else { return false }
        busy = true
        error = nil
        let policy = plan
        let client = services.client
        let disk = self.disk
        let monitor = NWPathMonitor()
        let device = UIDevice.current
        let wasMonitoring = device.isBatteryMonitoringEnabled
        if policy.charging { device.isBatteryMonitoringEnabled = true }
        monitor.start(queue: DispatchQueue(label: "PikPak.backup.network"))
        defer {
            monitor.cancel()
            if policy.charging { device.isBatteryMonitoringEnabled = wasMonitoring }
            busy = false
            worker = nil
        }
        let gate: FolderBackup.Check = { @MainActor [weak services, weak self] in
            try Task.checkCancellation()
            guard let services, let accounts = services.accounts, accounts.current?.native === services,
                  !services.closed, self?.plan == policy, self?.source?.id == source.id else { throw BackupReason.disabled }
            if source.album != nil && !AlbumChoice.authorized { throw BackupReason.noAccess }
            let power = !policy.charging || device.batteryState == .charging || device.batteryState == .full
            let path = monitor.currentPath
            let wifi = path.usesInterfaceType(.wifi) && !path.isExpensive && !path.isConstrained
            let conditions = BackupConditions(active: !accounts.locked && !accounts.transitioning && !accounts.requiresUnlock,
                minute: BackupSchedule.minute(.now), powered: power, wifi: wifi, connected: path.status == .satisfied)
            try policy.check(conditions, manual: manual)
        }
        let work = Task { [weak self] () -> BackupReport in
            do {
                for _ in 0..<20 where monitor.currentPath.status != .satisfied {
                    try await Task.sleep(for: .milliseconds(100))
                }
                try await gate()
                let engine = FolderBackup(source: source.id, target: target, disk: disk)
                let conflict: FolderBackup.Conflict = { parent, name in
                    try await client.backupConflict(parent: parent, name: name)
                }
                let send: FolderBackup.Send = { path, name, parent in
                    try await client.upload(path, name: name, parent: parent, check: gate)
                }
                let update: FolderBackup.Progress = { @MainActor [weak self] value in self?.report = value }
                if let identifier = source.album {
                    let reader = AlbumReader(id: identifier, engine: engine)
                    return await engine.run(listing: { try await reader.listing($0) }, stage: {
                        try await reader.stage($0, output: $1, allowance: $2)
                    }, check: gate, conflict: conflict, send: send, progress: update)
                }
                var stale = false
                let root = try URL(resolvingBookmarkData: source.bookmark, options: [.withoutUI],
                                   relativeTo: nil, bookmarkDataIsStale: &stale)
                guard !stale, root.isFileURL, root.startAccessingSecurityScopedResource() else { throw BackupReason.noAccess }
                defer { root.stopAccessingSecurityScopedResource() }
                return await engine.run(in: root, check: gate, conflict: conflict, send: send, progress: update)
            } catch let reason as BackupReason { return BackupReport(reason: reason) }
            catch is CancellationError { return BackupReport(reason: .cancelled) }
            catch { return BackupReport(reason: .noAccess) }
        }
        worker = work
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !services.closed, services.accounts?.current?.native === services else { return false }
        report = result
        do {
            try disk.save(result, name: reportPath)
            pending = try disk.read(FolderReceipts.self, name: receiptsPath)?.pending ?? 0
        } catch { self.error = error.localizedDescription }
        if result.sent > 0, UIApplication.shared.applicationState == .active { services.didChangeFiles(also: [target]) }
        return result.reason != .failed && result.reason != .cancelled && result.reason != .noAccess
    }
}
#endif
