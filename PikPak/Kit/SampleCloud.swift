import Foundation

/// The sample workspace owns this value in memory. It has no transport,
/// credentials or file system. It exercises the same typed models as the app.
struct SampleCloud: Sendable {
    static let resource = "https://example.invalid/Sunrise.mov"
    static let sharedID = "islands"

    private struct Request: Sendable {
        let file: CloudItem
        var percent = 0

        var task: CloudTask {
            let phase = percent == 100 ? "PHASE_TYPE_COMPLETE" : "PHASE_TYPE_RUNNING"
            return CloudTask(id: file.id, name: file.name, phase: phase,
                             progress: Double(percent) / 100, message: "",
                             fileID: file.id, size: file.bytes, created: file.created)
        }
    }

    private struct Share: Sendable {
        let link: ShareLink
        let expires: Date?
        let rows: [String: [CloudItem]]
        var available: Bool { expires.map { $0 > .now } ?? true }
    }

    private var requests = [Request]()
    private var shares = [Share]()
    private var followed = Set<String>()

    var tasks: [CloudTask] { requests.map(\.task) }
    var running: Bool { requests.contains { $0.percent < 100 } }

    mutating func prepare() {
        let title = L("海岛拍摄素材")
        let link = ShareLink(sampleID: Self.sharedID, title: title, code: "", created: .now)
        let images = CloudItem(id: "stills", name: L("剧照"), folder: true)
        let video = CloudItem(id: "lagoon", name: L("泻湖日落.mov"), bytes: 214_850_300, hash: "sample-lagoon")
        let photo = CloudItem(id: "beach", name: L("沙滩.jpg"), parent: images.id, bytes: 3_420_000, hash: "sample-beach")
        shares = [Share(link: link, expires: nil, rows: ["": [images, video], images.id: [photo]])]
        followed = []
        requests = []
    }

    private func filename(_ input: String, name: String) throws -> String {
        let link = try Incoming.offline(input)
        if !name.trimmed.isEmpty { return try name.trimmed.fileName() }
        guard let url = URLComponents(string: link) else { throw PikError.invalidInput }
        let value = url.scheme?.lowercased() == "magnet" ?
            url.queryItems?.first(where: { $0.name == "dn" })?.value : url.path.split(separator: "/").last.map(String.init)
        if let value, value.isSafeName { return value }
        return L("示例视频.mp4")
    }

    func preview(_ input: String) throws -> ResourceListing {
        let name = try filename(input, name: "")
        return ResourceListing(rows: [ResourceEntry(path: name, bytes: 125_600_000, folder: false)])
    }

    mutating func enqueue(_ inputs: [String], name: String, parent: String, existing: [CloudItem]) throws {
        guard !inputs.isEmpty, inputs.count <= 100 else { throw PikError.invalidInput }
        let pending = requests.filter { $0.file.parent == parent && $0.percent < 100 }
        var occupied = Set((existing + pending.map(\.file)).map { $0.name.lowercased() })
        let batch = try inputs.map { raw -> Request in
            let name = try filename(raw, name: inputs.count == 1 ? name : "")
            let id = UUID().uuidString
            let file = CloudItem(id: id, name: name, parent: parent, bytes: 125_600_000,
                                 modified: .now, created: .now, hash: "sample-" + id)
            return Request(file: try Self.disambiguate(file, names: &occupied))
        }
        requests.insert(contentsOf: batch, at: 0)
    }

    mutating func advance() -> [CloudItem] {
        var results = [CloudItem]()
        for index in requests.indices where requests[index].percent < 100 {
            requests[index].percent = min(100, requests[index].percent + 10)
            if requests[index].percent == 100 { results.append(requests[index].file) }
        }
        return results
    }

    mutating func removeTask(_ id: String) { requests.removeAll { $0.file.id == id } }

    func records(owned: Bool) -> [ShareLink] {
        shares.filter { $0.available && (owned ? $0.link.id != Self.sharedID : isFollowing($0.link.id)) }.map(\.link)
    }

    mutating func create(_ items: [CloudItem], index: DriveIndex?, protected: Bool, days: Int) throws -> ShareLink {
        guard let index, !items.isEmpty, [1, 7, 30, -1].contains(days) else { throw PikError.invalidInput }
        let selection = Set(items.map(\.id))
        var contents = [CloudItem]()
        for item in items.unique(by: \.id) {
            guard var root = index.snapshot.rows[item.id] else { throw PikError.stale }
            if index.path(root).contains(where: { selection.contains($0.id) }) { continue }
            root.parent = ""
            contents.append(root)
            if root.folder { contents += index.descendants(of: root.id) }
        }
        guard let first = contents.first else { throw PikError.stale }
        let id = "demo-" + UUID().uuidString.prefix(8).lowercased()
        let title = items.count == 1 ? first.name : "\(first.name) + \(items.count - 1)"
        let link = ShareLink(sampleID: id, title: title, code: protected ? String(UUID().uuidString.prefix(4)) : "", created: .now)
        let expiry = days < 0 ? nil : Date().addingTimeInterval(Double(days) * 86400)
        shares.insert(Share(link: link, expires: expiry, rows: Dictionary(grouping: contents, by: \.parent)), at: 0)
        return link
    }

    func open(_ id: String, code: String, path: [CloudItem] = []) throws -> OpenShare {
        guard let entry = shares.first(where: { $0.link.id == id.trimmed && $0.available }) else { throw PikError.unavailable }
        guard entry.link.code.isEmpty || entry.link.code == code.trimmed else { throw PikError.wrongPassword }
        var parent = ""
        for folder in path {
            guard entry.rows[parent]?.contains(where: { $0.id == folder.id && $0.folder }) == true else { throw PikError.stale }
            parent = folder.id
        }
        return OpenShare(id: entry.link.id, token: "", code: entry.link.code, parents: path, files: entry.rows[parent] ?? [])
    }

    func isFollowing(_ id: String) -> Bool { followed.contains(id) }
    mutating func follow(_ id: String) { followed.insert(id) }

    mutating func revoke(_ id: String, owned: Bool) {
        if owned, id != Self.sharedID { shares.removeAll { $0.link.id == id } }
        followed.remove(id)
    }

    func copies(_ share: OpenShare, selected: Set<String>, parent: String, existing: [CloudItem]) throws -> [CloudItem] {
        let opened = try open(share.id, code: share.code, path: share.parents)
        let roots = opened.files.filter { selected.contains($0.id) }
        guard !roots.isEmpty, selected.count == roots.count, let entry = shares.first(where: { $0.link.id == opened.id }) else {
            throw PikError.stale
        }
        var names = Set(existing.map { $0.name.lowercased() })
        var queue = try roots.map { (try Self.disambiguate($0, names: &names), parent) }
        var copies = [CloudItem]()
        var i = 0
        while i < queue.count {
            let (file, destination) = queue[i]
            let copy = CloudItem(id: UUID().uuidString, name: file.name, parent: destination, folder: file.folder,
                                 bytes: file.bytes, modified: .now, created: .now, hash: file.hash)
            copies.append(copy)
            if file.folder { queue += (entry.rows[file.id] ?? []).map { ($0, copy.id) } }
            i += 1
        }
        return copies
    }

    private static func disambiguate(_ item: CloudItem, names: inout Set<String>) throws -> CloudItem {
        var copy = item
        var n = 1
        while !names.insert(copy.name.lowercased()).inserted {
            n += 1
            let base = item.folder ? item.name : item.stem
            copy.name = try (base + " (\(n))" + item.name.dropFirst(base.count)).fileName()
        }
        return copy
    }
}
