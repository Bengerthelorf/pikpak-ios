import Foundation

/// A tab is an account-local location and presentation. Never persist a
/// thumbnail, playback source, signed URL, or a transient selection with it.
struct DirectoryLayout: Equatable, Sendable {
    var grid = true
    var sort = FileOrder.name
    var descending = false
    var grouping = FileGrouping.none
}

struct DirectoryFilter: Equatable, Sendable {
    var term = ""
    var criteria = FileQuery()
    var scope = DriveSearchScope.directory
    var location: FolderShortcut?

    var isEmpty: Bool { term.isEmpty && criteria == FileQuery() && location == nil }
}

struct DriveTab: Identifiable, Equatable, Sendable {
    var id = UUID()
    var trail = [FolderShortcut]()
    var layout = DirectoryLayout()
    var filter: DirectoryFilter?
    var firstVisible: String?
    var title: String { trail.last?.name ?? L("云盘") }

    func resolving(_ index: DriveIndex?) -> Self {
        var copy = self
        var seen = Set<String>()
        copy.trail = Array(trail.prefix(256).prefix { $0.id.isIdentifier && seen.insert($0.id).inserted })
        if let last = copy.trail.last, let index, let current = index.snapshot.rows[last.id], current.folder {
            copy.trail = (index.path(current) + [current]).map(FolderShortcut.init)
        }
        if copy.trail.last?.id != trail.last?.id {
            copy.firstVisible = nil
            copy.filter = nil
        }
        if copy.firstVisible?.isIdentifier == false { copy.firstVisible = nil }
        if let location = copy.filter?.location, !location.id.isEmpty, !location.id.isIdentifier { copy.filter = nil }
        if (copy.filter?.term.utf8.count ?? 0) > 4096 { copy.filter = nil }
        return copy
    }
}

struct DriveTabs: Equatable, Sendable {
    static let limit = 8
    private(set) var pages: [DriveTab]
    private(set) var active: UUID

    init() {
        let page = DriveTab()
        pages = [page]
        active = page.id
    }

    var current: DriveTab { pages.first { $0.id == active } ?? pages[0] }
    var canOpen: Bool { pages.count < Self.limit }

    mutating func record(trail: [CloudItem], layout: DirectoryLayout, filter: DirectoryFilter?, firstVisible: String?) {
        guard let index = pages.firstIndex(where: { $0.id == active }) else { return }
        pages[index] = DriveTab(id: active, trail: trail.filter { $0.folder && !$0.id.isEmpty }.map(FolderShortcut.init),
                                layout: layout, filter: filter?.isEmpty == false ? filter : nil,
                                firstVisible: firstVisible).resolving(nil)
    }

    @discardableResult
    mutating func create(trail: [CloudItem] = []) -> Bool {
        guard canOpen else { return false }
        let next = DriveTab(trail: trail.filter { $0.folder && !$0.id.isEmpty }.map(FolderShortcut.init), layout: current.layout)
        pages.append(next.resolving(nil))
        active = next.id
        return true
    }

    mutating func select(_ id: UUID) {
        if pages.contains(where: { $0.id == id }) { active = id }
    }

    mutating func close(_ id: UUID) {
        guard let offset = pages.firstIndex(where: { $0.id == id }) else { return }
        let layout = current.layout
        pages.remove(at: offset)
        if pages.isEmpty { pages = [DriveTab(layout: layout)] }
        if active == id { active = pages[min(offset, pages.count - 1)].id }
    }

    mutating func prune(_ removed: Set<String>) {
        for position in pages.indices {
            let page = pages[position]
            if let cut = page.trail.firstIndex(where: { removed.contains($0.id) }) {
                pages[position].trail = Array(page.trail.prefix(cut))
                pages[position].firstVisible = nil
                pages[position].filter = nil
            }
            if let id = page.firstVisible, removed.contains(id) { pages[position].firstVisible = nil }
            if let location = page.filter?.location, removed.contains(location.id) { pages[position].filter = nil }
        }
    }
}

#if !arch(wasm32)
/// Only a random workspace identifier and opaque file IDs travel through a drag.
/// Reject stale, foreign and recursive moves before presenting an action.
struct DriveDrag: Codable, Hashable, Sendable {
    let session: UUID
    let ids: [String]

    static func resolve(_ items: [Self], session: UUID, to destination: CloudItem,
                        index: DriveIndex?, lookup: (String) -> CloudItem?) throws -> [CloudItem] {
        guard destination.folder, destination.id.isEmpty || destination.id.isIdentifier, !items.isEmpty,
              items.allSatisfy({ $0.session == session }) else { throw PikError.ownerChanged }
        let ids = items.flatMap(\.ids).unique { $0 }
        guard !ids.isEmpty, ids.count <= 500, ids.allSatisfy(\.isIdentifier) else { throw PikError.invalidInput }
        let moved = Set(ids)
        guard !moved.contains(destination.id), !moved.contains(destination.parent) else { throw PikError.invalidInput }
        let rows = try ids.map { id -> CloudItem in
            guard let item = lookup(id), item.id == id, item.parent != destination.id else { throw PikError.stale }
            if moved.contains(item.parent) { throw PikError.invalidInput }
            return item
        }
        if rows.contains(where: \.folder) {
            if !destination.id.isEmpty {
                guard let index, let target = index.snapshot.rows[destination.id], target.folder else { throw PikError.stale }
                guard !index.path(target).contains(where: { moved.contains($0.id) }) else { throw PikError.invalidInput }
            }
            if let index, rows.contains(where: { !moved.isDisjoint(with: index.path($0).map(\.id)) }) {
                throw PikError.invalidInput
            }
        }
        return rows
    }
}

extension DirectoryLayout: Codable {}
extension DirectoryFilter: Codable {}
extension DriveTab: Codable {}
extension DriveTabs: Codable {
    enum CodingKeys: CodingKey { case pages, active }
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let items = try data.decode([DriveTab].self, forKey: .pages)
        pages = Array(items.unique(by: \.id).prefix(Self.limit)).map { $0.resolving(nil) }
        let selected = try data.decode(UUID.self, forKey: .active)
        if pages.isEmpty { pages = [DriveTab()] }
        active = pages.contains { $0.id == selected } ? selected : pages[0].id
    }
}
#endif
