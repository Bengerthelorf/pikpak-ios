#if os(iOS)
import SwiftUI

@MainActor
final class SyncManager: ObservableObject {
    private weak var services: NativeServices?
    private let cacheKey: String
    private let vault: Vault
    private var access: VaultTicket?
    private var worker: Task<Void, Never>?
    private var scheduled: Task<Void, Never>?
    private var revision = UUID()
    private var imported = false
    private var changedWhileWorking = false

    @Published private(set) var mode: VaultMode?
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var history: [BackupHistory] = []
    @Published var error: String?
    @Published var removal: BackupRemoval?
    @Published private(set) var outcome: String?
    var encrypted: Bool { access?.encrypted ?? (mode == .encrypted) }

    init(services: NativeServices) {
        self.services = services
        cacheKey = "vault." + services.namespace
        vault = Vault(drive: services.client)
        do {
            if let saved = try Keychain.read(VaultTicket.self, key: cacheKey) {
                access = saved
                connected = true
                mode = saved.encrypted ? .encrypted : .plain
            }
        } catch { self.error = error.localizedDescription }
    }

    func cancel() {
        revision = UUID()
        removal = nil
        outcome = nil
        worker?.cancel()
        scheduled?.cancel()
        worker = nil
        scheduled = nil
        busy = false
        message = nil
        changedWhileWorking = false
    }

    func scheduleIfNeeded() {
        guard !imported, let services, let model = services.model, !services.closed, connected,
              model.syncState.automatic, !model.syncState.selected.isEmpty else {
            scheduled?.cancel()
            scheduled = nil
            return
        }
        if busy { changedWhileWorking = true; return }
        guard scheduled == nil else { return }
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            guard let self else { return }
            scheduled = nil
            guard !services.closed, services.accounts?.locked == false, model.syncState.automatic,
                  UIApplication.shared.applicationState == .active else { return }
            synchronize()
        }
    }

    private func start(_ title: String, work: @escaping @MainActor (NativeServices, Workspace) async throws -> Void) {
        guard !busy, let services, !services.closed, let model = services.model else { return }
        scheduled?.cancel()
        scheduled = nil
        let id = UUID()
        revision = id
        busy = true
        error = nil
        outcome = nil
        message = title
        worker = Task {
            defer {
                if id == revision {
                    busy = false
                    message = nil
                    worker = nil
                    if changedWhileWorking {
                        changedWhileWorking = false
                        scheduleIfNeeded()
                    }
                }
            }
            do { try await work(services, model) }
            catch {
                if !Task.isCancelled && !services.closed { self.error = error.localizedDescription }
            }
        }
    }

    func inspect() {
        guard !connected else { return }
        start(L("正在检查备份")) { [self] _, _ in
            let found = try await vault.mode()
            try Task.checkCancellation()
            mode = found
        }
    }

    func connect(password: String?) {
        guard let mode, !connected else { return }
        start(L("正在连接备份")) { [self] services, model in
            let ticket = try await vault.connect(expected: mode, password: password)
            try Task.checkCancellation()
            guard !services.closed else { throw PikError.ownerChanged }
            try Keychain.write(ticket, key: cacheKey)
            access = ticket
            connected = true
            self.mode = ticket.encrypted ? .encrypted : .plain
            if !ticket.encrypted { model.syncState.selected.remove(.services) }
            model.syncState.automatic = false
            services.persist()
            try await execute(services, model, ticket: ticket)
        }
    }

    func disconnect() {
        guard let services, let model = services.model else { return }
        cancel()
        do {
            try Keychain.delete(cacheKey)
            model.syncState.automatic = false
            model.syncState.selected.remove(.services)
            access = nil
            connected = false
            mode = nil
            history = []
            error = nil
            services.persist()
        } catch { self.error = error.localizedDescription }
    }


    func reviewRemoval() {
        removal = nil
        outcome = nil
        start(L("正在检查备份")) { [self] services, _ in
            let plan = try await vault.removalReview()
            try Task.checkCancellation()
            guard !services.closed, services.accounts?.locked == false else { throw PikError.ownerChanged }
            removal = plan
            if plan == nil { outcome = L("云盘中没有 iOS 备份。") }
        }
    }

    func trash(_ confirmed: BackupRemoval) {
        removal = nil
        start(L("正在核对备份")) { [self] services, model in
            try await vault.trash(confirmed) { [weak self] in
                guard let self else { throw PikError.ownerChanged }
                try await self.pauseForRemoval()
            }
            guard !services.closed, services.model === model else { throw PikError.ownerChanged }
            model.syncState = SyncConfiguration()
            services.persist()
            services.didChangeFiles(also: [""])
            outcome = L("已移到回收站。此设备已断开同步。")
            for area in SyncArea.allCases {
                let file = services.disk.root.appendingPathComponent("last-sync-" + area.rawValue + ".json")
                if FileManager.default.fileExists(atPath: file.path) {
                    try AppGroup.regular(file)
                    try FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    private func pauseForRemoval() throws {
        try Task.checkCancellation()
        guard let services, !services.closed, let model = services.model, services.accounts?.locked == false,
              services.accounts?.current === model else { throw PikError.ownerChanged }
        try Keychain.delete(cacheKey)
        model.syncState.automatic = false
        model.syncState.selected.remove(.services)
        scheduled?.cancel()
        scheduled = nil
        access = nil
        history = []
        mode = nil
        connected = false
        services.persist()
    }

    func synchronize(restore: BackupHistory? = nil) {
        guard let access else { return }
        start(L("正在同步")) { [self] services, model in
            try await execute(services, model, ticket: access, restore: restore)
        }
    }

    func loadHistory() {
        guard let access else { return }
        start(L("正在读取历史版本")) { [self] _, model in
            let versions = try await vault.history(access: access, selected: model.syncState.selected)
            try Task.checkCancellation()
            history = versions
        }
    }

    private func execute(_ services: NativeServices, _ model: Workspace, ticket: VaultTicket,
                         restore: BackupHistory? = nil) async throws {
        let selected = model.syncState.selected
        guard !selected.isEmpty else { throw PikError.invalidInput }
        if let restore, !selected.contains(restore.area) { throw PikError.denied }
        try await vault.verify(ticket)
        var conflicts = 0
        var problems = [String]()
        for area in SyncArea.allCases where selected.contains(area) && (restore == nil || area == restore?.area) {
            try Task.checkCancellation()
            guard !services.closed, services.accounts?.locked == false else { throw PikError.ownerChanged }
            guard model.syncState.selected.contains(area) else { throw PikError.stale }
            message = area.title
            do {
                let observed = SyncContent(state: model.snapshot(), keys: services.keys)
                let local = try await Task.detached { try observed.export(area) }.value
                let ledgerName = "last-sync-" + area.rawValue + ".json"
                let baseline = try services.disk.read(BackupLedger.self, name: ledgerName)
                try Task.checkCancellation()
                let result = try await vault.sync(area: area, access: ticket, local: local, baseline: baseline, restoring: restore)
                try Task.checkCancellation()
                guard !services.closed, model.syncState.selected.contains(area) else { throw PikError.stale }
                let update = result.change
                conflicts += update.conflicts.keys.count
                if update.document.records != local.records {
                    let current = SyncContent(state: model.snapshot(), keys: services.keys)
                    let live = try current.export(area)
                    let merged = update.document.retainingChanges(from: local, to: live)
                    if merged.records != live.records {
                        var changed = current
                        try changed.replace(area, with: merged)
                        try apply(changed, services: services, model: model)
                        try await services.flush()
                    }
                    if live != local { changedWhileWorking = true }
                }
                try Task.checkCancellation()
                try services.disk.save(BackupLedger(signature: ticket.signature, records: update.ledger), name: ledgerName)
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                problems.append(area.title + " · " + error.localizedDescription)
            }
        }
        guard !services.closed else { return }
        try Task.checkCancellation()
        if problems.isEmpty {
            if restore == nil { model.syncState.lastSync = .now }
            model.syncState.lastConflicts = conflicts
        } else { error = problems.joined(separator: "\n") }
        services.persist()
        if restore != nil { history = try await vault.history(access: ticket, selected: selected) }
    }

    func apply(_ content: SyncContent, services: NativeServices, model: Workspace) throws {
        guard !services.closed, services.model === model, services.accounts?.locked == false else { throw PikError.ownerChanged }
        imported = true
        defer { imported = false }
        if content.keys != services.keys { try services.saveKeys(content.keys) }
        if content.state != model.snapshot() {
            services.matches.cancel()
            model.apply(content.state)
        }
        services.persist()
    }
}
#endif
