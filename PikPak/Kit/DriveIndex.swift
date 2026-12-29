import Foundation

struct IndexSnapshot: Sendable {
    var rows: [String: CloudItem]
    var cursor: String?
    var fullSync: Date
    var lastSync: Date
}

struct FolderTotal: Equatable, Sendable {
    var bytes: Int64 = 0
    var files: Int = 0
    var folders: Int = 0
    var latest: Date?
}

struct DriveIndex: Sendable {
    let snapshot: IndexSnapshot
    let children: [String: [CloudItem]]
    let totals: [String: FolderTotal]

    init(_ snapshot: IndexSnapshot) throws {
        let groups = Dictionary(grouping: snapshot.rows.values, by: \.parent)
        var visible: [String: CloudItem] = [:]
        var ordered = [""]
        var index = 0
        while index < ordered.count {
            let parent = ordered[index]
            index += 1
            for item in groups[parent] ?? [] {
                guard visible.updateValue(item, forKey: item.id) == nil else { throw PikError.malformed }
                if item.folder { ordered.append(item.id) }
            }
        }
        // Orphans after a trashed parent must never appear in searches or the library.
        var result = snapshot
        result.rows = visible
        self.snapshot = result
        self.children = groups.filter { $0.key.isEmpty || visible[$0.key]?.folder == true }
        var totals: [String: FolderTotal] = [:]
        for parent in ordered.reversed() {
            var total = FolderTotal()
            for item in groups[parent] ?? [] {
                let nested = totals[item.id]
                let size = nested?.bytes ?? item.bytes ?? 0
                let sum = total.bytes.addingReportingOverflow(size)
                guard !sum.overflow else { throw PikError.malformed }
                total.bytes = sum.partialValue
                total.files += nested?.files ?? 1
                total.folders += (nested?.folders ?? 0) + (item.folder ? 1 : 0)
                let stamp = nested?.latest ?? item.modified ?? item.created ?? .distantPast
                if stamp > total.latest ?? .distantPast { total.latest = stamp }
            }
            totals[parent] = total
        }
        self.totals = totals
    }

    func path(_ item: CloudItem) -> [CloudItem] {
        var path: [CloudItem] = []
        var id = item.parent
        while let parent = snapshot.rows[id], path.count <= snapshot.rows.count {
            path.append(parent)
            id = parent.parent
        }
        return path.reversed()
    }

    func descendants(of parent: String, excluding excluded: Set<String> = []) -> [CloudItem] {
        var result: [CloudItem] = []
        var pending = [parent]
        while let id = pending.popLast() {
            if excluded.contains(id) { continue }
            for file in children[id] ?? [] where !excluded.contains(file.id) {
                result.append(file)
                if file.folder { pending.append(file.id) }
            }
        }
        return result
    }

    func search(_ query: FileQuery) -> [CloudItem] {
        let candidates = query.folder.map { descendants(of: $0) } ?? Array(snapshot.rows.values)
        return candidates.filter { query.includes($0) }
    }

    func duplicates(in parent: String) -> [[CloudItem]] {
        let files = descendants(of: parent).filter { !$0.folder && $0.hash?.nonempty != nil && ($0.bytes ?? 0) > 0 }
        let groups = Dictionary(grouping: files) { "\($0.bytes ?? 0):\($0.hash ?? "")" }
        return groups.values.filter { $0.count > 1 }.map { group in
            group.sorted { ($0.created ?? .distantPast, $0.id) < ($1.created ?? .distantPast, $1.id) }
        }.sorted { ($0.first?.bytes ?? 0) > ($1.first?.bytes ?? 0) }
    }
}

struct FileQuery: Sendable, Hashable {
    var term = ""
    var folder: String?
    var kinds: Set<FileKind> = []
    var minimum: Int64?
    var maximum: Int64?
    var createdSince: Date?
    var createdBefore: Date?
    var modifiedSince: Date?
    var modifiedBefore: Date?
    var starred = false

    func includes(_ item: CloudItem) -> Bool {
        if !kinds.isEmpty && !kinds.contains(item.kind) { return false }
        if starred && !item.starred { return false }
        if let minimum, (item.bytes ?? -1) < minimum { return false }
        if let maximum, (item.bytes ?? .max) > maximum { return false }
        // Date ranges are half open. Calendar boundaries are computed by the UI in the user's time zone.
        if let createdSince, (item.created ?? .distantPast) < createdSince { return false }
        if let createdBefore, (item.created ?? .distantFuture) >= createdBefore { return false }
        if let modifiedSince, (item.modified ?? .distantPast) < modifiedSince { return false }
        if let modifiedBefore, (item.modified ?? .distantFuture) >= modifiedBefore { return false }
        return term.trimmed.isEmpty || item.name.localizedStandardContains(term.trimmed)
    }
}

#if !arch(wasm32)
extension PikPakClient {
    static func lowerBound(_ cursor: String) -> String? {
        // Preserve the API's literal fractional suffix and offset while
        // overlapping one second on its exclusive modified_time boundary.
        guard cursor.count >= 20, Date.cloud(cursor) != nil,
              let wall = Date.cloud(String(cursor.prefix(19)) + "Z") else { return nil }
        let before = wall.addingTimeInterval(-1).ISO8601Format()
        return String(before.prefix(19)) + String(cursor.dropFirst(19))
    }

    func synchronize(previous: IndexSnapshot?, progress: @Sendable (Int) -> Void = { _ in }) async throws -> DriveIndex {
        var filter: JSON = ["phase": ["eq": "PHASE_TYPE_COMPLETE"]]
        var rows: [String: CloudItem] = [:]
        var lastFull = Date()
        if let previous, previous.fullSync.timeIntervalSinceNow > -72 * 3600,
           let cursor = previous.cursor, let lower = Self.lowerBound(cursor) {
            rows = previous.rows
            filter["modified_time"] = ["gt": JSON(lower)]
            lastFull = previous.fullSync
        } else {
            filter["trashed"] = ["eq": false]
        }
        var page = PageCursor()
        var watermark: String?
        var count = 0
        let query = Self.listQuery(parent: "*", filters: filter)
        repeat {
            let result = try await api("drive/v1/files", query: query + page.query)
            guard result["partial"].flag != true, result["truncated"].flag != true else { throw PikError.malformed }
            let batch = try result["files"].requireList()
            for data in batch {
                let id = try data["id"].required().validID()
                if data["trashed"].flag == true {
                    rows.removeValue(forKey: id)
                } else {
                    guard data["parent_id"] != .null else { throw PikError.malformed }
                    let item = try CloudItem(data)
                    rows[id] = item
                }
            }
            let stamp = result["sync_time"].text
            guard let date = Date.cloud(stamp), date >= (watermark.flatMap(Date.cloud) ?? .distantPast) else {
                throw PikError.malformed
            }
            watermark = stamp
            count += batch.count
            progress(count)
            try page.advance(result)
        } while page.more
        try checkActive()
        return try DriveIndex(IndexSnapshot(rows: rows, cursor: watermark, fullSync: lastFull, lastSync: Date()))
    }

    func traverse(_ root: String, progress: @Sendable (Int) -> Void = { _ in }) async throws -> [CloudItem] {
        var queue = [root]
        var seen: Set<String> = [root]
        var items = [CloudItem]()
        while let parent = queue.popLast() {
            let listing = try await files(.folder(parent))
            for file in listing {
                guard seen.insert(file.id).inserted else { throw PikError.malformed }
                if file.folder { queue.append(file.id) }
                items.append(file)
            }
            progress(items.count)
        }
        return items
    }
}

actor DriveRepository {
    let client: PikPakClient
    let files: LocalFiles
    private var index: DriveIndex?
    private var generation = 0
    private var latest: [Listing: UUID] = [:]
    private struct Visit: Hashable, Sendable {
        let listing: Listing
        let generation: Int
    }
    private let visits = SharedWork<Visit, [CloudItem]>(limit: 2)
    private var recent = [Listing: (time: ContinuousClock.Instant, rows: [CloudItem])]()
    private var sync: Task<DriveIndex, Error>?
    // Observe the shared worker, including cache preloads and duplicate scans.
    // A nil count ends the activity on success, cancellation or failure.
    private nonisolated let changes = AsyncStream<Int?>.makeStream(bufferingPolicy: .bufferingNewest(4))
    nonisolated var indexUpdates: AsyncStream<Int?> { changes.stream }
    private var loaded = false

    init(client: PikPakClient, files: LocalFiles) {
        self.client = client
        self.files = files
    }

    func cachedIndex() -> DriveIndex? {
        if !loaded {
            loaded = true
            if let snapshot = try? files.read(IndexSnapshot.self, name: "index.json", cached: true) {
                index = try? DriveIndex(snapshot)
            }
        }
        return index
    }

    func cached(_ listing: Listing) -> [CloudItem]? {
        guard case .folder(let parent) = listing else { return nil }
        let name = files.listingName(parent)
        let indexed = cachedIndex()
        if let saved = try? files.cache.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey]),
           let date = saved.contentModificationDate, date >= (indexed?.snapshot.lastSync ?? .distantPast),
           let recent = try? files.read([CloudItem].self, name: name, cached: true) { return recent }
        guard let index = indexed, index.totals[parent] != nil else { return nil }
        return index.children[parent] ?? []
    }

    /// Navigation may reuse a short-lived result. Explicit refresh and edits
    /// always go to the server, superseding any older listing.
    func list(_ listing: Listing, ifNeeded: Bool = false) async throws -> [CloudItem] {
        try Task.checkCancellation()
        if ifNeeded {
            let visit = Visit(listing: listing, generation: generation)
            if let previous = recent[listing], ContinuousClock.now - previous.time < .seconds(20) {
                return previous.rows
            }
            return try await visits.value(for: visit) {
                try await self.load(visit)
            }
        }
        return try await load(Visit(listing: listing, generation: generation))
    }

    private func load(_ visit: Visit) async throws -> [CloudItem] {
        guard visit.generation == generation else { throw CancellationError() }
        try Task.checkCancellation()
        let listing = visit.listing
        recent[listing] = nil
        let token = UUID()
        latest[listing] = token
        defer { if latest[listing] == token { latest[listing] = nil } }
        let rows = try await client.files(listing)
        try Task.checkCancellation()
        guard latest[listing] == token else { throw CancellationError() }
        let now = ContinuousClock.now
        recent = recent.filter { now - $0.value.time < .seconds(20) }
        if recent.count >= 6, let oldest = recent.min(by: { $0.value.time < $1.value.time }) { recent[oldest.key] = nil }
        recent[listing] = (now, rows)
        if case .folder(let parent) = listing {
            try? files.save(rows, name: files.listingName(parent), cached: true)
        }
        return rows
    }

    func invalidate() {
        generation &+= 1
        latest.removeAll()
        recent.removeAll()
        sync?.cancel()
        sync = nil
        changes.continuation.yield(nil)
    }

    func clear(directoriesOnly: Bool = false) throws {
        invalidate()
        index = nil
        loaded = true
        if directoriesOnly {
            let fm = FileManager.default
            for entry in try fm.contentsOfDirectory(at: files.cache, includingPropertiesForKeys: nil) {
                let name = entry.lastPathComponent
                if name == "index.json" || (name.hasPrefix("listing-") && name.hasSuffix(".json")) {
                    try fm.removeItem(at: entry)
                }
            }
        } else { try files.clearCache() }
    }

    func synchronize(full: Bool = false, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> DriveIndex {
        if let sync { return try await sync.value }
        let previous = full ? nil : cachedIndex()?.snapshot
        let version = generation
        let updates = changes.continuation
        updates.yield(0)
        let report: @Sendable (Int) -> Void = { count in
            guard !Task.isCancelled else { return }
            updates.yield(count)
            progress(count)
        }
        let work = Task {
            defer {
                if self.generation == version {
                    self.sync = nil
                    updates.yield(nil)
                }
            }
            let result: DriveIndex
            do {
                result = try await self.client.synchronize(previous: previous, progress: report)
            } catch {
                try Task.checkCancellation()
                switch error {
                case PikError.service(_, "file_invalid_file_filters") where previous != nil:
                    result = try await self.client.synchronize(previous: nil, progress: report)
                case PikError.malformed:
                    let items = try await self.client.traverse("", progress: report)
                    let snapshot = IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }),
                                                 cursor: nil, fullSync: .now, lastSync: .now)
                    result = try DriveIndex(snapshot)
                default: throw error
                }
            }
            guard self.generation == version else { throw CancellationError() }
            try Task.checkCancellation()
            try self.files.save(result.snapshot, name: "index.json", cached: true)
            self.loaded = true
            self.recent.removeAll()
            self.index = result
            return result
        }
        sync = work
        return try await work.value
    }

    func scanDuplicates(in parent: String, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [[CloudItem]] {
        let current = try await synchronize()
        let version = generation
        var snapshot = current.snapshot
        let candidates = current.descendants(of: parent).filter { !$0.folder && ($0.bytes ?? 0) > 0 }
        let groups = Dictionary(grouping: candidates, by: \.bytes).values.filter { $0.count > 1 }
        let unknown = groups.flatMap { $0 }.filter { $0.hash == nil }
        for (n, item) in unknown.enumerated() {
            try Task.checkCancellation()
            let info = try await client.details(item.id).item
            guard version == generation, info.bytes == item.bytes, info.parent == item.parent else { throw PikError.stale }
            snapshot.rows[item.id]?.hash = info.hash
            progress(n + 1, unknown.count)
        }
        let updated = try DriveIndex(snapshot)
        try files.save(snapshot, name: "index.json", cached: true)
        index = updated
        return updated.duplicates(in: parent)
    }
}
#endif

#if !arch(wasm32)
extension IndexSnapshot: Codable {}
extension FileQuery: Codable {}
#endif
