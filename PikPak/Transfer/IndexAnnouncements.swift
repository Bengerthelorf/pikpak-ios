#if os(iOS)
import ActivityKit
import UIKit

/// One local ActivityKit session per shared drive index task, independent
/// of transfers. The service supplies a count but no reliable total.
@MainActor
final class IndexAnnouncements {
    private typealias Live = Activity<IndexAttributes>
    private var live: Live?
    private var started: Date?
    private var lastUpdate = Date.distantPast
    private var dismissed = false
    private var pending: Task<Void, Never>?

    init() {
        for previous in Live.activities {
            Task { await previous.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func update(processed: Int?, enabled: Bool) {
        guard let processed, enabled else { close(); return }
        if started == nil { started = .now }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { close(); return }
        pending?.cancel()
        pending = nil
        let state = IndexPulse(processed: processed)
        let content = ActivityContent(state: state, staleDate: Date.now.addingTimeInterval(90))
        if let live {
            if live.activityState == .dismissed || live.activityState == .ended {
                self.live = nil
                dismissed = true
                return
            }
            // Send the most recent count even when the next network page is slow.
            let delay = max(0, lastUpdate.timeIntervalSinceNow + 2)
            pending = Task { [weak self] in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, let self, self.live?.id == live.id else { return }
                self.lastUpdate = .now
                await live.update(content)
            }
        } else if !dismissed, let started, UIApplication.shared.applicationState == .active {
            do {
                live = try Live.request(attributes: IndexAttributes(started: started),
                                        content: content, pushType: nil)
                lastUpdate = .now
            } catch {
                // System activity limits must not stop an index refresh.
                dismissed = true
            }
        }
    }

    func close() {
        pending?.cancel()
        pending = nil
        started = nil
        dismissed = false
        guard let live else { return }
        self.live = nil
        Task { await live.end(nil, dismissalPolicy: .immediate) }
    }
}
#endif
