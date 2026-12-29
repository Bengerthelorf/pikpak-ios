import Foundation

struct OfflineLibrary {
    struct Folder: Identifiable {
        let path: [String]
        var id: [String] { path }
        var name: String { path.last ?? "" }
        var count: Int
        var bytes: Int64
    }
    var folders: [Folder] = []
    var files: [TransferJob] = []
    var all: [TransferJob] = []

    init(jobs: [TransferJob], path: [String] = [], search: String = "") {
        let query = search.trimmed
        let available = jobs.filter {
            $0.direction == .download && $0.stage == .complete && $0.folderPath.starts(with: path)
        }
        all = available.filter { job in
            query.isEmpty || job.item.name.localizedStandardContains(query) ||
                job.folderPath.dropFirst(path.count).contains { $0.localizedStandardContains(query) }
        }
        files = all.filter { !query.isEmpty || $0.folderPath.count == path.count }
        guard query.isEmpty else { return }
        let nested = all.filter { $0.folderPath.count > path.count }
        let groups = Dictionary(grouping: nested) { $0.folderPath[path.count] }
        folders = groups.map { name, children in
            let bytes = children.reduce(Int64(0)) { total, child in
                let addition = max(0, child.total)
                return total > Int64.max - addition ? Int64.max : total + addition
            }
            return Folder(path: path + [name], count: children.count, bytes: bytes)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

#if !arch(wasm32)
/// Unvisited directories are checkpointed separately from file downloads.
/// An interrupted walk can replay its last page because file jobs are deduplicated.
struct DownloadWalk: Codable, Sendable, Identifiable, Equatable {
    struct Folder: Codable, Sendable, Equatable {
        var id: String
        var path: [String]
    }
    var id = UUID()
    var title: String
    var remaining: [Folder]
    var visited = Set<String>()
    var added = 0
    var paused = false
    var failure: String?

    init(folder: CloudItem) throws {
        guard folder.folder, folder.id.isIdentifier else { throw PikError.invalidInput }
        title = try folder.name.fileName()
        remaining = [Folder(id: folder.id, path: [title])]
    }

    mutating func visit(_ folder: Folder, items: [CloudItem]) throws -> [CloudItem] {
        guard remaining.last == folder, folder.path.count <= 128, folder.path.allSatisfy(\.isSafeName) else {
            throw PikError.unsafeFile
        }
        remaining.removeLast()
        if !visited.insert(folder.id).inserted { return [] }
        var files = [CloudItem]()
        for item in items {
            guard item.id.isIdentifier, item.name.isSafeName, item.parent == folder.id else { throw PikError.unsafeFile }
            if item.folder {
                if !visited.contains(item.id) { remaining.append(Folder(id: item.id, path: folder.path + [item.name])) }
            } else { files.append(item) }
        }
        return files
    }
}

struct OfflineExport: Identifiable, Sendable {
    let id: UUID
    let directory: URL
    private let root: URL

    static func prepare(_ jobs: [TransferJob], files: LocalFiles, prefix: [String]) throws -> OfflineExport {
        let fm = FileManager.default
        let id = UUID()
        let root = fm.temporaryDirectory.appendingPathComponent("PikPak-Export-" + id.uuidString, isDirectory: true)
        let title = try (prefix.last ?? "PikPak").fileName()
        let directory = root.appendingPathComponent(title, isDirectory: true)
        guard !jobs.isEmpty else { throw PikError.invalidInput }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            #if os(iOS)
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
            #endif
            // Validate every directory before copying. Reserve directory names
            // first, so a file sharing a name can be exported with a suffix.
            var outputs = [(TransferJob, URL)]()
            for job in jobs {
                try Task.checkCancellation()
                guard job.stage == .complete, job.direction == .download, job.folderPath.starts(with: prefix),
                      job.folderPath.count <= 128 else { throw PikError.invalidInput }
                var folder = directory
                for component in job.folderPath.dropFirst(prefix.count) {
                    folder = folder.appendingPathComponent(try component.fileName(), isDirectory: true)
                }
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                outputs.append((job, folder))
            }
            for (job, folder) in outputs {
                try Task.checkCancellation()
                let source = try job.offlineURL(files)
                let canonical = source.resolvingSymlinksInPath().path
                guard canonical.hasPrefix(files.offline.resolvingSymlinksInPath().path + "/") else { throw PikError.unsafeFile }
                try AppGroup.regular(source)
                if job.total > 0, try ContentID.length(source) != job.total { throw PikError.damaged }
                let name = try job.item.name.fileName()
                var destination = folder.appendingPathComponent(name)
                var count = 1
                while fm.fileExists(atPath: destination.path) {
                    count += 1
                    let stem = job.item.stem
                    let candidate = stem + " (\(count))" + name.dropFirst(stem.count)
                    destination = folder.appendingPathComponent(try candidate.fileName())
                }
                try fm.copyItem(at: source, to: destination)
            }
            return OfflineExport(id: id, directory: directory, root: root)
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
}
#endif
