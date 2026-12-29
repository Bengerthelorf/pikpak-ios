#if !arch(wasm32)
import Foundation

/// Track just this run. Previously completed downloads do not inflate a new
/// batch, and an empty queue due to pause or removal is not a completion.
struct TransferRun: Sendable {
    private var observed = Set<UUID>()
    private var walked = Set<UUID>()

    struct Update: Sendable, Equatable {
        var pulse: TransferPulse?
        var completed = 0
        var failed = 0
    }

    mutating func update(_ jobs: [TransferJob], scans: [DownloadWalk]) -> Update {
        let active = jobs.filter { $0.stage.active || $0.stage == .queued }
        observed.formUnion(active.map(\.id))
        let included = jobs.filter { observed.contains($0.id) }
        let finished = included.filter { $0.stage == .complete }
        let unfinished = scans.filter { !$0.paused }
        let pending = active.count + unfinished.count
        walked.formUnion(unfinished.map(\.id))
        let scanFailures = scans.filter { walked.contains($0.id) && $0.failure != nil }.count
        let failed = included.filter { $0.stage == .failed }.count + scanFailures
        guard pending > 0 else {
            observed.removeAll()
            walked.removeAll()
            let paused = included.contains { $0.stage == .paused } || scans.contains { $0.paused && $0.failure == nil }
            return Update(pulse: nil, completed: paused ? 0 : finished.count, failed: failed)
        }
        let measurable = active + finished
        let total = measurable.reduce(0.0) { $0 + Double(max(1, $1.total)) }
        let done = measurable.reduce(0.0) { $0 + max(0, $1.fraction) * Double(max(1, $1.total)) }
        let speed = active.reduce(0.0) { $0 + ($1.speed.isFinite ? max(0, $1.speed) : 0) }
        let pulse = TransferPulse(pending: pending, progress: min(1, done / max(1, total)),
                                  bytesPerSecond: Int64(min(1e15, speed)))
        return Update(pulse: pulse)
    }
}
#endif
