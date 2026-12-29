#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct DownloadRequest: Sendable {
    let id: UUID
    let url: URL
    let staging: URL
    let length: Int64?
    let hash: String?
    let fileID: String
}

protocol DownloadProvider: Sendable {
    func retrieve(_ request: DownloadRequest, progress: @escaping TransferProgress) async throws
    func discard(id: UUID) async
}

extension DownloadProvider {
    func discard(id: UUID) async {}
}

/// Range-based implementation used for rate-limited downloads. Only append a
/// chunk after validating its offset, length and the current object's identity.
struct RangeDownloader: DownloadProvider {
    let http: any HTTPTransport
    var rateLimit: Int = 0
    var chunkBytes: Int = 4 << 20

    func retrieve(_ request: DownloadRequest, progress: @escaping TransferProgress) async throws {
        let fm = FileManager.default
        let destination = request.staging
        let meta = destination.appendingPathExtension("identity")
        let identity = Data("\(request.fileID)\n\(request.length ?? -1)\n\(request.hash ?? "")".utf8)
        let mayResume = request.hash != nil && request.length != nil && (try? Data(contentsOf: meta)) == identity
        if !mayResume || !fm.fileExists(atPath: destination.path) {
            try Data().write(to: destination, options: .atomic)
            try identity.write(to: meta, options: .atomic)
        }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        var offset = Int64(try file.seekToEnd())
        var total = request.length
        if let total, offset > total { try file.truncate(atOffset: 0); offset = 0 }
        let clock = ContinuousClock()
        let start = clock.now
        var received: Int64 = 0
        progress(.downloading, offset, total ?? 0)
        while total == nil || offset < (total ?? 0) {
            try Task.checkCancellation()
            let count = Int64(rateLimit > 0 ? min(chunkBytes, max(65536, rateLimit / 2)) : chunkBytes)
            guard count > 0, offset < Int64.max - count else { throw PikError.oversized }
            let end = min(offset + count, total ?? Int64.max) - 1
            var payload = URLRequest(url: request.url)
            payload.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            payload.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let response = try await http.send(payload, limit: max(chunkBytes, 8 << 20))
            if response.status == 206 {
                let pattern = #"^bytes (\d+)-(\d+)/(\d+)$"#
                guard let parts = response.header("Content-Range")?.captures(pattern),
                      let first = Int64(parts[1]), let last = Int64(parts[2]), let length = Int64(parts[3]),
                      first == offset, last >= first, last <= end, last < length,
                      total == nil || total == length, response.data.count == last - first + 1
                else { throw PikError.damaged }
                total = length
            } else if response.status == 200 {
                guard total == nil || total == Int64(response.data.count) else { throw PikError.damaged }
                try file.truncate(atOffset: 0)
                offset = 0
                total = Int64(response.data.count)
            } else {
                throw PikError.service(response.status, "")
            }
            try Task.checkCancellation()
            try file.write(contentsOf: response.data)
            offset += Int64(response.data.count)
            received += Int64(response.data.count)
            progress(.downloading, offset, total ?? 0)
            if rateLimit > 0 {
                try await clock.sleep(until: start.advanced(by: .seconds(Double(received) / Double(rateLimit))))
            }
        }
        try file.synchronize()
        try? fm.removeItem(at: meta)
    }
}

extension PikPakClient {
    nonisolated func download(_ item: CloudItem, id: UUID, to destination: URL, staging: URL,
                              provider: any DownloadProvider, progress: @escaping TransferProgress) async throws {
        let fm = FileManager.default
        let info = try await details(item.id)
        guard !info.item.folder, let url = info.download else { throw PikError.unavailable }
        if let size = item.bytes, let actual = info.item.bytes, size != actual { throw PikError.stale }
        if let hash = item.hash, let actual = info.item.hash, hash.uppercased() != actual.uppercased() { throw PikError.stale }
        let expected = info.item.bytes ?? item.bytes
        let hash = info.item.hash ?? item.hash
        if let expected, let free = try? fm.attributesOfFileSystem(forPath: staging.deletingLastPathComponent().path)[.systemFreeSize] as? NSNumber {
            let existing = (try? ContentID.length(staging)) ?? 0
            if expected - existing > free.int64Value { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let request = DownloadRequest(id: id, url: url, staging: staging, length: expected, hash: hash, fileID: item.id)
        try await provider.retrieve(request, progress: progress)
        try await checkActive()
        let count = try ContentID.length(staging)
        guard expected == nil || count == expected else { throw PikError.damaged }
        if let hash, hash.count == 40, hash.allSatisfy(\.isHexDigit) {
            let actual = try ContentID.hash(staging, stage: .verifying, progress: progress)
            guard actual == hash.uppercased() else {
                try? fm.removeItem(at: staging)
                throw PikError.damaged
            }
        }
        try await checkActive()
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: destination.path) else { throw PikError.duplicate }
        try fm.moveItem(at: staging, to: destination)
    }
}

struct InputFile: Sendable {
    var source: URL
    var name: String
    var directories: [String]
}

enum InputTree {
    static func read(_ url: URL) throws -> [InputFile] {
        let fm = FileManager.default
        let fields: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        var queue: [(URL, [String])] = [(url, [])]
        var files: [InputFile] = []
        while let (current, parents) = queue.popLast() {
            try Task.checkCancellation()
            let flags = try current.resourceValues(forKeys: fields)
            if flags.isSymbolicLink == true { throw PikError.unsafeFile }
            let name = try current.lastPathComponent.fileName()
            if flags.isRegularFile == true {
                files.append(InputFile(source: current, name: name, directories: parents))
            } else if flags.isDirectory == true {
                guard parents.count < 128 else { throw PikError.unsafeFile }
                let children = try fm.contentsOfDirectory(at: current, includingPropertiesForKeys: Array(fields),
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants])
                queue += children.map { ($0, parents + [name]) }
            }
        }
        return files
    }
}
#endif
