#if !arch(wasm32)
import Foundation

/// Only reversible operations go through this interface. In particular, an
/// interrupted request can never be replayed as a permanent deletion or copy.
protocol JournalTransport: Sendable {
    func files(_ listing: Listing) async throws -> [CloudItem]
    func itemForJournal(_ id: String) async throws -> CloudItem
    func path(to item: CloudItem) async throws -> [CloudItem]
    func rename(_ id: String, to name: String) async throws
    func mutate(_ operation: Mutation, ids: [String]) async throws
}

extension PikPakClient: JournalTransport {
    func itemForJournal(_ id: String) async throws -> CloudItem { try await details(id).item }
}

struct DriveRevision: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let folder: Bool
    let size: Int64?
    let hash: String?
    var name: String
    var parent: String
    var trashed: Bool
    var modified: Date?

    init(_ file: CloudItem, trashed: Bool) {
        id = file.id
        name = file.name
        parent = file.parent
        folder = file.folder
        size = file.folder ? nil : file.bytes
        hash = file.folder ? nil : file.hash?.nonempty
        modified = file.modified
        self.trashed = trashed
    }

    var listing: Listing { trashed ? .trash : .folder(parent) }
    var key: String { parent + "/" + name.precomposedStringWithCanonicalMapping.lowercased() }
    func sameLocation(_ other: Self) -> Bool {
        name == other.name && parent == other.parent && trashed == other.trashed
    }
    func matches(_ actual: Self) -> Bool {
        id == actual.id && folder == actual.folder && sameLocation(actual) &&
        (size == nil || size == actual.size) && (hash == nil || hash == actual.hash) &&
        (modified == nil || modified == actual.modified)
    }
}

struct DriveRecord: Codable, Identifiable, Sendable {
    enum Operation: String, Codable, Sendable {
        case rename, move, trash, restore
        var title: String {
            switch self {
            case .rename: L("重命名")
            case .move: L("移动")
            case .trash: L("移到回收站")
            case .restore: L("恢复")
            }
        }
    }

    struct Change: Codable, Identifiable, Sendable {
        let before: DriveRevision
        let after: DriveRevision
        var id: String { before.id }
    }

    var id = UUID()
    private(set) var date = Date.now
    let operation: Operation
    let changes: [Change]
    let keepers: [DriveRevision]
    var reversing = false
    var complete = false
    var last: [String: DriveRevision]
    var pending: [String: DriveRevision] = [:]
    var sent: Date?
    var destinations: [DriveRevision] { changes.map { reversing ? $0.before : $0.after } }
    var affected: Set<String> { Set(changes.flatMap { [$0.before.parent, $0.after.parent] }) }
    var progress: Int { destinations.filter { last[$0.id]?.sameLocation($0) == true }.count }
    var fileName: String { "operations-" + id.uuidString + ".json" }

    init(files: [CloudItem], operation: Operation, names: [String: String] = [:],
         destination: String? = nil, retaining: [CloudItem] = []) throws {
        guard !files.isEmpty, Set(files.map(\.id)).count == files.count else { throw PikError.invalidInput }
        self.operation = operation
        let selected = Set(files.map(\.id))
        if !retaining.isEmpty {
            guard operation == .trash, retaining.allSatisfy({ $0.id.isIdentifier && !selected.contains($0.id) }),
                  files.allSatisfy({ file in
                      file.hash?.nonempty != nil && (file.bytes ?? 0) > 0 &&
                      retaining.contains { $0.hash == file.hash && $0.bytes == file.bytes }
                  }) else { throw PikError.invalidInput }
        }
        keepers = retaining.map { DriveRevision($0, trashed: false) }
        var items = [Change]()
        for file in files {
            guard file.id.isIdentifier, file.parent.isEmpty || file.parent.isIdentifier else { throw PikError.invalidInput }
            let before = DriveRevision(file, trashed: operation == .restore)
            var after = before
            after.modified = nil
            switch operation {
            case .rename:
                guard let name = names[file.id] else { continue }
                after.name = try name.fileName()
                guard name.trimmed == name else { throw PikError.unsafeFile }
            case .move:
                guard let destination, destination.isEmpty || destination.isIdentifier,
                      !selected.contains(destination) else { throw PikError.invalidInput }
                after.parent = destination
            case .trash: after.trashed = true
            case .restore: after.trashed = false
            }
            if !before.sameLocation(after) { items.append(Change(before: before, after: after)) }
        }
        guard !items.isEmpty else { throw PikError.invalidInput }
        changes = items
        last = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.before) })
    }
}

/// Write intent before the network request. On restart, compare fresh source and
/// destination listings with both revisions. Never guess which side won a timeout.
actor OperationJournal {
    private let storage: LocalFiles
    private let client: any JournalTransport
    private var running: UUID?

    init(client: any JournalTransport, storage: LocalFiles) {
        self.storage = storage
        self.client = client
    }

    func list() throws -> [DriveRecord] {
        let names = try FileManager.default.contentsOfDirectory(atPath: storage.root.path)
        return names.filter { $0.hasPrefix("operations-") && $0.hasSuffix(".json") }
            .compactMap { try? storage.read(DriveRecord.self, name: $0) }
            .sorted { $0.date > $1.date }
    }

    private func load(_ id: UUID) throws -> DriveRecord {
        guard let record = try storage.read(DriveRecord.self, name: "operations-" + id.uuidString + ".json"),
              record.id == id, !record.changes.isEmpty else { throw PikError.stale }
        return record
    }

    func remove(_ id: UUID) throws {
        guard running != id else { throw PikError.pending }
        let record = try load(id)
        try FileManager.default.removeItem(at: storage.root.appendingPathComponent(record.fileName))
    }

    func perform(_ record: DriveRecord) async throws {
        guard running == nil else { throw PikError.pending }
        guard !FileManager.default.fileExists(atPath: storage.root.appendingPathComponent(record.fileName).path)
        else { throw PikError.stale }
        try await execute(record)
    }

    func resume(_ id: UUID, undo: Bool) async throws {
        guard running == nil else { throw PikError.pending }
        var record = try load(id)
        if undo {
            guard !record.reversing else { throw PikError.stale }
            record.reversing = true
            record.complete = false
        } else if record.complete { throw PikError.stale }
        try await execute(record)
    }

    private func save(_ record: DriveRecord) throws {
        try storage.save(record, name: record.fileName)
    }

    private func inspect(_ record: inout DriveRecord) async throws -> Set<String> {
        let keepers = record.reversing ? [] : record.keepers
        let requested = (record.changes.flatMap { [$0.before.listing, $0.after.listing] } + keepers.map(\.listing)).unique { $0 }
        var versions = [String: DriveRevision]()
        var occupied = Set<String>()
        let tracked = Set(record.changes.map(\.id))
        guard tracked.count == record.changes.count, tracked == Set(record.last.keys) else { throw PikError.malformed }
        let retained = Dictionary(uniqueKeysWithValues: keepers.unique(by: \.id).map { ($0.id, $0) })
        for location in requested {
            try Task.checkCancellation()
            for item in try await client.files(location) {
                guard let expected = record.last[item.id] ?? retained[item.id] else {
                    if location != .trash { occupied.insert(DriveRevision(item, trashed: false).key) }
                    continue
                }
                var verified = item
                if expected.hash != nil && item.hash == nil {
                    let detail = try await client.itemForJournal(item.id)
                    guard item.name == detail.name, item.parent == detail.parent, item.bytes == detail.bytes else { throw PikError.stale }
                    verified.hash = detail.hash
                }
                let current = DriveRevision(verified, trashed: location == .trash)
                if tracked.contains(item.id) || retained[item.id] != nil {
                    guard versions.updateValue(current, forKey: item.id) == nil else { throw PikError.stale }
                } else if location != .trash { occupied.insert(current.key) }
            }
        }

        for keeper in keepers {
            guard let actual = versions[keeper.id], keeper.matches(actual) else { throw PikError.stale }
        }
        for change in record.changes {
            let id = change.id
            guard let current = versions[id] else { throw PikError.stale }
            if let sent = record.pending[id], sent.matches(current) {
                record.last[id] = current
            } else {
                guard record.last[id]?.matches(current) == true else { throw PikError.stale }
                if record.pending[id] != nil, let sent = record.sent, Date.now.timeIntervalSince(sent) < 30 {
                    throw PikError.pending
                }
                record.last[id] = current
            }
        }
        record.pending.removeAll()
        record.sent = nil
        return occupied
    }

    private func execute(_ initial: DriveRecord) async throws {
        running = initial.id
        defer { running = nil }
        var record = initial
        var occupied = try await inspect(&record)
        let targets = record.destinations.filter { record.last[$0.id]?.sameLocation($0) != true }
        let unchanged = Set(record.last.keys).subtracting(targets.map(\.id))
        for id in unchanged {
            if let existing = record.last[id], !existing.trashed { occupied.insert(existing.key) }
        }
        for target in targets where !target.trashed {
            guard occupied.insert(target.key).inserted else { throw PikError.duplicate }
        }
        if record.operation == .move {
            let moved = Set(targets.filter(\.folder).map(\.id))
            for key in Set(targets.map(\.parent)) where !key.isEmpty && !moved.isEmpty {
                guard !moved.contains(key) else { throw PikError.invalidInput }
                let route = try await client.path(to: CloudItem(id: key, name: "", folder: true))
                guard !route.contains(where: { moved.contains($0.id) }) else { throw PikError.invalidInput }
            }
        }
        try Task.checkCancellation()
        try save(record)
        if record.operation == .rename {
            let current = Set(record.last.values.map(\.key))
            if targets.contains(where: { current.contains($0.key) }) {
                for target in targets {
                    guard var temp = record.last[target.id] else { throw PikError.stale }
                    temp.name = "rename-" + UUID().uuidString
                    temp.modified = nil
                    try await send([temp], record: &record)
                }
            }
            for target in targets { try await send([target], record: &record) }
        } else {
            let grouped = Dictionary(grouping: targets, by: \.listing)
            for group in grouped.values {
                for chunk in group.chunks(500) { try await send(Array(chunk), record: &record) }
            }
        }
        if !targets.isEmpty { _ = try await inspect(&record) }
        guard record.progress == record.changes.count else { throw PikError.pending }
        record.complete = true
        try save(record)
        // Keep unfinished work regardless of age. Completed history is bounded per account.
        if let history = try? list() {
            for item in history.filter(\.complete).dropFirst(50) where item.id != initial.id { try? remove(item.id) }
        }
    }

    private func send(_ targets: [DriveRevision], record: inout DriveRecord) async throws {
        try Task.checkCancellation()
        guard let first = targets.first else { return }
        record.pending = Dictionary(uniqueKeysWithValues: targets.map { revision in
            var expected = revision
            expected.modified = nil
            return (expected.id, expected)
        })
        record.sent = .now
        try save(record)
        switch record.operation {
        case .rename: try await client.rename(first.id, to: first.name)
        case .move: try await client.mutate(.move(first.parent), ids: targets.map(\.id))
        case .trash, .restore: try await client.mutate(first.trashed ? .trash : .restore, ids: targets.map(\.id))
        }
        record.last.merge(record.pending) { _, after in after }
        record.pending.removeAll()
        record.sent = nil
        try save(record)
    }
}
#endif
