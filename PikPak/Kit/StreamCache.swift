#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension AccountState {
    var streamMegabytes: Int {
        get { [32, 128, 256, 512].contains(localStreamLimit ?? 0) ? localStreamLimit ?? 0 : 0 }
        set { localStreamLimit = newValue }
    }
}

/// One actor per account. Changing the policy or clearing data invalidates all
/// affected leases. A request still on the network can't resurrect a removed file.
actor StreamCache {
    private var disk: BoundedDisk
    private var leases = [String: UUID]()
    private var capacity = 0
    private var closed = false
    var bytes: Int { disk.used }

    init(directory: URL) { disk = BoundedDisk(directory: directory) }

    func configure(megabytes: Int) {
        guard !closed else { return }
        let limit = min(512, max(0, megabytes))
        guard limit != capacity else { return }
        capacity = limit
        leases.removeAll()
        disk.configure(PreviewLimits(enabled: limit > 0, megabytes: limit, count: 4096))
    }

    func lease(for id: String) throws -> UUID {
        guard capacity > 0, !closed else { throw PikError.unavailable }
        let prefix = Self.prefix(id)
        if let current = leases[prefix] { return current }
        if leases.count >= 4096 { leases.removeAll() }
        let lease = UUID()
        leases[prefix] = lease
        return lease
    }

    static func prefix(_ fileID: String) -> String {
        String(Digest.sha256(Data(fileID.utf8)).hex.prefix(32))
    }

    func read(_ key: String, expected: Int, lease: UUID) -> Data? {
        guard !closed, leases[String(key.prefix(32))] == lease, let wrapped = disk.load(key),
              wrapped.count == 32 + expected else { return nil }
        let data = Data(wrapped.dropFirst(32))
        guard Digest.sha256(data).elementsEqual(wrapped.prefix(32)) else { return nil }
        return data
    }

    func insert(_ data: Data, key: String, lease: UUID) {
        guard !Task.isCancelled, !closed, leases[String(key.prefix(32))] == lease, !data.isEmpty else { return }
        // A full disk or unavailable protected files must not stop playback.
        try? disk.store(Digest.sha256(data) + data, key: key)
    }

    func clear(fileID: String? = nil) throws {
        guard !closed else { throw PikError.ownerChanged }
        if let fileID {
            guard fileID.isIdentifier else { throw PikError.invalidInput }
            let prefix = Self.prefix(fileID)
            leases[prefix] = nil
            try disk.remove(prefix: prefix)
        } else {
            leases.removeAll()
            try disk.clear()
        }
    }

    func close() {
        closed = true
        leases.removeAll()
    }
}

protocol PlaybackByteStream: Sendable {
    var length: Int64 { get }
    var mime: String { get }
    func read(from offset: Int64, to end: Int64) async throws -> ProgressiveStream.Slice
}

extension PlaybackByteStream {
    /// AVFoundation can request an open-ended range, resume an earlier
    /// request, or give a suggested length that would overflow start + count.
    func requestWindow(start: Int64, current: Int64, count: Int, throughEnd: Bool) throws -> Range<Int64> {
        guard start >= 0, start <= length, current >= 0, count >= 0 else { throw PikError.invalidInput }
        let end = throughEnd ? length : start + min(Int64(count), length - start)
        let cursor = max(start, current)
        guard cursor <= end else { throw PikError.invalidInput }
        return cursor..<end
    }
}

/// The initial two-byte request establishes that the URL can be safely sought
/// and that a rendition can be identified independently of its signed query.
struct ProgressiveStream: PlaybackByteStream {
    struct Slice: Sendable {
        let data: Data
        let transferred: Int
    }

    static let blockSize: Int64 = 512 << 10
    let length: Int64
    let mime: String
    private let raw: URL
    private let validator: String?
    private let prefix: String
    private let revision: String
    private let lease: UUID
    private let cache: StreamCache
    private let transport: any HTTPTransport

    static func supports(_ source: MediaSource, file: CloudItem) -> Bool {
        guard file.kind.playable, file.id.isIdentifier, source.available,
              let url = source.url, url.absoluteString.asHTTPS != nil else { return false }
        let skip = ["m3u", "m3u8", "mpd", "ts", "m2ts", "ism", "isml"]
        return !skip.contains(url.pathExtension.lowercased()) &&
            (!source.original || !skip.contains(file.fileExtension))
    }

    static func open(_ source: MediaSource, file: CloudItem, cache: StreamCache,
                     transport: any HTTPTransport = RangeTransport.shared) async throws -> Self {
        guard supports(source, file: file), let url = source.url else { throw PikError.unavailable }
        let lease = try await cache.lease(for: file.id)
        let first = try await fetch(url, bytes: 0..<2, validator: nil, transport: transport)
        let total = try validate(first, bytes: 0..<2)
        guard total > 2 else { throw PikError.unavailable }
        if source.original, let size = file.bytes, size != total { throw PikError.stale }
        let rawType = first.header("Content-Type")?.components(separatedBy: ";").first?.trimmed.lowercased()
        var type = rawType ?? ""
        if type == "application/octet-stream" || type.isEmpty {
            let ext = url.pathExtension.lowercased().nonempty ?? (source.original ? file.fileExtension : "")
            switch ext {
            case "mp4", "m4v": type = "video/mp4"
            case "mov": type = "video/quicktime"
            case "m4a": type = "audio/mp4"
            case "mp3": type = "audio/mpeg"
            default: throw PikError.unavailable
            }
        }
        guard ["video/mp4", "video/x-m4v", "video/quicktime", "audio/mpeg", "audio/mp4",
               "audio/x-m4a", "audio/wav", "audio/x-wav", "audio/flac", "audio/aac"].contains(type)
        else { throw PikError.unavailable }

        let validator = Self.strongTag(first)

        let hash = file.hash?.uppercased() ?? ""
        let identifiedOriginal = source.original && file.bytes == total && hash.count == 40 && hash.allSatisfy(\.isHexDigit)
        guard validator != nil || identifiedOriginal else { throw PikError.unavailable }

        let origin = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let identity = [source.id, String(source.original), type, String(total), hash, validator ?? "",
                        origin?.host ?? "", String(origin?.port ?? 443), origin?.percentEncodedPath ?? ""]
        let digest = Digest.sha256(try JSONEncoder().encode(identity)).hex
        try Task.checkCancellation()
        return Self(length: total, mime: type, raw: url, validator: validator, prefix: StreamCache.prefix(file.id),
                    revision: digest, lease: lease, cache: cache, transport: transport)
    }

    /// Returns at most the remainder of one block. AVFoundation can cancel
    /// between blocks, including an open-ended request for a very large file.
    func read(from offset: Int64, to end: Int64) async throws -> Slice {
        guard offset >= 0, offset < end, end <= length else { throw PikError.invalidInput }
        try Task.checkCancellation()
        let start = offset / Self.blockSize * Self.blockSize
        let finish = start + min(Self.blockSize, length - start)
        let range = start..<finish
        let block = Digest.sha256(Data((revision + "." + String(start)).utf8)).hex
        let key = prefix + block.prefix(32)
        let data: Data
        let transferred: Int
        if let cached = await cache.read(key, expected: Int(finish - start), lease: lease) {
            data = cached
            transferred = 0
        } else {
            let reply = try await Self.fetch(raw, bytes: range, validator: validator, transport: transport)
            guard try Self.validate(reply, bytes: range) == length else { throw PikError.stale }
            if let validator, reply.header("ETag")?.trimmed != validator { throw PikError.stale }
            try Task.checkCancellation()
            data = reply.data
            transferred = data.count
            await cache.insert(data, key: key, lease: lease)
        }
        try Task.checkCancellation()
        let local = Int(offset - start)..<Int(min(finish, end) - start)
        return Slice(data: data.subdata(in: local), transferred: transferred)
    }

    static func strongTag(_ first: HTTPReply) -> String? {
        let tag = first.header("ETag")?.trimmed
        return tag.flatMap { value -> String? in
            guard value.utf8.count <= 512, value.utf8.count > 2, value.first == "\"", value.last == "\"",
                  value.dropFirst().dropLast().utf8.allSatisfy({ (33...126).contains($0) && $0 != 34 })
            else { return nil }
            return value
        }
    }

    static func fetch(_ url: URL, bytes: Range<Int64>, validator: String?,
                              transport: any HTTPTransport) async throws -> HTTPReply {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.httpMethod = "GET"
        request.setValue("bytes=\(bytes.lowerBound)-\(bytes.upperBound - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let validator { request.setValue(validator, forHTTPHeaderField: "If-Range") }
        return try await transport.send(request, limit: Int(bytes.upperBound - bytes.lowerBound))
    }

    static func validate(_ reply: HTTPReply, bytes: Range<Int64>) throws -> Int64 {
        let prefix = "bytes \(bytes.lowerBound)-\(bytes.upperBound - 1)/"
        let line = reply.header("Content-Range")?.trimmed.lowercased() ?? ""
        let encoding = reply.header("Content-Encoding")?.trimmed.lowercased() ?? "identity"
        guard reply.status == 206, encoding == "identity", reply.data.count == bytes.upperBound - bytes.lowerBound,
              line.hasPrefix(prefix), let total = Int64(line.dropFirst(prefix.count)),
              total >= bytes.upperBound else { throw PikError.damaged }
        return total
    }
}
#endif
