#if !arch(wasm32)
import Foundation

extension ServiceKeys {
    static let libraryLimits = [3, 6, 8, 12, 16]

    var libraryLimit: Int {
        get {
            guard let lookupLimit, Self.libraryLimits.contains(lookupLimit) else { return 6 }
            return lookupLimit
        }
        set { lookupLimit = Self.libraryLimits.contains(newValue) ? newValue : 6 }
    }

    var querySitesTogether: Bool {
        get { parallelSites ?? false }
        set { parallelSites = newValue }
    }
}

/// A budget is scoped to one scan. Automatic matching, including nested
/// requests to JSON or embedded sites, shares these slots. No account or
/// title is kept between runs. Unavailable sites don't block other hosts.
actor MetadataBudget {
    enum Lane: Equatable, Hashable, Sendable {
        case tmdb, codes, site(String)
    }

    private struct Waiting {
        let id: UUID
        let lane: Lane
        let continuation: CheckedContinuation<Void, Error>
    }

    private let siteLimit: Int
    private var active: [Lane: Int] = [:]
    private var totalSites = 0
    private var blocked = Set<Lane>()
    private var waiting: [Waiting] = []

    init(keys: ServiceKeys) {
        siteLimit = keys.libraryLimit
    }

    func perform<Value: Sendable>(_ lane: Lane, operation: @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard !blocked.contains(lane) else { throw PikError.unavailable }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiting.append(Waiting(id: id, lane: lane, continuation: continuation))
                schedule()
            }
        } onCancel: {
            Task { await self.withdraw(id) }
        }
        defer {
            active[lane, default: 1] -= 1
            if case .site = lane { totalSites -= 1 }
            schedule()
        }
        try Task.checkCancellation()
        do {
            let result = try await operation()
            try Task.checkCancellation()
            return result
        } catch {
            try Task.checkCancellation()
            if error is CatalogChallenge { blocked.insert(lane) }
            if let failure = error as? PikError {
                switch failure {
                case .denied, .signedOut, .service(401, _), .service(403, _), .service(429, _):
                    blocked.insert(lane)
                default: break
                }
            }
            throw error
        }
    }

    private func withdraw(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func available(_ lane: Lane) -> Bool {
        let count = active[lane] ?? 0
        switch lane {
        case .tmdb: return count < 6
        case .codes: return count < 1
        case .site: return count < siteLimit && totalSites < siteLimit
        }
    }

    private func schedule() {
        var pending = [Waiting]()
        for request in waiting {
            let lane = request.lane
            if blocked.contains(lane) {
                request.continuation.resume(throwing: PikError.unavailable)
            } else if available(lane) {
                active[lane, default: 0] += 1
                if case .site = lane { totalSites += 1 }
                request.continuation.resume()
            } else {
                pending.append(request)
            }
        }
        waiting = pending
    }
}

/// Query at most three enabled sites for the same title in parallel. Drain
/// each window in configured priority order, regardless of response timing.
/// The default width is one, so a conclusive match avoids all later sites.
enum MetadataSearch {
    static func sites<Site: Sendable>(
        _ sources: [Site], parallel: Bool, exact: Bool, title: String, year: Int?,
        fetch: @escaping @Sendable (Site) async throws -> [Metadata]
    ) async throws -> [Metadata] {
        let width = parallel ? 3 : 1
        var rows = [Metadata]()
        var failure: Error?
        for start in stride(from: 0, to: sources.count, by: width) {
            try Task.checkCancellation()
            let end = min(start + width, sources.count)
            let match: Metadata? = try await withThrowingTaskGroup(
                of: (Int, Result<[Metadata], Error>).self
            ) { group in
                for index in start..<end {
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            let candidates = try await fetch(sources[index])
                            try Task.checkCancellation()
                            return (index, .success(candidates))
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            try Task.checkCancellation()
                            return (index, .failure(error))
                        }
                    }
                }
                var buffered = [Int: Result<[Metadata], Error>]()
                var next = start
                for try await (index, result) in group {
                    try Task.checkCancellation()
                    buffered[index] = result
                    while let current = buffered.removeValue(forKey: next) {
                        switch current {
                        case .success(let candidates):
                            if exact, let entry = MetadataServices.unique(candidates, title: title, year: year) {
                                group.cancelAll()
                                return entry
                            }
                            rows.append(contentsOf: candidates)
                        case .failure(let error):
                            if !(failure is CatalogChallenge) { failure = error }
                        }
                        next += 1
                    }
                }
                return nil
            }
            try Task.checkCancellation()
            if let match { return [match] }
            if !exact && rows.count >= 100 { break }
        }
        try Task.checkCancellation()
        if rows.isEmpty, let failure { throw failure }
        return Array(rows.unique(by: \.id).prefix(100))
    }
}
#endif
