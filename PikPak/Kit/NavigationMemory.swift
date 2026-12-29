import Foundation

enum DriveSearchScope: String, Sendable, Hashable {
    case directory, descendants, cloud
}

/// A library exclusion must be *inside* its root. A move or copy must
/// stay *outside* the selected subtrees. The drive root has an empty ID
/// and is not returned by the path API.
struct FolderSelectionScope: Sendable {
    let blocked: Set<String>
    let requiredAncestor: String?

    func selectable(_ item: CloudItem) -> Bool {
        item.folder && !blocked.contains(item.id) && item.id != requiredAncestor &&
            (requiredAncestor == nil || !item.id.isEmpty)
    }

    func accepts(_ item: CloudItem, parents: [CloudItem]) -> Bool {
        guard selectable(item), !parents.contains(where: { blocked.contains($0.id) }) else { return false }
        guard let requiredAncestor, !requiredAncestor.isEmpty else { return true }
        return parents.contains { $0.id == requiredAncestor }
    }
}

/// A shortcut contains no thumbnail URLs, playback tokens or file contents.
struct FolderShortcut: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var parent: String

    init(_ item: CloudItem) {
        id = item.id
        name = item.name
        parent = item.parent
    }

    var item: CloudItem { CloudItem(id: id, name: name, parent: parent, folder: true) }

    func destination(in index: DriveIndex?, excluding excluded: Set<String>) -> CloudItem? {
        guard !excluded.contains(id) else { return nil }
        guard let index else { return excluded.isEmpty ? item : nil }
        guard let current = index.snapshot.rows[id], current.folder,
              index.path(current).allSatisfy({ !excluded.contains($0.id) }) else { return nil }
        return current
    }
}

struct SavedDriveSearch: Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var scope: DriveSearchScope
    var location: FolderShortcut
    var query: FileQuery
}

struct NavigationMemory: Equatable, Sendable {
    var pinned: [FolderShortcut] = []
    var visited: [FolderShortcut] = []
    var targets: [FolderShortcut] = []
    var searches: [SavedDriveSearch] = []

    mutating func remember(_ item: CloudItem, destination: Bool = false) {
        guard item.folder, item.id.isIdentifier else { return }
        let route = FolderShortcut(item)
        if let i = pinned.firstIndex(where: { $0.id == route.id }) { pinned[i] = route }
        if destination { targets = Self.prepend(route, to: targets) }
        else { visited = Self.prepend(route, to: visited) }
    }

    private static func prepend(_ route: FolderShortcut, to list: [FolderShortcut]) -> [FolderShortcut] {
        [route] + list.filter { $0.id != route.id }.prefix(15)
    }

    mutating func togglePin(_ item: CloudItem) {
        guard item.folder, item.id.isIdentifier else { return }
        if pinned.contains(where: { $0.id == item.id }) { pinned.removeAll { $0.id == item.id } }
        else { pinned.insert(FolderShortcut(item), at: 0) }
    }

    mutating func save(_ search: SavedDriveSearch) {
        guard !search.name.trimmed.isEmpty else { return }
        searches.removeAll { $0.id == search.id || $0.name == search.name }
        searches.insert(search, at: 0)
    }

    mutating func prune(_ ids: Set<String>, in index: DriveIndex?) {
        func removed(_ shortcut: FolderShortcut) -> Bool {
            if ids.contains(shortcut.id) || ids.contains(shortcut.parent) { return true }
            return index?.path(shortcut.item).contains { ids.contains($0.id) } == true
        }
        pinned.removeAll(where: removed)
        visited.removeAll(where: removed)
        targets.removeAll(where: removed)
        // Saved filters are user data. A temporary deletion must not discard them.
    }

    mutating func clearHistory() {
        visited.removeAll()
        targets.removeAll()
    }
}

extension AccountState {
    var navigation: NavigationMemory {
        get { localNavigation ?? NavigationMemory() }
        set { localNavigation = newValue }
    }
}

#if !arch(wasm32)
extension FolderShortcut: Codable {}
extension SavedDriveSearch: Codable {}
extension NavigationMemory: Codable {}
extension DriveSearchScope: Codable {}
#endif
