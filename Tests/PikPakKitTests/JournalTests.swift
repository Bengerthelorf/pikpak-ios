import Foundation
import Testing
@testable import PikPakKit

private actor MemoryDrive: JournalTransport {
    var rows: [String: CloudItem]
    var trash = Set<String>()
    var accepted = 0
    private var disconnect: Int?

    init(_ items: [CloudItem], disconnect: Int? = nil) {
        rows = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        self.disconnect = disconnect
    }

    func files(_ listing: Listing) -> [CloudItem] {
        rows.values.filter { listing == .trash ? trash.contains($0.id) : !trash.contains($0.id) && $0.parent == listing.parent }
            .map { item in var visible = item; visible.hash = nil; return visible }
    }
    func itemForJournal(_ id: String) throws -> CloudItem {
        guard let file = rows[id] else { throw PikError.unavailable }
        return file
    }
    func path(to item: CloudItem) throws -> [CloudItem] {
        var route = [CloudItem]()
        var cursor = item.id
        while let current = rows[cursor], let parent = rows[current.parent] {
            route.append(parent)
            cursor = parent.id
        }
        return route.reversed()
    }
    func replace(_ file: CloudItem) { rows[file.id] = file }
    func commit(_ ids: [String]) throws {
        accepted += 1
        for key in ids { rows[key]?.modified = Date(timeIntervalSinceReferenceDate: Double(100 + accepted)) }
        if disconnect == accepted { throw PikError.pending }
    }
    func rename(_ id: String, to name: String) throws {
        let item = try itemForJournal(id)
        guard !rows.values.contains(where: { $0.parent == item.parent && $0.name == name && !trash.contains($0.id) })
        else { throw PikError.duplicate }
        rows[id]?.name = name
        try commit([id])
    }
    func mutate(_ operation: Mutation, ids: [String]) throws {
        switch operation {
        case .move(let destination):
            for id in ids { rows[id]?.parent = destination }
        case .trash: trash.formUnion(ids)
        case .restore: trash.subtract(ids)
        default: throw PikError.invalidInput
        }
        try commit(ids)
    }
}

struct JournalTests {
    let a = CloudItem(id: "a", name: "First.mov", parent: "one", bytes: 8, hash: "12AB")
    let b = CloudItem(id: "b", name: "Second.mov", parent: "two", bytes: 8, hash: "12AB")

    private func withDisk(_ action: (LocalFiles) async throws -> Void) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try await action(LocalFiles(owner: "one", container: temp))
    }

    @Test func interruptedCycleRollsBackFromParkedNames() async throws {
        try await withDisk { disk in
            var second = b
            second.parent = a.parent
            let drive = MemoryDrive([a, second], disconnect: 2)
            let changes = try DriveRecord(files: [a, second], operation: .rename, names: ["a": second.name, "b": a.name])
            let journal = OperationJournal(client: drive, storage: disk)
            await #expect(throws: PikError.pending) { try await journal.perform(changes) }
            let stored = try #require(try await journal.list().first)
            #expect(!stored.complete && stored.id == changes.id && !stored.pending.isEmpty)
            let reopened = OperationJournal(client: drive, storage: disk)
            try await reopened.resume(stored.id, undo: true)
            let undone = try #require(try await reopened.list().first)
            #expect(undone.reversing && undone.complete && undone.progress == 2)
            #expect(try await drive.itemForJournal(a.id).name == a.name)
            #expect(try await drive.itemForJournal(b.id).name == b.name)
            try await reopened.remove(stored.id)
            #expect(try await reopened.list().isEmpty)
        }
    }

    @Test func interruptedMoveNotResentAfterServerCommit() async throws {
        try await withDisk { disk in
            let drive = MemoryDrive([a, b], disconnect: 1)
            let journal = OperationJournal(client: drive, storage: disk)
            let changes = try DriveRecord(files: [a, b], operation: .move, destination: "target")
            await #expect(throws: PikError.pending) { try await journal.perform(changes) }
            try await journal.resume(changes.id, undo: false)
            #expect(await drive.accepted == 1)
            try await journal.resume(changes.id, undo: true)
            #expect(try await drive.itemForJournal(a.id).parent == "one")
            #expect(try await drive.itemForJournal(b.id).parent == "two")
            #expect(await drive.accepted == 3)
            await #expect(throws: PikError.stale) { try await journal.resume(changes.id, undo: true) }
        }
    }

    @Test func noUndoOverNewerRevisionOrOccupiedName() async throws {
        try await withDisk { disk in
            let drive = MemoryDrive([a])
            let changes = try DriveRecord(files: [a], operation: .move, destination: "target")
            let journal = OperationJournal(client: drive, storage: disk)
            try await journal.perform(changes)
            await drive.replace(CloudItem(id: "new", name: a.name.uppercased(), parent: a.parent))
            await #expect(throws: PikError.duplicate) { try await journal.resume(changes.id, undo: true) }
            var current = try await drive.itemForJournal(a.id)
            current.modified = .now
            await drive.replace(current)
            await #expect(throws: PikError.stale) { try await journal.resume(changes.id, undo: true) }
            #expect(await drive.accepted == 1)
        }
    }

    @Test func duplicateRemovalVerifiesBothCopies() async throws {
        try await withDisk { disk in
            let drive = MemoryDrive([a, b])
            let journal = OperationJournal(client: drive, storage: disk)
            let trash = try DriveRecord(files: [a], operation: .trash, retaining: [b])
            var changed = b
            changed.hash = "DIFFERENT"
            await drive.replace(changed)
            await #expect(throws: PikError.stale) { try await journal.perform(trash) }
            #expect(await drive.trash.isEmpty)
            await drive.replace(b)
            try await journal.perform(trash)
            #expect(await drive.trash == ["a"])
            await drive.replace(changed)
            try await journal.resume(trash.id, undo: true)
            #expect(await drive.trash.isEmpty)
        }
    }

    @Test func moveIntoDescendantNeverSent() async throws {
        try await withDisk { disk in
            let top = CloudItem(id: "top", name: "Top", folder: true)
            let child = CloudItem(id: "nested", name: "Child", parent: top.id, folder: true)
            let drive = MemoryDrive([top, child])
            let journal = OperationJournal(client: drive, storage: disk)
            let change = try DriveRecord(files: [top], operation: .move, destination: child.id)
            await #expect(throws: PikError.invalidInput) { try await journal.perform(change) }
            #expect(await drive.accepted == 0)
            #expect(try await journal.list().isEmpty)
        }
    }
}
