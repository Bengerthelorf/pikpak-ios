#if !arch(wasm32)
import Foundation

/// A local watch follows the exact subdirectory the user chose. Access
/// codes live with the route in the Keychain, never in the snapshot file.
struct WatchedShare: Codable, Sendable, Identifiable, Equatable {
    let share: String
    let path: [String]
    let code: String
    let title: String
    let revision: UUID

    var id: String { Digest.sha256(Data(([share] + path).joined(separator: "/").utf8)).hex }

    init(_ opened: OpenShare) throws {
        guard opened.id.isIdentifier, opened.code.count <= 128, opened.parents.count <= 24,
              opened.parents.allSatisfy({ $0.folder && $0.id.isIdentifier }),
              Set(opened.parents.map(\.id)).count == opened.parents.count else { throw PikError.invalidInput }
        share = opened.id
        path = opened.parents.map(\.id)
        code = opened.code
        title = opened.parents.last?.name ?? opened.files.first?.name ?? opened.id
        revision = UUID()
    }
}

struct FollowRoutes: Codable, Sendable, Equatable {
    var domains = [String: UUID]()
    var shares = [WatchedShare]()
    var alerts = false

    var revisions: Set<UUID> { Set(domains.values).union(shares.map(\.revision)) }
    var isEmpty: Bool { domains.isEmpty && shares.isEmpty }

    mutating func set(source: String, watching: Bool) throws {
        guard source.isEmpty || source.isIdentifier else { throw PikError.invalidInput }
        if watching { domains[source] = domains[source] ?? UUID() }
        else { domains.removeValue(forKey: source) }
    }

    mutating func watch(_ route: WatchedShare) throws {
        if let old = shares.firstIndex(where: { $0.id == route.id }) { shares[old] = route }
        else {
            guard shares.count < 64 else { throw PikError.oversized }
            shares.append(route)
        }
    }
}

struct FollowStatus: Codable, Sendable, Equatable {
    enum Status: String, Codable, Sendable { case waiting, current, incomplete, unavailable }
    var checked: Date?
    var status: Status = .waiting
    private(set) var files: Set<String>?
    private(set) var additions = Set<String>()

    /// Never reset a known-good baseline when a page is missing or denied.
    /// The first complete scan is silent, as are repeats and renames.
    mutating func apply(_ snapshot: Set<String>, now: Date = .now) -> Int {
        let added = snapshot.subtracting(files ?? snapshot)
        additions = additions.intersection(snapshot).union(added)
        files = snapshot
        status = .current
        checked = now
        return added.count
    }

    mutating func failed(unavailable: Bool, now: Date = .now) {
        status = unavailable ? .unavailable : .incomplete
        checked = now
    }

    mutating func read() { additions.removeAll() }

    static func library(_ root: String, preferences: CatalogPreferences, index: DriveIndex) throws -> Set<String> {
        let roots = Set(preferences.roots.map(\.id))
        guard roots.contains(root), root.isEmpty || index.snapshot.rows[root]?.folder == true else { throw PikError.unavailable }
        let excluded = (preferences.policies[root]?.excluded ?? []).union(roots.subtracting([root]))
        var files = Set<String>()
        for file in index.descendants(of: root, excluding: excluded) where file.kind == .video {
            try Task.checkCancellation()
            files.insert(file.id)
        }
        return files
    }
}

extension PikPakClient {
    func reopen(_ route: WatchedShare) async throws -> OpenShare {
        guard route.path.count <= 24, route.share.isIdentifier, route.code.count <= 128 else { throw PikError.invalidInput }
        var opened = try await openShare(route.share, code: route.code, completeLimit: 5000)
        for id in route.path {
            try Task.checkCancellation()
            guard let match = opened.files.first(where: { $0.folder && $0.id == id }) else { throw PikError.unavailable }
            opened = try await shareFolder(opened, path: opened.parents + [match], completeLimit: 5000)
        }
        return opened
    }

    func snapshot(_ route: WatchedShare) async throws -> Set<String> {
        let opened = try await reopen(route)
        var visited = Set(route.path)
        var files = Set<String>()
        var queue = [CloudItem]()
        var pending = opened.files
        var index = 0
        var inspected = 0
        repeat {
            inspected += pending.count
            guard inspected <= 5000 else { throw PikError.oversized }
            for item in pending {
                guard visited.insert(item.id).inserted else { throw PikError.malformed }
                if item.folder { queue.append(item) }
                else { files.insert(item.id) }
            }
            try Task.checkCancellation()
            if index == queue.count { break }
            guard queue.count < 96 else { throw PikError.oversized }
            let next = queue[index]
            index += 1
            pending = try await shareFolder(opened, path: [next], completeLimit: 5000 - inspected).files
        } while true
        return files
    }
}
#endif
