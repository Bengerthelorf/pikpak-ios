#if !arch(wasm32)
import Foundation

struct LocalFiles: Sendable {
    let root: URL
    let cache: URL
    var offline: URL { root.appendingPathComponent("Offline", isDirectory: true) }
    var staging: URL { root.appendingPathComponent("Transfers", isDirectory: true) }

    init(owner: String, container: URL? = nil) throws {
        let fm = FileManager.default
        let namespace = Digest.sha256(Data(owner.utf8)).hex
        let base = try container ?? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let caches = try container ?? fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        root = base.appendingPathComponent("Accounts/" + namespace, isDirectory: true)
        cache = caches.appendingPathComponent("PikPak/" + namespace, isDirectory: true)
        for var dir in [root, cache, offline, staging] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            #if os(iOS)
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try dir.setResourceValues(attributes)
            #endif
        }
    }

    func read<T: Decodable>(_ type: T.Type, name: String, cached: Bool = false) throws -> T? {
        let location = (cached ? cache : root).appendingPathComponent(try name.fileName())
        guard FileManager.default.fileExists(atPath: location.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: location, options: .mappedIfSafe))
    }

    func save<T: Encodable>(_ value: T, name: String, cached: Bool = false) throws {
        let location = (cached ? cache : root).appendingPathComponent(try name.fileName())
        let data = try JSONEncoder().encode(value)
        #if os(iOS)
        try data.write(to: location, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: location, options: .atomic)
        #endif
    }

    func listingName(_ parent: String) -> String {
        "listing-" + Digest.sha256(Data(parent.utf8)).hex + ".json"
    }

    func cacheUsage() -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: keys) else { return 0 }
        var result: Int64 = 0
        for case let path as URL in files {
            guard let values = try? path.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { continue }
            result += Int64(size)
        }
        return result
    }

    func clearCache() throws {
        let fm = FileManager.default
        for url in try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            try fm.removeItem(at: url)
        }
    }
}
#endif
