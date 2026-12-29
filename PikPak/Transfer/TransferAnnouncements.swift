#if os(iOS)
import ActivityKit
import SwiftUI
import UserNotifications

/// ActivityKit contains only aggregate values. The app never sends account
/// information or a signed download URL to the widget or notification center.
@MainActor
final class TransferAnnouncements {
    private typealias Live = Activity<TransferAttributes>
    private var live: Live?
    private var run = TransferRun()
    private var lastPulse = Date.distantPast
    private var suppressed = false
    private let notification = "PikPakTransfers"

    init() {
        // A live activity may have survived termination. The new queue will
        // create its own activity after the current account is unlocked.
        for old in Live.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func update(_ jobs: [TransferJob], scans: [DownloadWalk], preferences: AccountState) {
        let result = run.update(jobs, scans: scans)
        if result.pulse == nil {
            suppressed = false
            if preferences.transferAlerts == true, result.failed + result.completed > 0 {
                post(result)
            }
        }
        guard let pulse = result.pulse, preferences.liveTransfers == true,
              ActivityAuthorizationInfo().areActivitiesEnabled else {
            stopActivity()
            return
        }
        let content = ActivityContent(state: pulse, staleDate: Date.now.addingTimeInterval(90))
        if let live {
            if live.activityState == .dismissed || live.activityState == .ended {
                self.live = nil
                suppressed = true
                return
            }
            guard lastPulse.timeIntervalSinceNow < -3 else { return }
            lastPulse = .now
            Task { await live.update(content) }
        } else if !suppressed, UIApplication.shared.applicationState == .active {
            do {
                live = try Live.request(attributes: TransferAttributes(), content: content, pushType: nil)
                lastPulse = .now
            } catch {
                // Live Activities can be unavailable due to device restrictions
                // or the system's activity limit. Transfers must continue.
                suppressed = true
            }
        }
    }

    private func post(_ changes: TransferRun.Update) {
        guard UIApplication.shared.applicationState != .active else { return }
        let message = UNMutableNotificationContent()
        message.title = L("PikPak 传输")
        message.body = [L("已完成") + " " + String(changes.completed),
                        L("失败") + " " + String(changes.failed)].joined(separator: " · ")
        message.userInfo = ["destination": "transfers"]
        message.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: notification, content: message, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func stopActivity() {
        guard let live else { return }
        self.live = nil
        Task { await live.end(nil, dismissalPolicy: .immediate) }
    }

    func close() {
        stopActivity()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notification])
        center.removeDeliveredNotifications(withIdentifiers: [notification])
    }
}

struct TransferAlertSettings: View {
    @ObservedObject var model: Workspace
    @State private var denied = false
    @State private var requesting = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Toggle("在锁定屏幕显示传输进度", isOn: Binding(get: {
                model.state.liveTransfers == true
            }, set: { enabled in
                if enabled && !ActivityAuthorizationInfo().areActivitiesEnabled { denied = true }
                else { model.state.liveTransfers = enabled }
            }))
            Toggle("在灵动岛和锁定屏幕显示索引进度", isOn: Binding(get: {
                model.state.liveIndex != false && ActivityAuthorizationInfo().areActivitiesEnabled
            }, set: { enabled in
                if enabled && !ActivityAuthorizationInfo().areActivitiesEnabled { denied = true }
                else {
                    model.state.liveIndex = enabled
                    model.native?.refreshIndexActivity()
                }
            }))
            Toggle("传输完成或失败时通知", isOn: Binding(get: {
                model.state.transferAlerts == true
            }, set: { enabled in
                if !enabled { model.state.transferAlerts = false }
                else { authorize() }
            })).disabled(requesting)
            if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("打开系统设置") { openURL(url) }
            }
        } header: {
            Text("实时活动与通知")
        } footer: {
            Text("索引只显示已处理的项数和用时，传输显示任务数、进度和速度。应用在后台时，更新可能会延迟。")
        }
    }

    private func authorize() {
        requesting = true
        Task {
            defer { requesting = false }
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                model.state.transferAlerts = allowed
                denied = !allowed
            } catch { model.error = error.localizedDescription }
        }
    }
}
#endif
