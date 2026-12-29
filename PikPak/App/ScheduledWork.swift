#if os(iOS)
import UIKit
@preconcurrency import BackgroundTasks

/// One scheduler per process. The app delegate registers both handlers before
/// launch completes. The scene and either cold-launch handler share Accounts,
/// including its single session renewal and its account-switch barrier.
@MainActor
enum ScheduledWork {
    enum Kind: String, CaseIterable {
        case backup = "folder-backup"
        case updates = "follow-updates"
        var identifier: String { Keychain.domain + "." + rawValue }
    }

    static func register(accounts: Accounts) {
        for kind in Kind.allCases {
            _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: kind.identifier, using: .main) { task in
                Task { @MainActor in
                    let job = Task { @MainActor in
                        await accounts.restore()
                        guard !Task.isCancelled, !accounts.locked, !accounts.requiresUnlock,
                              !accounts.transitioning, let services = accounts.current?.native, !services.closed
                        else { return false }
                        switch kind {
                        case .backup:
                            services.folderBackup.schedule()
                            return await services.folderBackup.run(manual: false)
                        case .updates:
                            services.follows.schedule()
                            return await services.follows.run(manual: false)
                        }
                    }
                    task.expirationHandler = { job.cancel() }
                    let completed = await job.value
                    task.expirationHandler = nil
                    task.setTaskCompleted(success: completed && !job.isCancelled)
                }
            }
        }
    }

    static func cancel(_ kind: Kind) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: kind.identifier)
    }

    static func requestBackup(_ plan: BackupSchedule) throws {
        guard plan.enabled, let date = plan.next(after: Date.now.addingTimeInterval(3600)) else {
            cancel(.backup)
            return
        }
        let request = BGProcessingTaskRequest(identifier: Kind.backup.identifier)
        request.earliestBeginDate = date
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = plan.charging
        try BGTaskScheduler.shared.submit(request)
    }

    static func requestUpdates() throws {
        let request = BGAppRefreshTaskRequest(identifier: Kind.updates.identifier)
        request.earliestBeginDate = Date.now.addingTimeInterval(3600)
        try BGTaskScheduler.shared.submit(request)
    }
}
#endif
