import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PikPakKit

private actor ClipHost: HTTPTransport {
    let length: Int
    let mime: String
    let corrupt: Bool
    private(set) var reads = [Range<Int>]()
    init(_ length: Int, type: String = "video/mp4; codec=avc1", corrupt: Bool = false) {
        self.length = length
        mime = type
        self.corrupt = corrupt
    }
    func send(_ request: URLRequest, limit: Int) async throws -> HTTPReply {
        let range = (request.value(forHTTPHeaderField: "Range") ?? "").dropFirst(6)
            .split(separator: "-").compactMap { Int($0) }
        guard range.count == 2, range[0] < length, (1...(2 << 20)).contains(limit),
              range[1] - range[0] + 1 == limit, request.value(forHTTPHeaderField: "Authorization") == nil,
              range[0] == 0 || request.value(forHTTPHeaderField: "If-Range") == "\"clip\"" else {
            throw PikError.invalidInput
        }
        let start = range[0]
        let end = min(length, range[1] + 1)
        reads.append(start..<end)
        return HTTPReply(data: Data(repeating: UInt8(start >> 21), count: end - start), status: 206,
                         headers: ["Content-Range": "bytes \(start)-\(end - 1)/\(length)", "Content-Type": mime,
                                   "ETag": corrupt && start > 0 ? "\"different\"" : "\"clip\""])
    }
}

struct ClipStreamTests {
    let file = CloudItem(id: "video-id", name: "episode.mp4", bytes: 20 << 20)
    private func media(_ name: String = "video.mp4", height: Int = 480, blocked: Bool = false, original: Bool = false) -> MediaSource {
        MediaSource(id: name, label: "Preview", url: URL(string: "https://example.invalid/" + name),
                    original: original, height: height, requiresQuota: blocked)
    }

    @Test func picksASmallPermittedProgressiveRendition() {
        let list = [media("original.mp4", original: true), media("list.m3u8", height: 360), media("hd", height: 720),
                    media("blocked", height: 320, blocked: true), media("sd", height: 480)]
        #expect(ClipPolicy.choose(list, for: file)?.id == "sd")
        #expect(ClipPolicy.choose([list[1],list[3]], for: file) == nil)
        #expect(ClipPolicy.choose([list[0]], for: file)?.original == true)
        #expect(ClipPolicy.choose(list, for: CloudItem(id: "song", name: "audio.m4a")) == nil)
        #expect(ClipPolicy.seconds == 12 && ClipPolicy.deadline == 20)
    }

    @Test func parallelReadsShareBlocksAndBudgetCannotBeBypassedBySeeking() async throws {
        let host = ClipHost(20 << 20)
        let reader = try await ClipStream.open(media(), file: file, transport: host)
        #expect(reader.mime == "video/mp4")
        let step: Int64 = 2 << 20
        let first = try await reader.read(from: 0, to: 2)
        #expect(first.data == Data([0,0]))
        async let a = reader.read(from: step, to: step + 8)
        async let b = reader.read(from: step + 55, to: step + 56)
        let both = try await (a,b)
        #expect(both.0.transferred + both.1.transferred == Int(step))
        #expect(both.1.data == Data([1]))
        _ = try await reader.read(from: 9 * step, to: 10 * step)
        _ = try await reader.read(from: 2 * step, to: 2 * step + 1)
        await #expect(throws: PikError.oversized) { try await reader.read(from: step * 3, to: step * 4) }
        let reads = await host.reads
        #expect(reads.count == 4 && reads.reduce(0) { $0 + $1.count } == 8 << 20)
        await reader.close()
        await #expect(throws: CancellationError.self) { try await reader.read(from: 0, to: 1) }
    }

    @Test func rejectsVersionChangesInvalidTypesAndTruncatedOriginals() async throws {
        let short = ClipHost(540)
        let reader = try await ClipStream.open(media(), file: file, transport: short)
        #expect(try await reader.read(from: 515, to: 540).data.count == 25)
        await #expect(throws: PikError.invalidInput) { try await reader.read(from: 0, to: 541) }
        await #expect(throws: PikError.stale) { try await ClipStream.open(media(original: true), file: file, transport: short) }
        await #expect(throws: PikError.unavailable) {
            try await ClipStream.open(media(), file: file, transport: ClipHost(100, type: "text/html"))
        }
        let changed = try await ClipStream.open(media(), file: file, transport: ClipHost(4 << 20, corrupt: true))
        await #expect(throws: PikError.stale) { try await changed.read(from: 2 << 20, to: 3 << 20) }
    }
}
