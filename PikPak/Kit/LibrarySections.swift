import Foundation

/// Sections retain the current collection's membership and version filters.
/// The Apple target supplies locale-specific bucket indices from UIKit.
struct LibrarySection: Identifiable, Sendable {
    let id: Int
    let title: String?
    let works: [Work]

    struct PosterLine: Identifiable, Sendable {
        let id: String
        let items: [Work]
    }

    func lines(columns: Int) -> [PosterLine] {
        works.chunks(max(1, columns)).compactMap { slice in
            guard let first = slice.first else { return nil }
            return PosterLine(id: first.id, items: Array(slice))
        }
    }

    static func grouped(_ works: [Work], headings: [String], index: (Work) -> Int) -> [Self] {
        let groups = Dictionary(grouping: works) { work in
            let section = index(work)
            return headings.indices.contains(section) ? section : headings.count
        }
        return groups.keys.sorted().compactMap { key in
            guard let entries = groups[key], !entries.isEmpty else { return nil }
            let label = headings.indices.contains(key) ? headings[key] : "#"
            return Self(id: key, title: label, works: entries)
        }
    }
}
