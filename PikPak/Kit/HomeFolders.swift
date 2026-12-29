#if !arch(wasm32)
import Foundation

/// Local only. The shared snapshot contains an opt-in title and an opaque
/// UUID. Cloud IDs and parent IDs remain in this account's private state.
struct HomeFolders: Codable, Equatable, Sendable {
    struct Entry: Identifiable, Codable, Equatable, Sendable {
        var id = UUID()
        var folder: FolderShortcut
    }
    private(set) var entries = [Entry]()
    var full: Bool { entries.count >= 4 }

    mutating func add(_ item: CloudItem) throws {
        guard item.folder, item.id.isIdentifier, item.name.isSafeName else { throw PikError.invalidInput }
        if entries.contains(where: { $0.folder.id == item.id }) { return }
        guard !full else { throw PikError.oversized }
        entries.append(Entry(folder: FolderShortcut(item)))
    }

    mutating func remove(_ id: String) {
        entries.removeAll { $0.folder.id == id }
    }

    func snapshot(scope: String) -> HomeSnapshot {
        let rows = entries.prefix(4).map { HomeSnapshot.Row(id: $0.id, title: String($0.folder.name.prefix(160))) }
        return HomeSnapshot(scope: scope, rows: rows)
    }

    func resolve(_ url: URL, snapshot: HomeSnapshot, account: String) -> FolderShortcut? {
        guard snapshot.scope == account, AppGroup.validScope(account),
              let row = snapshot.rows.first(where: { $0.link?.absoluteString == url.absoluteString }),
              let known = entries.first(where: { $0.id == row.id }), known.folder.id.isIdentifier else { return nil }
        return known.folder
    }
}

extension AccountState {
    var homeFolders: HomeFolders {
        get { localHomeFolders ?? HomeFolders() }
        set { localHomeFolders = newValue.entries.isEmpty ? nil : newValue }
    }
}
#endif
