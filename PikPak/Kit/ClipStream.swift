import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ClipPolicy {
    static let seconds = 12
    static let deadline = 20
    static let maximumBytes: Int64 = 8 << 20
    static let requests = 5
    #if !arch(wasm32)
    static func choose(_ sources: [MediaSource], for file: CloudItem) -> MediaSource? {
        guard file.kind == .video else { return nil }
        let allowed = sources.filter {
            $0.available && ProgressiveStream.supports($0, file: file)
        }
        let small = allowed.filter { !$0.original && (1...720).contains($0.height ?? 0) }
        return small.min { ($0.height ?? 0) < ($1.height ?? 0) } ?? allowed.first
    }
    #endif
}

#if !arch(wasm32)
/// Per-presentation memory only. Reserve the entire range before issuing it,
/// even if a request fails. Parallel AVFoundation reads share the same tasks.
actor ClipStream: PlaybackByteStream {
    private static let block: Int64 = 2 << 20
    nonisolated let length: Int64
    nonisolated let mime: String
    private let url: URL
    private let validator: String?
    private let transport: any HTTPTransport
    private var remaining: Int64
    private var budget: Int
    private var blocks: [Int64: Task<Data, Error>] = [:]
    private var closed = false
    private var reported = Set<Int64>()

    private init(length: Int64, mime: String, url: URL, first: HTTPReply, transport: any HTTPTransport) {
        self.length = length
        self.mime = mime
        self.url = url
        self.transport = transport
        validator = ProgressiveStream.strongTag(first)
        remaining = ClipPolicy.maximumBytes - Int64(first.data.count)
        budget = ClipPolicy.requests - 1
        blocks[0] = Task { first.data }
    }

    static func open(_ source: MediaSource, file: CloudItem,
                     transport: (any HTTPTransport)? = nil) async throws -> ClipStream {
        guard ClipPolicy.choose([source], for: file) != nil, let url = source.url else { throw PikError.unavailable }
        let client = transport ?? RangeTransport(configuration: .ephemeral, maximumRequests: ClipPolicy.requests)
        try Task.checkCancellation()
        let first = try await ProgressiveStream.fetch(url, bytes: 0..<block, validator: nil, transport: client)
        try Task.checkCancellation()
        guard !first.data.isEmpty, first.data.count <= block else { throw PikError.damaged }
        let size = Int64(first.data.count)
        let length = try ProgressiveStream.validate(first, bytes: 0..<size)
        guard size == min(length, block) else { throw PikError.damaged }
        if source.original, let bytes = file.bytes, bytes != length { throw PikError.stale }
        let header = first.header("Content-Type")?.split(separator: ";").first.map { String($0).trimmed.lowercased() }
        let mime: String
        switch header {
        case "video/mp4", "video/x-m4v": mime = "video/mp4"
        case "video/quicktime": mime = "video/quicktime"
        case nil, "application/octet-stream":
            let ext = url.pathExtension.lowercased().nonempty ?? (source.original ? file.fileExtension : "mp4")
            guard ["mp4", "mov", "m4v"].contains(ext) else { throw PikError.unavailable }
            mime = ext == "mov" ? "video/quicktime" : "video/mp4"
        default: throw PikError.unavailable
        }
        return ClipStream(length: length, mime: mime, url: url, first: first, transport: client)
    }

    func read(from offset: Int64, to end: Int64) async throws -> ProgressiveStream.Slice {
        guard !closed else { throw CancellationError() }
        try Task.checkCancellation()
        guard offset >= 0, offset < end, end <= length else { throw PikError.invalidInput }
        let start = offset / Self.block * Self.block
        let count = min(Self.block, length - start)
        let job: Task<Data, Error>
        if let existing = blocks[start] { job = existing }
        else {
            guard remaining >= count && budget > 0 else { throw PikError.oversized }
            remaining -= count
            budget -= 1
            let bytes = start..<(start + count)
            job = Task { [url, validator, transport, length] in
                try Task.checkCancellation()
                let response = try await ProgressiveStream.fetch(url, bytes: bytes, validator: validator, transport: transport)
                try Task.checkCancellation()
                guard try ProgressiveStream.validate(response, bytes: bytes) == length else { throw PikError.stale }
                if let validator, ProgressiveStream.strongTag(response) != validator { throw PikError.stale }
                return response.data
            }
            blocks[start] = job
        }
        let data = try await job.value
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let lower = Int(offset - start)
        let upper = Int(min(end - start, count))
        let slice = data.subdata(in: lower..<upper)
        return ProgressiveStream.Slice(data: slice, transferred: reported.insert(start).inserted ? data.count : 0)
    }

    func close() {
        closed = true
        for task in blocks.values { task.cancel() }
        blocks.removeAll()
    }
}
#endif
