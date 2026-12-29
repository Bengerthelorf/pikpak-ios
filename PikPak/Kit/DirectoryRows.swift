#if !arch(wasm32)
import Foundation

/// A single immutable snapshot feeds both grid and list. SwiftUI can update
/// selection, scroll position or progress without sorting every file again.
struct DirectoryRows: Sendable {
    struct Request: Equatable, Sendable {
        let revision: Int
        let listing: Listing?
        let filter: DirectoryFilter
        let layout: DirectoryLayout
        let foldersFirst: Bool
        let statistics: Bool
    }
    let request: Request
    let files: [CloudItem]
    let groups: (keys: [String], items: [String: [CloudItem]])
    let ranks: [String: Int]

    static func prepare(_ request: Request, items: [CloudItem], index: DriveIndex?,
                        annotations: [String: Annotation]) async throws -> Self {
        try Task.checkCancellation()
        let filter = request.filter, term = filter.term.trimmed
        let layout = request.layout, stats = request.statistics ? index : nil
        var rows = items
        if !filter.isEmpty {
            switch filter.scope {
            case .directory: break
            case .cloud: rows = Array(index?.snapshot.rows.values ?? [:].values)
            case .descendants:
                let folder: String
                if let location = filter.location { folder = location.id }
                else if case .folder(let id) = request.listing { folder = id }
                else { folder = "" }
                rows = index?.descendants(of: folder) ?? []
            }
        }
        let criteria = filter.criteria
        if !term.isEmpty || criteria != FileQuery() {
            rows = try rows.filter { file in
                try Task.checkCancellation()
                guard criteria.includes(file) else { return false }
                if term.isEmpty || file.name.localizedStandardContains(term) { return true }
                guard let note = annotations[file.id] else { return false }
                return note.note.localizedStandardContains(term) || note.tags.contains { $0.localizedStandardContains(term) }
            }
        }
        try Task.checkCancellation()
        // Recents have no listing and retain their playback order.
        if request.listing != nil {
            rows = try layout.sort.sortedCancellable(rows, descending: layout.descending,
                                                    foldersFirst: request.foldersFirst, index: stats)
        }
        try Task.checkCancellation()
        let groups = layout.grouping.sections(rows, index: stats)
        var ranks = [String: Int]()
        if !layout.grid {
            ranks.reserveCapacity(rows.count)
            for key in groups.keys {
                for item in groups.items[key] ?? [] { ranks[item.id] = ranks.count }
            }
        }
        try Task.checkCancellation()
        return Self(request: request, files: rows, groups: groups, ranks: ranks)
    }
}
#endif
