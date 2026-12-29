#if !arch(wasm32)
import Foundation

struct StagingIssue: Error, Sendable {
    let readBytes: Int64
    let deferred: Bool
}

/// PhotoKit can deliver many chunks before a request is cancelled. A single
/// owner writes them to a new staging file, never to an album or original.
final class BoundedMediaWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private let limit: Int64
    private var count: Int64 = 0
    private var failed = false

    init(url: URL, limit: Int64) throws {
        guard url.isFileURL, (1...FolderBackup.maximumFile).contains(limit) else { throw PikError.invalidInput }
        self.limit = limit
        #if os(iOS)
        try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try Data().write(to: url, options: .withoutOverwriting)
        #endif
        handle = try FileHandle(forWritingTo: url)
    }

    deinit { try? handle?.close() }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        failed = true
        try? handle?.close()
        handle = nil
    }

    /// Stop requesting data as soon as a chunk would exceed our allowance.
    func accept(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !failed, let handle else { return false }
        guard Int64(data.count) <= limit - count else {
            count = limit
            failed = true
            return false
        }
        do {
            try handle.write(contentsOf: data)
            count += Int64(data.count)
            return true
        } catch {
            failed = true
            return false
        }
    }

    func finish(sourceFailed: Bool) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw PikError.stale }
        self.handle = nil
        try handle.close()
        guard !failed, !sourceFailed, count > 0 else {
            throw StagingIssue(readBytes: count, deferred: failed ? limit < FolderBackup.maximumFile : sourceFailed)
        }
        return count
    }
}

extension FolderBackup {
    /// Do not use opaque photo identifiers as paths or remote filenames.
    func photoItem(filename: String, modified: Date?) -> Item? {
        guard filename.isSafeName, !filename.hasPrefix("."),
              !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let key = FolderReceipts.key(source: source, target: target, name: filename)
        return Item(name: filename, key: key, size: 0, modified: modified)
    }
}
#endif
