import Foundation

struct PreviewLimits: Sendable, Equatable {
    var enabled = false
    var megabytes = 256
    var count = 2500
    var capacity: Int { min(4096, max(1, megabytes)) << 20 }
    var entries: Int { min(50_000, max(1, count)) }
}

extension AccountState {
    var previewLimits: PreviewLimits {
        get { localPreviews ?? PreviewLimits() }
        set { localPreviews = newValue }
    }
}

#if !arch(wasm32)
/// Each owning actor uses a separate directory of opaque hex keys. Signed links,
/// access tokens and service URLs do not go into the disk index.
struct BoundedDisk {
    private struct Entry {
        let url: URL
        let bytes: Int
        var access: Date
    }
    let directory: URL
    private(set) var limits = PreviewLimits()
    private var index: [String: Entry]?
    private(set) var used = 0
    var count: Int { index?.count ?? 0 }

    init(directory: URL) { self.directory = directory }

    mutating func configure(_ limits: PreviewLimits) {
        self.limits = limits
        if limits.enabled {
            inventory()
            trim()
        }
    }

    private static func valid(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private mutating func inventory() {
        guard index == nil else { return }
        index = [:]
        used = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        for file in files where Self.valid(file.lastPathComponent) {
            guard let info = try? file.resourceValues(forKeys: keys),
                  info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                  size >= 0, size <= 12 << 20 else { continue }
            index?[file.lastPathComponent] = Entry(url: file, bytes: size, access: info.contentModificationDate ?? .distantPast)
            used += size
        }
    }

    mutating func load(_ key: String, now: Date = .now) -> Data? {
        guard limits.enabled, let entry = index?[key] else { return nil }
        do {
            try AppGroup.regular(entry.url, maximum: 12 << 20)
            let data = try Data(contentsOf: entry.url, options: .mappedIfSafe)
            guard data.count == entry.bytes else { throw PikError.damaged }
            index?[key]?.access = now
            if now.timeIntervalSince(entry.access) > 300 {
                try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: entry.url.path)
            }
            return data
        } catch {
            used -= entry.bytes
            index?[key] = nil
            return nil
        }
    }

    mutating func store(_ data: Data, key: String, now: Date = .now) throws {
        guard limits.enabled else { return }
        guard Self.valid(key) else { throw PikError.unsafeFile }
        guard !data.isEmpty, data.count <= min(limits.capacity, 12 << 20) else { throw PikError.oversized }
        inventory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(key)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        used -= index?[key]?.bytes ?? 0
        index?[key] = Entry(url: file, bytes: data.count, access: now)
        used += data.count
        trim()
    }

    private mutating func trim() {
        guard used > limits.capacity || count > limits.entries, let index else { return }
        let sorted = index.sorted { ($0.value.access, $0.key) < ($1.value.access, $1.key) }
        for (key, entry) in sorted {
            guard used > limits.capacity || count > limits.entries else { break }
            do {
                if FileManager.default.fileExists(atPath: entry.url.path) {
                    try FileManager.default.removeItem(at: entry.url)
                }
                self.index?[key] = nil
                used -= entry.bytes
            } catch { continue }
        }
    }

    mutating func remove(prefix: String) throws {
        guard !prefix.isEmpty else { throw PikError.invalidInput }
        inventory()
        for key in Array(index?.keys.filter { $0.hasPrefix(prefix) } ?? []) {
            guard let entry = index?[key] else { continue }
            if FileManager.default.fileExists(atPath: entry.url.path) {
                try FileManager.default.removeItem(at: entry.url)
            }
            used -= entry.bytes
            index?[key] = nil
        }
    }

    mutating func clear() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        used = 0
        index = [:]
    }
}
#endif

#if !arch(wasm32)
extension PreviewLimits: Codable {}
#endif
