#if !arch(wasm32)
import Foundation

/// Bound concurrent work, share a result across visible consumers, and retire
/// the underlying request as soon as the last consumer leaves the screen.
actor SharedWork<Key: Hashable & Sendable, Value: Sendable> {
    private struct Job {
        let id = UUID()
        let operation: @Sendable () async throws -> Value
        var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
        var task: Task<Void, Never>?
    }
    private var jobs: [Key: Job] = [:]
    private var queue = [Key]()
    private var running = 0
    private let limit: Int

    init(limit: Int) { self.limit = max(1, limit) }

    func value(for key: Key, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let waiter = UUID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                if jobs[key] == nil {
                    jobs[key] = Job(operation: operation)
                    queue.append(key)
                }
                jobs[key]?.waiters[waiter] = continuation
                startWaiting()
            }
        } onCancel: {
            Task { await self.cancel(key, waiter: waiter) }
        }
        try Task.checkCancellation()
        return result
    }

    private func startWaiting() {
        while running < limit && !queue.isEmpty {
            let key = queue.removeFirst()
            guard let job = jobs[key] else { continue }
            running += 1
            let id = job.id, operation = job.operation
            jobs[key]?.task = Task {
                let result: Result<Value, Error>
                do {
                    try Task.checkCancellation()
                    result = .success(try await operation())
                } catch { result = .failure(error) }
                running -= 1
                if jobs[key]?.id == id, let done = jobs.removeValue(forKey: key) {
                    for waiter in done.waiters.values { waiter.resume(with: result) }
                }
                startWaiting()
            }
        }
    }

    private func cancel(_ key: Key, waiter: UUID) {
        guard let target = jobs[key]?.waiters.removeValue(forKey: waiter) else { return }
        target.resume(throwing: CancellationError())
        guard jobs[key]?.waiters.isEmpty == true else { return }
        jobs.removeValue(forKey: key)?.task?.cancel()
        queue.removeAll { $0 == key }
    }

    func cancelAll() {
        for job in jobs.values {
            job.task?.cancel()
            for waiter in job.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
        jobs.removeAll()
        queue.removeAll()
    }
}
#endif
