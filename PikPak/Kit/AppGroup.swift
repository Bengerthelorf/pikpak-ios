#if !arch(wasm32)
import Foundation

/// This file is compiled into all three products. The shared container is
/// deliberately limited to a mailbox, an opaque account scope and a widget
/// snapshot. Login secrets and service credentials are never serialized here.
enum AppGroup {
    static let widget = "PikPakContinuePlaying"
    static let folders = "PikPakHomeFolders"
    static let scheme = "pikpak-ios"
    static var container: URL? {
        #if os(iOS)
        guard let value = Bundle.main.object(forInfoDictionaryKey: "PikPakAppGroup") as? String,
              value.hasPrefix("group."), !value.contains("$(") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: value)
        #else
        return nil
        #endif
    }

    static func snapshot(_ root: URL) -> URL { root.appendingPathComponent("ContinuePlaying.json") }
    static func folderSnapshot(_ root: URL) -> URL { root.appendingPathComponent("HomeFolders.json") }
    static func owner(_ root: URL) -> URL { root.appendingPathComponent("Profile") }
    static func inbox(_ root: URL) -> URL { root.appendingPathComponent("Incoming", isDirectory: true) }

    static func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var location = url
        try location.setResourceValues(values)
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    static func profile(in root: URL) throws -> String? {
        let file = owner(root)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let value = try String(contentsOf: file, encoding: .utf8)
        guard validScope(value) else { throw InboxFailure.invalid }
        return value
    }

    static func validScope(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func regular(_ file: URL, maximum: Int? = nil) throws {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard file.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size >= 0, size <= (maximum ?? .max) else { throw InboxFailure.invalid }
    }
    static func directory(_ path: URL) throws {
        let values = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard path.isFileURL, values.isDirectory == true, values.isSymbolicLink != true else { throw InboxFailure.invalid }
    }
}

struct ResumeSnapshot: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable, Identifiable {
        var id: UUID
        var item: String
        var title: String
        var subtitle: String
        var progress: Double
        var picture: Data?
        var link: URL? { URL(string: AppGroup.scheme + "://resume/" + id.uuidString) }
    }
    let scope: String
    var rows: [Row]

    static func read(in root: URL) throws -> ResumeSnapshot {
        let url = AppGroup.snapshot(root)
        try AppGroup.regular(url, maximum: 1 << 20)
        let value = try JSONDecoder().decode(ResumeSnapshot.self, from: Data(contentsOf: url))
        guard value.scope == (try AppGroup.profile(in: root)), value.rows.count <= 3,
              value.rows.allSatisfy({ (0...1).contains($0.progress) && $0.item.utf8.count <= 256 &&
                  $0.title.count <= 256 && $0.subtitle.count <= 256 && ($0.picture?.count ?? 0) <= 160 << 10 })
        else { throw InboxFailure.invalid }
        return value
    }

    func resolve(_ link: URL, scope account: String) -> Row? {
        guard account == scope, link.scheme == AppGroup.scheme, link.host == "resume", link.user == nil,
              link.password == nil, link.port == nil, link.query == nil, link.fragment == nil,
              let id = UUID(uuidString: link.lastPathComponent), link.path == "/" + id.uuidString else { return nil }
        return rows.first { $0.id == id }
    }
}

struct HomeSnapshot: Codable, Sendable, Equatable {
    struct Row: Codable, Sendable, Equatable, Identifiable {
        let id: UUID
        let title: String
        var link: URL? { URL(string: AppGroup.scheme + "://folder/" + id.uuidString) }
    }
    let scope: String
    let rows: [Row]

    static func read(in root: URL) throws -> Self {
        let url = AppGroup.folderSnapshot(root)
        try AppGroup.regular(url, maximum: 32 << 10)
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard value.scope == (try AppGroup.profile(in: root)), (1...4).contains(value.rows.count),
              Set(value.rows.map(\.id)).count == value.rows.count,
              value.rows.allSatisfy({ !$0.title.isEmpty && $0.title.utf8.count <= 1024 &&
                  !$0.title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) })
        else { throw InboxFailure.invalid }
        return value
    }
}

enum InboxFailure: Error { case invalid, missingGroup, unsupported }

struct PendingImport: Identifiable, Codable, Sendable, Equatable {
    struct File: Identifiable, Codable, Sendable, Equatable {
        let id: UUID
        let name: String
        init(id: UUID = UUID(), name: String) throws {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  name.utf8.count <= 255, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { throw InboxFailure.invalid }
            self.id = id
            self.name = name
        }
        func url(in directory: URL) -> URL { directory.appendingPathComponent(id.uuidString) }

        /// Keep an independent copy before the item provider revokes its URL.
        /// The originating app supplies only a display name, never a path in
        /// our container or a reference to a previously staged attachment.
        static func stage(_ source: URL, suggested: String?, extensionHint: String?, directory: URL) throws -> Self {
            guard source.isFileURL, (source.host ?? "").isEmpty || source.host == "localhost",
                  source.user == nil, source.password == nil, source.port == nil,
                  source.query == nil, source.fragment == nil,
                  UUID(uuidString: directory.lastPathComponent) != nil else { throw InboxFailure.invalid }
            let inbox = directory.deletingLastPathComponent()
            let root = inbox.deletingLastPathComponent()
            guard inbox.lastPathComponent == AppGroup.inbox(root).lastPathComponent else { throw InboxFailure.invalid }
            try AppGroup.directory(inbox)
            try AppGroup.directory(directory)
            try AppGroup.regular(source)
            let origin = source.standardizedFileURL.resolvingSymlinksInPath().path
            let container = root.standardizedFileURL.resolvingSymlinksInPath().path
            guard !origin.hasPrefix(container + "/") else { throw InboxFailure.invalid }

            var title = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if title.isEmpty { title = source.lastPathComponent }
            if (title as NSString).pathExtension.isEmpty {
                let ext = source.pathExtension.isEmpty ? extensionHint : source.pathExtension
                if let ext, !ext.isEmpty { title += "." + ext }
            }
            let file = try Self(name: title)
            let output = file.url(in: directory)
            try FileManager.default.copyItem(at: source, to: output)
            try AppGroup.regular(output)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: output.path)
            #endif
            return file
        }
    }
    let id: UUID
    let created: Date
    var scope: String?
    var text: String
    var files: [File]
    var empty: Bool { files.isEmpty && text.isEmpty }

    init(id: UUID = UUID(), scope: String?, created: Date = .now) {
        self.id = id
        self.scope = scope
        self.created = created
        files = []
        text = ""
    }

    func folder(in root: URL) -> URL { AppGroup.inbox(root).appendingPathComponent(id.uuidString, isDirectory: true) }

    func prepare(in root: URL) throws {
        let base = AppGroup.inbox(root)
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try AppGroup.directory(base)
        var destination = folder(in: root)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try destination.setResourceValues(flags)
        #endif
    }

    func validate(in root: URL) throws {
        guard !empty, files.count <= 30, text.utf8.count <= 32768,
              scope.map(AppGroup.validScope) ?? true,
              Set(files.map(\.id)).count == files.count else { throw InboxFailure.invalid }
        try AppGroup.directory(AppGroup.inbox(root))
        let dir = folder(in: root)
        try AppGroup.directory(dir)
        for file in files {
            _ = try File(id: file.id, name: file.name)
            try AppGroup.regular(file.url(in: dir))
        }
    }

    /// Publish the manifest last. A cancelled extension can never leave a
    /// partially copied attachment eligible for import.
    func commit(in root: URL) throws {
        try validate(in: root)
        let file = folder(in: root).appendingPathComponent("manifest.json")
        try AppGroup.write(JSONEncoder().encode(self), to: file)
    }

    func discard(in root: URL) throws {
        try AppGroup.directory(AppGroup.inbox(root))
        let dir = folder(in: root)
        try AppGroup.directory(dir)
        try FileManager.default.removeItem(at: dir)
    }

    static func list(in root: URL, account: String, now: Date = .now) throws -> [Self] {
        let fm = FileManager.default
        let inbox = AppGroup.inbox(root)
        guard AppGroup.validScope(account), fm.fileExists(atPath: inbox.path) else { return [] }
        try AppGroup.directory(inbox)
        var results = [Self]()
        for dir in try fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.contentModificationDateKey]) {
            guard let id = UUID(uuidString: dir.lastPathComponent), id.uuidString == dir.lastPathComponent,
                  (try? AppGroup.directory(dir)) != nil else { continue }
            let manifest = dir.appendingPathComponent("manifest.json")
            guard (try? AppGroup.regular(manifest, maximum: 256 << 10)) != nil,
                  let data = try? Data(contentsOf: manifest),
                  let entry = try? JSONDecoder().decode(Self.self, from: data), entry.id == id else {
                if let date = try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   now.timeIntervalSince(date) > 86400, !fm.fileExists(atPath: manifest.path) {
                    try? fm.removeItem(at: dir)
                }
                continue
            }
            if now.timeIntervalSince(entry.created) > 7 * 86400 {
                try? entry.discard(in: root)
                continue
            }
            guard entry.scope == nil || entry.scope == account, (try? entry.validate(in: root)) != nil else { continue }
            results.append(entry)
        }
        return results.sorted { $0.created < $1.created }
    }
}
#endif
#if !arch(wasm32)
/// The index activity has no access to file names, paths or account IDs.
struct IndexPulse: Codable, Hashable, Sendable {
    let processed: Int
}

/// These three aggregate values are the entire transfer lock-screen payload.
struct TransferPulse: Codable, Hashable, Sendable {
    var pending: Int
    var progress: Double
    var bytesPerSecond: Int64
}
#endif

#if os(iOS)
import ActivityKit
struct IndexAttributes: ActivityAttributes {
    typealias ContentState = IndexPulse
    let started: Date
}

struct TransferAttributes: ActivityAttributes {
    typealias ContentState = TransferPulse
}
#endif
