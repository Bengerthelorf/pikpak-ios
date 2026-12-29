#if !arch(wasm32)
import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// A projection for Files. No thumbnails, URLs, tokens, tags or playback history.
struct ProviderDocument: Codable, Equatable, Sendable, Identifiable {
    static let maximumBytes: Int64 = 32 << 20
    let id: String
    let parent: String
    let name: String
    let sourceName: String
    let folder: Bool
    let bytes: Int64?
    let created: Date?
    let modified: Date?
    let hash: String?

    init?(_ item: CloudItem, occupied: inout Set<String>) {
        guard item.id.isIdentifier, item.parent.isEmpty || item.parent.isIdentifier,
              item.name.isSafeName, !item.name.hasPrefix("."),
              item.folder || item.bytes.map({ (0...Self.maximumBytes).contains($0) }) == true else { return nil }
        id = item.id
        parent = item.parent
        sourceName = item.name
        folder = item.folder
        bytes = item.folder ? nil : item.bytes
        created = item.created
        modified = item.modified
        hash = item.hash.flatMap { $0.isIdentifier ? $0 : nil }
        var candidate = item.name
        var counter = 1
        while !occupied.insert(candidate.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            counter += 1
            var stem = item.folder ? item.name : item.stem
            let suffix = " (\(counter))" + item.name.dropFirst(stem.count)
            while !stem.isEmpty && stem.utf8.count + suffix.utf8.count > 255 { stem.removeLast() }
            guard !stem.isEmpty else { return nil }
            candidate = stem + suffix
        }
        name = candidate
    }

    var contentVersion: Data {
        let value = [id, hash ?? "", String(bytes ?? -1), String(modified?.timeIntervalSince1970 ?? 0)]
        return Digest.sha256(Data(value.joined(separator: "\n").utf8))
    }
    var metadataVersion: Data {
        Digest.sha256(Data([parent, name, sourceName, String(created?.timeIntervalSince1970 ?? 0)].joined(separator: "\n").utf8))
    }

    func matches(_ live: CloudItem) -> Bool {
        guard !folder && !live.folder, live.id == id, live.parent == parent, live.name == sourceName,
              live.bytes == bytes, bytes != nil else { return false }
        if let hash { return live.hash == hash }
        if let modified { return live.modified == modified }
        return true
    }
}

/// The app is the only writer. Each enumeration uses a read transaction, so
/// the extension sees an entire account revision or none of it. A nil parent
/// denotes the provider's working set. The empty string denotes drive root.
struct FilesCatalog: Sendable {
    let root: URL
    let domain: UUID
    private var url: URL { root.appendingPathComponent(domain.uuidString + ".sqlite") }

    struct Page: Sendable {
        let revision: Int64
        var items: [ProviderDocument]
        let more: Bool
    }

    /// A transaction stages the visible subtree, then records moves and
    /// deletions. Unchanged projections do not advance a sync anchor.
    @discardableResult
    func publish(_ items: [String: CloudItem], checkpoint: () throws -> Void = {}) throws -> Int64 {
        try checkCancellation(checkpoint)
        let db = try FilesDatabase(url: url, create: true)
        try db.exec("""
            PRAGMA synchronous=FULL;
            PRAGMA journal_mode=DELETE;
            PRAGMA temp_store=MEMORY;
            CREATE TABLE IF NOT EXISTS current (revision INTEGER NOT NULL);
            INSERT INTO current SELECT 0 WHERE NOT EXISTS (SELECT 1 FROM current);
            CREATE TABLE IF NOT EXISTS live (id TEXT PRIMARY KEY, parent TEXT NOT NULL,
                payload BLOB NOT NULL, revision INTEGER NOT NULL) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS folders ON live(parent,id);
            CREATE INDEX IF NOT EXISTS revisions ON live(revision);
            CREATE TABLE IF NOT EXISTS removed (id TEXT NOT NULL, parent TEXT NOT NULL,
                revision INTEGER NOT NULL, PRIMARY KEY(id,parent)) WITHOUT ROWID;
            CREATE TEMP TABLE incoming (id TEXT PRIMARY KEY, parent TEXT NOT NULL, payload BLOB NOT NULL) WITHOUT ROWID;
            BEGIN IMMEDIATE;
            """)
        defer { try? db.exec("ROLLBACK") }
        let insert = try db.prepare("INSERT INTO incoming VALUES (?,?,?)")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for (key, item) in items where key != item.id { throw PikError.malformed }
        let groups = Dictionary(grouping: items.values, by: \.parent)
        var parents = [""]
        var count = 0
        while let parent = parents.popLast() {
            var occupied = Set<String>()
            for item in (groups[parent] ?? []).sorted(by: { $0.id < $1.id }) {
                guard let entry = ProviderDocument(item, occupied: &occupied) else { continue }
                if count.isMultiple(of: 128) { try checkCancellation(checkpoint) }
                count += 1
                if entry.folder { parents.append(entry.id) }
                try insert.bind(entry.id, 1)
                try insert.bind(entry.parent, 2)
                try insert.bind(encoder.encode(entry), 3)
                try insert.execute()
            }
        }
        let prior = try db.revision()
        guard prior < Int64.max else { throw PikError.damaged }
        let version = prior + 1
        try db.exec("""
            INSERT OR REPLACE INTO removed
                SELECT id, parent, \(version) FROM live WHERE NOT EXISTS
                (SELECT 1 FROM incoming WHERE incoming.id=live.id AND incoming.parent=live.parent);
            DELETE FROM live WHERE NOT EXISTS (SELECT 1 FROM incoming WHERE incoming.id=live.id);
            INSERT OR REPLACE INTO live
                SELECT id,parent,payload,\(version) FROM incoming WHERE NOT EXISTS
                (SELECT 1 FROM live WHERE live.id=incoming.id AND live.payload=incoming.payload);
            """)
        let changed = try db.prepare("""
            SELECT 1 FROM live WHERE revision=\(version) UNION ALL SELECT 1 FROM removed WHERE revision=\(version) LIMIT 1
            """)
        let different = try changed.next()
        let final = different || prior == 0 ? version : prior
        try db.exec("UPDATE current SET revision=\(final); DELETE FROM removed WHERE revision<=\(final - 32);")
        try checkCancellation(checkpoint)
        try db.exec("COMMIT")
        return final
    }

    private func checkCancellation(_ checkpoint: () throws -> Void) throws {
        try Task.checkCancellation()
        try checkpoint()
    }

    func revision() throws -> Int64 { try FilesDatabase(url: url, create: false).revision() }

    func lookup(_ id: String) throws -> ProviderDocument? {
        guard id.isIdentifier else { throw PikError.invalidInput }
        let db = try FilesDatabase(url: url, create: false)
        let result = try db.prepare("SELECT payload FROM live WHERE id=?")
        try result.bind(id, 1)
        return try result.next() ? result.document() : nil
    }

    func page(parent: String?, after: String = "", expected: Int64? = nil, limit: Int = 200) throws -> Page {
        guard (1...1000).contains(limit), after.isEmpty || after.isIdentifier else { throw PikError.invalidInput }
        let db = try FilesDatabase(url: url, create: false)
        try db.exec("BEGIN")
        let revision = try db.revision()
        guard expected == nil || revision == expected else { throw PikError.stale }
        let scope = parent == nil ? "" : "AND parent=?"
        let query = try db.prepare("SELECT payload FROM live WHERE id>? \(scope) ORDER BY id LIMIT \(limit + 1)")
        try query.bind(after, 1)
        if let parent { try query.bind(parent, 2) }
        var items = [ProviderDocument]()
        while try query.next() {
            if items.count == limit { return Page(revision: revision, items: items, more: true) }
            items.append(try query.document())
        }
        return Page(revision: revision, items: items, more: false)
    }

    func changes(parent: String?, after anchor: Int64, emit: ([ProviderDocument], [String]) throws -> Void) throws -> Int64 {
        let db = try FilesDatabase(url: url, create: false)
        try db.exec("BEGIN")
        let current = try db.revision()
        guard anchor >= max(0, current - 32), anchor <= current else { throw PikError.stale }
        guard anchor != current else { return current }
        let scope = parent == nil ? "" : "AND parent=?"
        let match = parent == nil ? "" : "AND live.parent=removed.parent"
        let removed = try db.prepare("""
            SELECT DISTINCT id FROM removed WHERE revision>\(anchor) \(scope)
                AND NOT EXISTS (SELECT 1 FROM live WHERE live.id=removed.id \(match)) ORDER BY id
            """)
        if let parent { try removed.bind(parent, 1) }
        var deletions = [String]()
        while try removed.next() {
            deletions.append(try removed.text())
            if deletions.count == 200 { try emit([], deletions); deletions.removeAll(keepingCapacity: true) }
        }
        if !deletions.isEmpty { try emit([], deletions) }
        let updated = try db.prepare("SELECT payload FROM live WHERE revision>\(anchor) \(scope) ORDER BY id")
        if let parent { try updated.bind(parent, 1) }
        var batch = [ProviderDocument]()
        while try updated.next() {
            batch.append(try updated.document())
            if batch.count == 200 { try emit(batch, []); batch.removeAll(keepingCapacity: true) }
        }
        if !batch.isEmpty { try emit(batch, []) }
        return current
    }

    func discard() throws {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            let path = root.appendingPathComponent(domain.uuidString + ".sqlite" + suffix)
            if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
        }
    }
}

private final class FilesDatabase {
    private let connection: OpaquePointer
    init(url: URL, create: Bool) throws {
        guard url.isFileURL else { throw PikError.invalidInput }
        let mode = create ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        var pointer: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &pointer, mode | SQLITE_OPEN_NOFOLLOW, nil)
        guard result == SQLITE_OK, let pointer else {
            if let pointer { sqlite3_close_v2(pointer) }
            throw PikError.unavailable
        }
        connection = pointer
        sqlite3_busy_timeout(pointer, 5000)
    }
    deinit { sqlite3_close_v2(connection) }
    func exec(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw PikError.damaged }
    }
    func prepare(_ sql: String) throws -> FilesStatement {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &result, nil) == SQLITE_OK, let result else { throw PikError.damaged }
        return FilesStatement(result)
    }
    func revision() throws -> Int64 {
        let query = try prepare("SELECT revision FROM current")
        guard try query.next() else { throw PikError.damaged }
        return sqlite3_column_int64(query.pointer, 0)
    }
}

private final class FilesStatement {
    let pointer: OpaquePointer
    init(_ statement: OpaquePointer) { pointer = statement }
    deinit { sqlite3_finalize(pointer) }
    private var copy: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }
    func bind(_ text: String, _ index: Int32) throws {
        guard sqlite3_bind_text(pointer, index, text, -1, copy) == SQLITE_OK else { throw PikError.damaged }
    }
    func bind(_ value: Data, _ index: Int32) throws {
        let result = value.withUnsafeBytes { sqlite3_bind_blob(pointer, index, $0.baseAddress, Int32($0.count), copy) }
        guard result == SQLITE_OK else { throw PikError.damaged }
    }
    func execute() throws {
        guard sqlite3_step(pointer) == SQLITE_DONE, sqlite3_reset(pointer) == SQLITE_OK else { throw PikError.damaged }
    }
    func next() throws -> Bool {
        switch sqlite3_step(pointer) {
        case SQLITE_ROW: true
        case SQLITE_DONE: false
        default: throw PikError.damaged
        }
    }
    func document() throws -> ProviderDocument {
        let count = Int(sqlite3_column_bytes(pointer, 0))
        guard count > 0, count < 32768, let ptr = sqlite3_column_blob(pointer, 0) else { throw PikError.damaged }
        return try JSONDecoder().decode(ProviderDocument.self, from: Data(bytes: ptr, count: count))
    }
    func text() throws -> String {
        guard let ptr = sqlite3_column_text(pointer, 0) else { throw PikError.damaged }
        let value = String(cString: ptr)
        guard value.isIdentifier else { throw PikError.damaged }
        return value
    }
}
#endif
