import Foundation
import Testing
@testable import PikPakKit

struct NavigationTests {
    let parent = CloudItem(id: "shows", name: "Shows", folder: true)
    let season = CloudItem(id: "winter", name: "Winter", parent: "shows", folder: true)
    let nested = CloudItem(id: "bonus", name: "Bonus", parent: "winter", folder: true)

    @Test func rangesAndMultipleKinds() throws {
        let start = Date(timeIntervalSinceReferenceDate: 5_000)
        let end = start.addingTimeInterval(86_400)
        let video = CloudItem(id: "a", name: "Trip.mov", parent: "winter", bytes: 360,
                              modified: end, created: start, starred: true)
        let image = CloudItem(id: "b", name: "Trip.jpg", parent: "bonus", bytes: 120, modified: start, created: end)
        let text = CloudItem(id: "c", name: "Trip.txt", parent: "shows", bytes: 140)
        let rows = Dictionary(uniqueKeysWithValues: [parent, season, nested, video, image, text].map { ($0.id, $0) })
        let index = try DriveIndex(IndexSnapshot(rows: rows, cursor: nil, fullSync: .now, lastSync: .now))
        var query = FileQuery(term: "trip", folder: "shows", kinds: [.image, .video], minimum: 120, maximum: 360)
        #expect(index.search(query).count == 2)
        query.createdSince = start
        query.createdBefore = end
        #expect(index.search(query) == [video])
        query.createdBefore = nil
        query.modifiedBefore = end
        #expect(index.search(query) == [image])
        query.kinds = []
        #expect(!query.includes(text))
        query.starred = true
        #expect(index.search(query).isEmpty)
        query.modifiedBefore = nil
        query.modifiedSince = end
        #expect(index.search(query) == [video])
        query.folder = nested.id
        #expect(index.search(query).isEmpty)
    }

    @Test func destinationsKeepHierarchyAndPreventSelfMoves() throws {
        let rows = Dictionary(uniqueKeysWithValues: [parent, season, nested].map { ($0.id, $0) })
        let index = try DriveIndex(IndexSnapshot(rows: rows, cursor: nil, fullSync: .now, lastSync: .now))
        var memory = NavigationMemory()
        memory.togglePin(parent)
        memory.remember(parent)
        memory.remember(nested)
        memory.remember(season, destination: true)
        var renamed = parent
        renamed.name = "Cinema"
        memory.remember(renamed)
        #expect(memory.visited.map(\.id) == [parent.id, nested.id])
        #expect(memory.pinned.first?.name == "Cinema")
        #expect(memory.targets.first?.destination(in: index, excluding: [parent.id]) == nil)
        let shortcut = FolderShortcut(nested)
        #expect(shortcut.destination(in: index, excluding: [season.id]) == nil)
        #expect(shortcut.destination(in: index, excluding: ["other"]) == nested)
        #expect(shortcut.destination(in: nil, excluding: ["other"]) == nil)
        memory.prune([parent.id], in: index)
        #expect(memory.pinned.isEmpty && memory.visited.isEmpty && memory.targets.isEmpty)
    }

    @Test func savedSearchesAndShortcutsAreLocal() throws {
        var account = AccountState()
        var search = SavedDriveSearch(name: "New episodes", scope: .descendants,
                                      location: FolderShortcut(season), query: FileQuery(kinds: [.video]))
        account.navigation.save(search)
        search.query.starred = true
        account.navigation.save(search)
        account.navigation.remember(nested)
        account.navigation.togglePin(nested)
        account.navigation.clearHistory()
        let data = try JSONEncoder().encode(account)
        let restored = try JSONDecoder().decode(AccountState.self, from: data)
        #expect(restored.navigation.searches == [search])
        #expect(restored.navigation.pinned.count == 1 && restored.navigation.visited.isEmpty)
        for area in SyncArea.allCases {
            let local = try SyncContent(state: account, keys: ServiceKeys()).export(area)
            let fresh = try SyncContent(state: AccountState(), keys: ServiceKeys()).export(area)
            #expect(local == fresh)
        }
        let initial = try JSONEncoder().encode(AccountState())
        #expect(!String(decoding: initial, as: UTF8.self).contains("localNavigation"))
        #expect(try JSONDecoder().decode(AccountState.self, from: initial).navigation == NavigationMemory())
    }
}
extension NavigationTests {
    @Test func mapCentersParentsAndRespectsCollapse() throws {
        let other = CloudItem(id: "music", name: "Music", folder: true)
        let song = CloudItem(id: "song", name: "Piano.m4a", parent: other.id)
        let spring = CloudItem(id: "spring", name: "Spring", parent: parent.id, folder: true)
        let rows = Dictionary(uniqueKeysWithValues: [parent, season, nested, other, song, spring].map { ($0.id, $0) })
        let index = try DriveIndex(IndexSnapshot(rows: rows, cursor: nil, fullSync: .now, lastSync: .now))
        let expanded: Set<String> = ["", "shows", "winter", "music"]
        let map = DirectoryMap(index: index, base: .root, expanded: expanded)
        #expect(map.rows == 3 && map.columns == 4)
        #expect(map.nodes.map(\.id) == ["", "music", "shows", "spring", "winter", "bonus"])
        #expect(map.nodes[2].row == 1.5 && map.nodes[0].row == 0.75)
        #expect(map.nodes[4].row == map.nodes[5].row)
        #expect(map.nodes[1].expandable == false)
        #expect(map.nodes[5].parent == 4)
        let collapsed = DirectoryMap(index: index, base: .root, expanded: [""])
        #expect(collapsed.rows == 2 && collapsed.columns == 2 && !collapsed.truncated)
        let partial = DirectoryMap(index: index, base: .root, expanded: expanded, capacity: 4)
        #expect(partial.truncated && partial.nodes.count == 4)
    }
}
