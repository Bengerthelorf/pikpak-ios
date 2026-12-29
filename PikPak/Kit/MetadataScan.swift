#if !arch(wasm32)
import Foundation

/// One visible work may combine episodes and editions from several roots.
/// Each lookup may cover only files owned by the same directory policy.
struct MetadataQuery: Sendable {
    struct ID: Hashable, Sendable {
        let work: String
        let root: String
    }

    let work: Work
    let policy: FolderPolicy
    var id: ID { ID(work: work.id, root: work.root) }

    static func candidates(catalog: Catalog, index: DriveIndex, preferences: CatalogPreferences,
                           api: MetadataServices, retryAfter: [ID: Date] = [:], now: Date = .now) throws -> [MetadataQuery] {
        let roots = Set(preferences.roots.map(\.id))
        guard !roots.isEmpty else { return [] }
        var result = [MetadataQuery]()
        for work in catalog.works {
            try Task.checkCancellation()
            guard work.metadata == nil, !work.skipped, work.category != .unknown,
                  work.confident || (work.category == .restricted && api.keys.adultEnabled) else { continue }
            let lookup = api.forCategory(work.category)
            var groups = [String: [MediaPart]]()
            for part in work.parts {
                guard let file = index.snapshot.rows[part.id], file.parent == part.file.parent else { continue }
                let path = index.path(file)
                guard let owner = path.last(where: { roots.contains($0.id) })?.id ?? (roots.contains("") ? "" : nil) else { continue }
                let policy = preferences.policies[owner] ?? FolderPolicy()
                guard policy.automatic, path.allSatisfy({ !policy.excluded.contains($0.id) }),
                      policy.category != .restricted || work.category == .restricted else { continue }
                let binding = preferences.corrections[part.id]
                guard binding?.personal == nil, binding?.skipped != true, binding?.match == nil,
                      binding?.category != .restricted || work.category == .restricted else { continue }
                groups[owner, default: []].append(part)
            }
            for root in groups.keys.sorted() {
                let policy = preferences.policies[root] ?? FolderPolicy()
                guard policy.providers.contains(where: { lookup.allows($0, for: work.category) }) else { continue }
                var subset = work
                subset.root = root
                subset.parts = groups[root] ?? []
                let query = Self(work: subset, policy: policy)
                if let next = retryAfter[query.id], next > now { continue }
                result.append(query)
            }
        }
        return result
    }

    struct Response: Sendable {
        let query: MetadataQuery
        let entry: Metadata?
        let failed: Bool
    }

    func resolve(using api: MetadataServices) async throws -> Response {
        let lookup = api.forCategory(work.category)
        var failed = false
        for provider in policy.providers where lookup.allows(provider, for: work.category) {
            try Task.checkCancellation()
            do {
                let results = try await lookup.search(work.title, using: provider, series: work.episodic, year: work.year, exact: true)
                guard let match = MetadataServices.unique(results, title: work.title, year: work.year) else { continue }
                try Task.checkCancellation()
                let detail = try await lookup.detail(match)
                guard (detail.category == .restricted) == (work.category == .restricted),
                      work.year == nil || detail.year == nil || work.year == detail.year else { continue }
                try Task.checkCancellation()
                return Response(query: self, entry: detail, failed: false)
            } catch is CancellationError { throw CancellationError() }
            catch PikError.service(404, _) { continue }
            catch {
                try Task.checkCancellation()
                failed = true
            }
        }
        try Task.checkCancellation()
        return Response(query: self, entry: nil, failed: failed)
    }
}
#endif
