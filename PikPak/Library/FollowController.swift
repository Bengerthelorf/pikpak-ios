#if os(iOS)
import UIKit
import Combine
import UserNotifications

/// Subscriptions are per device and per account. Neither a vault import nor
/// choosing a new active account can silently turn on a different watch.
@MainActor
final class FollowController: ObservableObject {
    private weak var services: NativeServices?
    private let key: String
    private let disk: LocalFiles
    private let stateFile = "follow-status.json"
    private let notification = "PikPakFollowUpdates"
    private var worker: Task<Bool, Never>?
    @Published private(set) var routes = FollowRoutes()
    @Published private(set) var statuses = [UUID: FollowStatus]()
    @Published private(set) var busy = false
    @Published private(set) var scheduled = false
    @Published var error: String?

    init(services: NativeServices) {
        self.services = services
        key = "follow-routes." + services.namespace
        disk = services.disk
        do {
            routes = try Keychain.read(FollowRoutes.self, key: key) ?? FollowRoutes()
            let saved = try disk.read([UUID: FollowStatus].self, name: stateFile) ?? [:]
            let revisions = routes.revisions
            statuses = saved.filter { revisions.contains($0.key) }
        } catch { self.error = error.localizedDescription }
    }

    var unread: Int { statuses.values.reduce(0) { $0 + $1.additions.count } }
    func markRead(_ rev: UUID) {
        statuses[rev]?.read()
        persist()
        if unread == 0 { clearNotice() }
    }

    private func persist() {
        do { try disk.save(statuses, name: stateFile) }
        catch { self.error = error.localizedDescription }
    }

    private func edit(_ update: (inout FollowRoutes) throws -> Void) {
        guard let services, !services.closed, services.accounts?.current?.native === services else { return }
        do {
            var value = routes
            try update(&value)
            guard routes != value else { return }
            try Keychain.write(value, key: key)
            worker?.cancel()
            error = nil
            let revisions = value.revisions
            routes = value
            statuses = statuses.filter { revisions.contains($0.key) }
            if !value.alerts || unread == 0 { clearNotice() }
            persist()
            schedule()
        } catch { self.error = error.localizedDescription }
    }

    func prune(roots: Set<String>) {
        guard !Set(routes.domains.keys).isSubset(of: roots) else { return }
        edit { $0.domains = $0.domains.filter { roots.contains($0.key) } }
    }

    func watch(_ id: String, _ enabled: Bool) {
        edit { try $0.set(source: id, watching: enabled) }
        if enabled { startBaseline() }
    }

    func watch(_ route: WatchedShare) {
        edit { try $0.watch(route) }
        startBaseline()
    }

    func remove(_ route: WatchedShare) {
        edit { $0.shares.removeAll { $0.id == route.id } }
    }

    func setAlerts(_ enabled: Bool) async {
        do {
            if enabled {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge])
                guard granted else { error = L("请在系统设置中允许 PikPak 发送通知。"); return }
            }
            edit { $0.alerts = enabled }
        } catch { self.error = error.localizedDescription }
    }

    func schedule() {
        scheduled = false
        guard !routes.isEmpty, let services, !services.closed, services.accounts?.current?.native === services,
              services.accounts?.requiresUnlock == false else { ScheduledWork.cancel(.updates); return }
        do { try ScheduledWork.requestUpdates(); scheduled = true }
        catch { self.error = L("系统暂未接受后台任务。仍可在这里手动运行。") }
    }

    private func clearNotice() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notification])
        center.removeDeliveredNotifications(withIdentifiers: [notification])
    }

    private func post(_ count: Int) {
        guard count > 0, routes.alerts, UIApplication.shared.applicationState != .active,
              services?.accounts?.requiresUnlock == false else { return }
        let content = UNMutableNotificationContent()
        content.title = L("追更提醒")
        content.body = L("新增 %@ 个文件").replacingOccurrences(of: "%@", with: String(count))
        content.userInfo = ["destination": "updates"]
        content.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: notification, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func startBaseline() {
        guard !routes.isEmpty else { return }
        let prior = worker
        Task { [weak self] in
            _ = await prior?.value
            _ = await self?.run(manual: true)
        }
    }

    func cancel() { worker?.cancel() }
    func stop() async {
        scheduled = false
        ScheduledWork.cancel(.updates)
        worker?.cancel()
        _ = await worker?.value
        clearNotice()
    }

    @discardableResult
    func run(manual: Bool) async -> Bool {
        guard !busy, !routes.isEmpty, !Task.isCancelled, let services, let accounts = services.accounts,
              !services.closed, !accounts.locked, !accounts.transitioning, manual || !accounts.requiresUnlock,
              accounts.current?.native === services, let model = services.model else { return false }
        busy = true
        error = nil
        defer { busy = false; worker = nil }
        let request = routes
        let preferences = model.snapshot().library
        let task = Task { [self] () -> Bool in
            @MainActor func current() -> Bool {
                !Task.isCancelled && !services.closed && !accounts.locked && !accounts.transitioning &&
                    accounts.current?.native === services && routes == request && (manual || !accounts.requiresUnlock)
            }
            var added = 0
            var complete = true
            @MainActor func record(_ failure: Error, revision: UUID) {
                let unavailable: Bool
                switch failure as? PikError {
                case .denied, .unavailable, .service(404, _): unavailable = true
                default: unavailable = false
                }
                statuses[revision, default: FollowStatus()].failed(unavailable: unavailable)
                complete = false
            }
            // One independent failure must not prevent the other sources
            // from advancing their own complete snapshots.
            if !request.domains.isEmpty {
                do {
                    let previous = await services.repo.cachedIndex()?.snapshot
                    let index: DriveIndex
                    do { index = try await services.client.synchronize(previous: previous) }
                    catch PikError.service(_, "file_invalid_file_filters") where previous != nil {
                        index = try await services.client.synchronize(previous: nil)
                    }
                    guard current(), model.snapshot().library == preferences else { return false }
                    for (id, revision) in request.domains {
                        do {
                            let files = try FollowStatus.library(id, preferences: preferences, index: index)
                            guard current() else { return false }
                            added += statuses[revision, default: FollowStatus()].apply(files)
                        } catch {
                            guard current() else { return false }
                            record(error, revision: revision)
                        }
                    }
                    if manual && added > 0 && model.indexProgress == nil { model.ensureIndex() }
                } catch {
                    guard current() else { return false }
                    for revision in request.domains.values { record(error, revision: revision) }
                }
                persist()
            }
            let queue = request.shares.sorted {
                (statuses[$0.revision]?.checked ?? .distantPast) < (statuses[$1.revision]?.checked ?? .distantPast)
            }
            for route in queue {
                guard current() else { return false }
                do {
                    let snapshot = try await services.client.snapshot(route)
                    guard current() else { return false }
                    added += statuses[route.revision, default: FollowStatus()].apply(snapshot)
                } catch {
                    guard current() else { return false }
                    record(error, revision: route.revision)
                }
                persist()
            }
            guard current() else { return false }
            if !manual { post(added) }
            return complete
        }
        worker = task
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}
#endif
