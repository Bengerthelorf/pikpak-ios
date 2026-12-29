import Foundation

struct FileFingerprint: Sendable, Equatable {
    let name: String
    let count: Int64
    let gcid: String

    static func normalized(_ value: String) -> String? {
        let token = value.trimmed
        guard token.utf8.count == 40, token.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return token.uppercased()
    }

    #if arch(wasm32)
    /// Same file as the bundled iOS playback fixture. The preview has no
    /// access to Documents or the compiled bundle.
    static let sample = FileFingerprint(name: "Lake.mp4", count: 2_403_590,
                                        gcid: "D673F89CCBD4EAE033BD585A698087067D3F9EDA")
    #else
    static func inspect(_ url: URL, progress: @escaping TransferProgress = { _,_,_ in }) throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL else { throw PikError.unsafeFile }
        #if os(iOS)
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        #endif
        let before = try Revision(url)
        let value = try ContentID.hash(url, progress: progress)
        try Task.checkCancellation()
        guard try Revision(url) == before else { throw PikError.stale }
        return FileFingerprint(name: url.lastPathComponent, count: before.size, gcid: value)
    }

    private struct Revision: Equatable {
        let size: Int64
        let updated: Date?
        let inode: UInt64?
        init(_ file: URL) throws {
            let fresh = URL(fileURLWithPath: file.path)
            size = try ContentID.length(fresh)
            let attributes = try FileManager.default.attributesOfItem(atPath: fresh.path)
            guard (attributes[.type] as? FileAttributeType) == .typeRegular else { throw PikError.unsafeFile }
            updated = attributes[.modificationDate] as? Date
            inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        }
    }
    #endif
}
