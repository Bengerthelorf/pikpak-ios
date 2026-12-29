#if !arch(wasm32)
import Foundation

enum FolderArtwork {
    static let limit = 3

    /// Keep only three candidates. Prefer media in this directory, then
    /// choose at most one representative from each nested directory.
    static func automatic(_ files: [CloudItem], nested: [String: FolderTotal] = [:]) -> [URL] {
        typealias Candidate = (rank: Int, date: Date, id: String, url: URL)
        var picks: [Candidate] = []
        for item in files {
            let media = item.kind == .image || item.kind == .video
            guard media || item.folder else { continue }
            let child = item.folder ? nested[item.id] : nil
            guard let image = child?.cover ?? item.thumbnail else { continue }
            let rank = item.folder ? 1 : 0
            let date = child?.latest ?? item.modified ?? item.created ?? .distantPast
            let candidate: Candidate = (rank, date, item.id, image)
            let insertion = picks.firstIndex { row in
                if rank != row.rank { return rank < row.rank }
                if date != row.date { return date > row.date }
                return item.id < row.id
            } ?? picks.count
            guard insertion < limit else { continue }
            if let same = picks.firstIndex(where: { $0.url == image }) {
                guard insertion <= same else { continue }
                picks.remove(at: same)
            }
            picks.insert(candidate, at: insertion)
            if picks.count > limit { picks.removeLast() }
        }
        return picks.map(\.url)
    }

    /// Resolve saved identifiers against the latest authoritative listing.
    /// An observed empty folder or a move out of the subtree clears stale art.
    static func resolve(_ folder: String, ids: [String], index: DriveIndex?, open: [String: [CloudItem]]) -> [URL] {
        let live = open[folder]
        if live?.isEmpty == true { return [] }
        var images = [URL]()
        for id in ids.prefix(limit) {
            var item = index?.snapshot.rows[id]
            if let changed = live?.first(where: { $0.id == id }) { item = changed }
            if item == nil { item = open.values.lazy.compactMap { $0.first { $0.id == id } }.first }
            guard let file = item, file.id != folder else { continue }
            var parent = file.parent
            var path = Set([file.id])
            var child = file
            var valid = true
            while true {
                if let listing = open[parent] {
                    guard let newest = listing.first(where: { $0.id == child.id }) else { valid = false; break }
                    if child.id == file.id { item = newest }
                }
                if parent == folder { break }
                guard !parent.isEmpty, path.insert(parent).inserted,
                      let next = index?.snapshot.rows[parent] ?? open.values.lazy.compactMap({ entries in
                          entries.first { $0.id == parent }
                      }).first, next.folder else { valid = false; break }
                child = next
                parent = next.parent
            }
            guard valid, let current = item else { continue }
            let url: URL?
            if current.folder {
                if let folderItems = open[current.id] {
                    url = automatic(folderItems, nested: index?.totals ?? [:]).first
                } else { url = index?.totals[current.id]?.cover ?? current.thumbnail }
            } else {
                url = current.kind == .video || current.kind == .image ? current.thumbnail : nil
            }
            if let url, !images.contains(url) { images.append(url) }
        }
        if !images.isEmpty { return images }
        if let live { return automatic(live, nested: index?.totals ?? [:]) }
        return index?.totals[folder]?.pictures ?? []
    }
}

/// Visible folders can show an initial preview before a full-drive index
/// exists. A bounded excerpt is never written as a complete directory listing.
actor CoverLoader {
    private var records = [String: (Date, Date?, [URL])]()
    private var active = 0
    private var generation = 0
    let client: PikPakClient
    init(client: PikPakClient) { self.client = client }

    func invalidate() { generation &+= 1; records.removeAll() }

    func load(_ folder: CloudItem) async throws -> [URL] {
        let current = generation
        guard folder.folder, folder.id.isIdentifier else { throw PikError.invalidInput }
        while active >= 3 { try await Task.sleep(for: .milliseconds(120)) }
        try Task.checkCancellation()
        guard generation == current else { throw CancellationError() }
        if let saved = records[folder.id], saved.1 == folder.modified, saved.0.timeIntervalSinceNow > -120 {
            return saved.2
        }
        active += 1
        defer { active -= 1 }
        let query = PikPakClient.listQuery(parent: folder.id, filters: Listing.folder(folder.id).filters)
            .map { $0.0 == "limit" ? ("limit", "36") : $0 }
        let reply = try await client.api("drive/v1/files", query: query)
        let rows = try reply["files"].requireList().prefix(36).map { try CloudItem($0, parent: folder.id) }
        try Task.checkCancellation()
        guard generation == current else { throw CancellationError() }
        let images = FolderArtwork.automatic(rows.filter { $0.parent == folder.id })
        if records.count >= 512 { records.removeAll(keepingCapacity: true) }
        records[folder.id] = (.now, folder.modified, images)
        return images
    }
}
#endif
