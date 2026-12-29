import Foundation
import Testing
@testable import PikPakKit

struct StreamCacheTests {
    private let length = Int(ProgressiveStream.blockSize) + 47
    private var file: CloudItem {
        CloudItem(id: "privateMovie", name: "Feature.mp4", bytes: Int64(length), hash: String(repeating: "A", count: 40))
    }

    private func source(_ id: String = "original", query: String = "signed") -> MediaSource {
        MediaSource(id: id, label: "1080p", url: URL(string: "https://cdn.example.org/video.mp4?token=" + query),
                    original: id == "original", height: 1080)
    }

    private func response(_ range: Range<Int>, tag: String? = "\"current\"",
                          type: String = "video/mp4") -> HTTPReply {
        var headers = ["Content-Type": type, "Content-Range": "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(length)"]
        headers["ETag"] = tag
        return HTTPReply(data: Data(repeating: range.lowerBound == 0 ? 7 : 8, count: range.count),
                         status: 206, headers: headers)
    }

    @Test func seekAcrossBoundaryAndSkipSecondDownload() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = StreamCache(directory: root)
        await cache.configure(megabytes: 4)
        let split = ProgressiveStream.blockSize
        let server = Fixture(replies: [response(0..<2), response(0..<Int(split)), response(Int(split)..<length)])
        let stream = try await ProgressiveStream.open(source(), file: file, cache: cache, transport: server)
        #expect(try stream.requestWindow(start: 30, current: 32, count: 12, throughEnd: false) == 32..<42)
        #expect(try stream.requestWindow(start: 30, current: 0, count: Int.max, throughEnd: false) == 30..<stream.length)
        #expect(try stream.requestWindow(start: 0, current: 2, count: 0, throughEnd: true) == 2..<stream.length)
        #expect(throws: PikError.invalidInput) { try stream.requestWindow(start: 0, current: 20, count: 1, throughEnd: false) }
        let left = try await stream.read(from: split - 6, to: split + 7)
        let right = try await stream.read(from: split, to: split + 7)
        #expect(left.data == Data(repeating: 7, count: 6) && left.transferred == Int(split))
        #expect(right.data == Data(repeating: 8, count: 7) && right.transferred == 47)
        let hit = try await stream.read(from: 10, to: 32)
        #expect(hit.transferred == 0 && hit.data.count == 22)
        let requests = await server.requests
        #expect(requests.count == 3)
        #expect(requests[0].value(forHTTPHeaderField: "Range") == "bytes=0-1")
        #expect(requests[1].value(forHTTPHeaderField: "If-Range") == "\"current\"")
        #expect(requests[2].value(forHTTPHeaderField: "Range") == "bytes=\(split)-\(length - 1)")
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.count == 2)
        #expect(names.allSatisfy { $0.count == 64 && $0.allSatisfy(\.isHexDigit) })
        await #expect(throws: PikError.invalidInput) { try await stream.read(from: -1, to: 4) }
        await #expect(throws: PikError.invalidInput) { try await stream.read(from: 5, to: .max) }
    }

    @Test func signaturesMayRotateButVersionsAndRenditionsDoNotMix() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = StreamCache(directory: root)
        await cache.configure(megabytes: 4)
        let block = Int(ProgressiveStream.blockSize)..<length
        let reply = response(0..<2)
        let server = Fixture(replies: [reply, response(block), reply, reply, response(block),
                                       response(0..<2, tag: "\"new\""), response(block, tag: "\"new\"")])
        let start = Int64(block.lowerBound)
        let first = try await ProgressiveStream.open(source(), file: file, cache: cache, transport: server)
        _ = try await first.read(from: start, to: start + 1)
        let restored = StreamCache(directory: root)
        await restored.configure(megabytes: 4)
        let next = try await ProgressiveStream.open(source(query: "renewed"), file: file, cache: restored, transport: server)
        #expect(try await next.read(from: start, to: start + 1).transferred == 0)
        let variant = try await ProgressiveStream.open(source("newVariant"), file: file, cache: restored, transport: server)
        #expect(try await variant.read(from: start, to: start + 1).transferred == 47)
        let changed = try await ProgressiveStream.open(source(), file: file, cache: restored, transport: server)
        #expect(try await changed.read(from: start, to: start + 1).transferred == 47)
        let count = try FileManager.default.contentsOfDirectory(atPath: root.path).count
        #expect(count == 3)
    }

    @Test func checksumsAndRevocationSurviveClearsDuringStreaming() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = StreamCache(directory: root)
        await cache.configure(megabytes: 4)
        let start = ProgressiveStream.blockSize
        let tail = response(Int(start)..<length)
        let server = Fixture(replies: [response(0..<2), tail, tail, response(0..<2), tail, tail])
        let reader = try await ProgressiveStream.open(source(), file: file, cache: cache, transport: server)
        _ = try await reader.read(from: start, to: start + 3)
        let paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let path = try #require(paths.first)
        try Data(repeating: 42, count: 47 + 32).write(to: path)
        let fresh = try await reader.read(from: start, to: start + 3)
        #expect(fresh.transferred == 47 && fresh.data == Data(repeating: 8, count: 3))
        let another = CloudItem(id: "different", name: file.name, bytes: file.bytes)
        let other = try await ProgressiveStream.open(source(), file: another, cache: cache, transport: server)
        _ = try await other.read(from: start, to: start + 1)
        try await cache.clear(fileID: file.id)
        #expect(await cache.bytes == 47 + 32)
        _ = try await reader.read(from: start, to: start + 1)
        #expect(await cache.bytes == 47 + 32)
        #expect(try await other.read(from: start, to: start + 1).transferred == 0)
        try await cache.clear()
        #expect(await cache.bytes == 0)
        await cache.close()
        await #expect(throws: PikError.unavailable) { try await cache.lease(for: file.id) }
    }

    @Test func onlySeekableKnownRepresentationsAreCached() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = StreamCache(directory: root)
        let valid = response(0..<2)
        let server = Fixture(replies: [valid])
        await #expect(throws: PikError.unavailable) {
            try await ProgressiveStream.open(source(), file: file, cache: cache, transport: server)
        }
        await cache.configure(megabytes: 4)
        let hls = MediaSource(id: "hls", label: "1080p", url: URL(string: "https://cdn.example.org/index.m3u8"),
                              original: false, height: 1080)
        #expect(!ProgressiveStream.supports(hls, file: file))
        #expect(await server.requests.isEmpty)
        var wrongRange = valid
        wrongRange.headers["Content-Range"] = "bytes 2-3/1000"
        var encoded = valid
        encoded.headers["Content-Encoding"] = "gzip"
        for bad in [wrongRange, encoded, HTTPReply(data: Data([0, 1]), status: 200),
                    response(0..<2, tag: "W/\"weak\""), response(0..<2, tag: nil),
                    response(0..<2, type: "application/vnd.apple.mpegurl")] {
            await #expect(throws: PikError.self) {
                try await ProgressiveStream.open(source("transcode"), file: file, cache: cache, transport: Fixture(replies: [bad]))
            }
        }
        let changed = Fixture(replies: [valid, response(Int(ProgressiveStream.blockSize)..<length, tag: "\"other\"")])
        let stream = try await ProgressiveStream.open(source(), file: file, cache: cache, transport: changed)
        await #expect(throws: PikError.stale) {
            try await stream.read(from: ProgressiveStream.blockSize, to: Int64(length))
        }
        #expect(await cache.bytes == 0)
    }
}
