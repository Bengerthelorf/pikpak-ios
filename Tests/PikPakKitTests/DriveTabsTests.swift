import Foundation
import Testing
@testable import PikPakKit

struct DriveTabsTests {
    private let source = CloudItem(id: "books", name: "Books", folder: true,
                                   thumbnail: URL(string: "https://example.invalid/secret.jpg"))
    private let leaf = CloudItem(id: "leaf", name: "Fiction", parent: "books", folder: true)
    private let book = CloudItem(id: "book", name: "Novella.pdf", parent: "leaf")
    private let target = CloudItem(id: "next", name: "Next", folder: true)
    private let session = UUID()

    private func index(_ items: [CloudItem]) throws -> DriveIndex {
        try DriveIndex(IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }),
                                     cursor: nil, fullSync: .now, lastSync: .now))
    }

    @Test func switchAndRestoreWithoutPersistingLinks() throws {
        var tabs = DriveTabs()
        let initial = tabs.active
        let presentation = DirectoryLayout(grid: false, sort: .size, descending: true, grouping: .kind)
        let filter = DirectoryFilter(term: "Novella", scope: .descendants, location: FolderShortcut(source))
        tabs.record(trail: [.root, source, leaf, book], layout: presentation, filter: filter, firstVisible: book.id)
        let created = tabs.create(trail: [target])
        #expect(created)
        let second = tabs.active
        #expect(tabs.current.filter == nil && tabs.current.firstVisible == nil)
        #expect(tabs.current.layout == presentation)
        tabs.record(trail: [target], layout: .init(), filter: .init(), firstVisible: nil)
        let data = try JSONEncoder().encode(tabs)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
        var loaded = try JSONDecoder().decode(DriveTabs.self, from: data)
        #expect(loaded == tabs && loaded.active == second)
        loaded.select(initial)
        #expect(loaded.current.trail.map(\.id) == [source.id, leaf.id])
        #expect(loaded.current.layout == presentation && loaded.current.filter == filter)
        #expect(loaded.current.firstVisible == book.id)
        loaded.select(UUID())
        #expect(loaded.active == initial)
        loaded.close(second)
        #expect(loaded.active == initial && loaded.pages.count == 1)
    }

    @Test func boundedAndAlwaysHasAnActivePage() throws {
        var tabs = DriveTabs()
        for _ in 1..<DriveTabs.limit {
            let created = tabs.create()
            #expect(created)
        }
        let refused = !tabs.create()
        #expect(refused)
        let pages = tabs.pages
        tabs.select(pages[2].id)
        tabs.close(pages[2].id)
        #expect(tabs.active == pages[3].id)
        for page in pages { tabs.close(page.id) }
        #expect(tabs.pages.count == 1 && tabs.pages[0].id == tabs.active)
        let empty = Data(#"{"pages":[],"active":"F02F9D48-3A9E-4A67-AA07-E572B574204F"}"#.utf8)
        let decoded = try JSONDecoder().decode(DriveTabs.self, from: empty)
        #expect(decoded.current.id == decoded.active)
    }

    @Test func resolveAfterMovesAndDeletion() throws {
        var tabs = DriveTabs()
        let initial = tabs.active
        tabs.record(trail: [source, leaf], layout: .init(), filter: .init(term: "abc"), firstVisible: "book")
        var relocated = leaf
        relocated.parent = target.id
        relocated.name = "Stories"
        let now = try index([target, relocated])
        let repaired = tabs.current.resolving(now)
        #expect(repaired.trail.map(\.name) == ["Next", "Stories"])
        let created = tabs.create(trail: [target])
        #expect(created)
        tabs.prune([leaf.id])
        #expect(tabs.current.title == "Next")
        tabs.select(initial)
        #expect(tabs.current.title == "Books" && tabs.current.filter == nil && tabs.current.firstVisible == nil)
    }

    @Test func invalidIdentifiersAndDuplicateTabsAreNormalizedOnDecode() throws {
        let page = DriveTab(trail: [FolderShortcut(source), FolderShortcut(.init(id: "../x", name: "x"))],
                            filter: .init(term: "abc"), firstVisible: "bad/../id")
        struct Record: Encodable { let pages: [DriveTab]; let active: UUID }
        let record = Record(pages: [page, page], active: UUID())
        let data = try JSONEncoder().encode(record)
        let state = try JSONDecoder().decode(DriveTabs.self, from: data)
        #expect(state.pages.count == 1 && state.active == page.id)
        #expect(state.current.trail.map(\.id) == ["books"])
        #expect(state.current.filter == nil && state.current.firstVisible == nil)
    }

    @Test func dropOnlyWithinCurrentWorkspaceAndIntoSafeFolders() throws {
        let sub = CloudItem(id: "sub", name: "History", parent: "leaf", folder: true)
        let tree = try index([source, leaf, book, target, sub])
        func attempt(_ ids: [String], _ folder: CloudItem, foreign: Bool = false) throws -> [String] {
            let drag = DriveDrag(session: foreign ? UUID() : session, ids: ids)
            return try DriveDrag.resolve([drag], session: session, to: folder, index: tree,
                                         lookup: { tree.snapshot.rows[$0] }).map(\.id)
        }
        #expect(try attempt(["book", "book"], target) == ["book"])
        #expect(try attempt(["leaf"], .root) == ["leaf"])
        #expect(throws: PikError.ownerChanged) { try attempt(["book"], target, foreign: true) }
        #expect(throws: PikError.invalidInput) { try attempt(["leaf"], leaf) }
        #expect(throws: PikError.invalidInput) { try attempt(["books"], sub) }
        #expect(throws: PikError.invalidInput) { try attempt(["books", "book"], target) }
        #expect(throws: PikError.stale) { try attempt(["book"], leaf) }
        #expect(throws: PikError.stale) { try attempt(["unknown"], target) }
        #expect(throws: PikError.invalidInput) { try attempt(["../../"], target) }
        #expect(throws: PikError.invalidInput) { try attempt((0...500).map(String.init), target) }
    }
}
