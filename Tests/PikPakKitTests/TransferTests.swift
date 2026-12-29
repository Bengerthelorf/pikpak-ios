import Foundation
import Testing
@testable import PikPakKit

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct TransferTests {
    @Test func blockHashAndInstantUpload() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sample.txt")
        try Data(repeating: 97, count: 262145).write(to: url)
        #expect(try ContentID.hash(url) == "72900AD936E2EEAFB58050926858627ACB744D4B")
        #expect(ContentID.blockSize(128 << 20) == 262144)
        #expect(ContentID.blockSize((128 << 20) + 1) == 524288)
        let (client, server) = fixtureClient([HTTPReply(["file": ["id": "instant", "phase": "PHASE_TYPE_COMPLETE"]])])
        let id = try await client.upload(url, name: "upload.txt", parent: "")
        #expect(id == "instant")
        let request = try #require(await server.requests.first)
        #expect(request.body["size"].text == "262145")
        #expect(request.body["name"].text == "upload.txt")
        #expect(request.body["hash"].text == "72900AD936E2EEAFB58050926858627ACB744D4B")
    }

    @Test func multipartUpload() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sample.txt")
        try Data("abc".utf8).write(to: url)
        let (client, server) = fixtureClient([
            HTTPReply(["file": ["id": "out"], "resumable": ["params": [
                "endpoint": "oss.example.org", "bucket": "test", "key": "prefix/test",
                "access_key_id": "identifier", "access_key_secret": "test-only", "security_token": "test-only",
            ]]]),
            HTTPReply(data: Data("<UploadId>job</UploadId>".utf8), status: 200),
            HTTPReply(data: Data(), status: 200, headers: ["ETag": "one"]),
            HTTPReply(data: Data(), status: 200),
            HTTPReply(["id": "out", "phase": "PHASE_TYPE_COMPLETE"]),
        ])
        _ = try await client.upload(url, name: "hello.txt", parent: "here")
        let requests = await server.requests
        #expect(requests.count == 5)
        #expect(requests[2].httpBody == Data("abc".utf8))
        #expect(requests[2].value(forHTTPHeaderField: "Authorization")?.hasPrefix("OSS identifier:") == true)
        #expect(requests[2].value(forHTTPHeaderField: "X-Captcha-Token") == nil)
        #expect(String(decoding: requests[3].httpBody ?? Data(), as: UTF8.self).contains("<ETag>one</ETag>"))
        #expect(requests[4].url?.path == "/drive/v1/files/out")
    }

    @Test func rangeRejectsWrongOffsetAndResumes() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let staged = dir.appendingPathComponent("in.part")
        let request = try DownloadRequest(id: UUID(), url: #require(URL(string: "https://example.org/x")),
                                          staging: staged, length: 6, hash: "abc", fileID: "x")
        let first = HTTPReply(data: Data("abc".utf8), status: 206, headers: ["Content-Range": "bytes 0-2/6"])
        let last = HTTPReply(data: Data("def".utf8), status: 206, headers: ["Content-Range": "bytes 3-5/6"])
        let server = Fixture(replies: [first, first, last])
        let downloader = RangeDownloader(http: server, chunkBytes: 3)
        await #expect(throws: PikError.damaged) { try await downloader.retrieve(request) { _,_,_ in } }
        #expect(try Data(contentsOf: staged) == Data("abc".utf8))
        try await downloader.retrieve(request) { _,_,_ in }
        #expect(try Data(contentsOf: staged) == Data("abcdef".utf8))
        #expect(await server.requests.last?.value(forHTTPHeaderField: "Range") == "bytes=3-5")
    }

    @Test func damagedDownloadNeverBecomesOfflineFile() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let final = dir.appendingPathComponent("final")
        let (client, server) = fixtureClient([
            HTTPReply(["id": "x", "name": "test", "web_content_link": "https://example.org/x",
                       "size": "3", "hash": "0D3CED9BEC10A777AEC23CCC353A8C08A633045E"]),
            HTTPReply(data: Data("bad".utf8), status: 200),
        ])
        await #expect(throws: PikError.damaged) {
            try await client.download(CloudItem(id: "x", name: "test"), id: UUID(), to: final,
                                      staging: dir.appendingPathComponent("partial"), provider: RangeDownloader(http: server)) { _,_,_ in }
        }
        #expect(!FileManager.default.fileExists(atPath: final.path))
        #expect(await server.requests.last?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test @MainActor func durableOfflineFilesAndRemoval() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try LocalFiles(owner: "local", container: dir)
        let (client, _) = fixtureClient([
            HTTPReply(["id": "x", "name": "test", "web_content_link": "https://example.org/x",
                       "size": "3", "hash": "0D3CED9BEC10A777AEC23CCC353A8C08A633045E"]),
            HTTPReply(data: Data("abc".utf8), status: 200),
        ])
        let queue = try TransferQueue(client: client, files: files)
        let file = CloudItem(id: "x", name: "hello.mp4")
        try queue.enqueueDownload(file)
        for _ in 0..<100 where queue.activeCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        let url = try #require(queue.downloaded("x"))
        #expect(try Data(contentsOf: url) == Data("abc".utf8))
        let restored = try TransferQueue(client: client, files: files)
        #expect(restored.downloaded("x") == url)
        restored.remove(try #require(restored.jobs.first?.id))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func safeInputTree() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sample.txt")
        try Data().write(to: url)
        #expect(try InputTree.read(dir).first?.directories == [dir.lastPathComponent])
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: url)
        #expect(throws: PikError.unsafeFile) { try InputTree.read(dir) }
    }
}
extension TransferTests {
    @Test @MainActor func folderWalkResumesAtLastUnvisitedDirectory() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try LocalFiles(owner: "local", container: dir)
        let (client, first) = fixtureClient([
            HTTPReply(["files": [["kind": "drive#folder", "id": "sub", "name": "Season"]]]),
            HTTPReply(["files": [["name": "broken"]]]),
        ])
        let folder = CloudItem(id: "root", name: "Music", folder: true)
        let queue = try TransferQueue(client: client, files: disk)
        try await queue.downloadTree([folder])
        for _ in 0..<150 where queue.activeCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        let saved = try #require(queue.scans.first)
        #expect(saved.paused && saved.failure != nil)
        #expect(saved.visited == ["root"] && saved.remaining.first?.path == ["Music","Season"])
        #expect(await first.requests.count == 2)
        queue.stop()
        let (other, server) = fixtureClient([
            HTTPReply(["files": [["id": "x", "name": "test.aac", "size": "3"]]]),
            HTTPReply(["id": "x", "name": "test.aac", "web_content_link": "https://example.org/x", "size": "3"]),
            HTTPReply(data: Data("abc".utf8), status: 200)
        ])
        let restarted = try TransferQueue(client: other, files: disk)
        restarted.start()
        #expect(await server.requests.isEmpty)
        restarted.setScan(saved.id, paused: false)
        for _ in 0..<150 where restarted.activeCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await server.requests.first?.param("parent_id") == "sub")
        #expect(restarted.scans.isEmpty)
        #expect(restarted.jobs.first?.folderPath == ["Music", "Season"])
        let url = try #require(restarted.downloaded("x"))
        #expect(try Data(contentsOf: url) == Data("abc".utf8))
        #expect(OfflineLibrary(jobs: restarted.jobs).folders.first?.name == "Music")
        #expect(OfflineLibrary(jobs: restarted.jobs, path: ["Music"]).folders.first?.name == "Season")
        #expect(OfflineLibrary(jobs: restarted.jobs, search: "Season").files.first?.item.id == "x")
    }

    @Test func folderExportPreservesRelativesAndAvoidsOverwrites() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try LocalFiles(owner: "local", container: dir)
        let paths = [["Photos", "Road"], ["Photos", "Road"], ["Photos"]]
        var jobs = [TransferJob]()
        for (i, path) in paths.enumerated() {
            let item = CloudItem(id: String(i), name: i == 2 ? "Road" : "Sunrise.jpg", bytes: 1)
            let job = TransferJob(direction: .download, item: item, folderPath: path, stage: .complete, bytes: 1, total: 1)
            jobs.append(job)
            let file = try job.offlineURL(disk)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([UInt8(i)]).write(to: file)
        }
        let exported = try OfflineExport.prepare(jobs, files: disk, prefix: ["Photos"])
        defer { exported.clean() }
        let photos = exported.directory
        #expect(photos.lastPathComponent == "Photos")
        #expect(try Data(contentsOf: photos.appendingPathComponent("Road/Sunrise.jpg")) == Data([0]))
        #expect(try Data(contentsOf: photos.appendingPathComponent("Road/Sunrise (2).jpg")) == Data([1]))
        #expect(try Data(contentsOf: photos.appendingPathComponent("Road (2)")) == Data([2]))
        jobs[0].folderPath = [".."]
        #expect(throws: PikError.unsafeFile) { try OfflineExport.prepare(jobs, files: disk, prefix: []) }
        jobs[0].folderPath = paths[0]
        jobs[0].total = 2
        #expect(throws: PikError.damaged) { try OfflineExport.prepare(jobs, files: disk, prefix: []) }
    }

    @Test @MainActor func completedUploadLinksToServerIdentifier() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try LocalFiles(owner: "local", container: dir)
        let file = dir.appendingPathComponent("upload.txt")
        try Data([1]).write(to: file)
        let (client, _) = fixtureClient([HTTPReply(["file": ["id": "remote", "phase": "PHASE_TYPE_COMPLETE"]])])
        let queue = try TransferQueue(client: client, files: disk)
        try await queue.enqueueUpload(file, name: file.lastPathComponent, parent: "parent")
        for _ in 0..<150 where queue.activeCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(queue.jobs.first?.item.id == "remote")
        #expect(queue.jobs.first?.stage == .complete)
        #expect(OfflineLibrary(jobs: queue.jobs).all.isEmpty)
    }
}
extension TransferTests {
    @Test func activityAggregatesOnlyCurrentTransfers() throws {
        let item = CloudItem(id: "video", name: "private.mp4")
        let old = TransferJob(direction: .download, item: item, stage: .complete, bytes: 1000, total: 1000)
        var job = TransferJob(direction: .download, item: item, stage: .downloading, bytes: 10, total: 40, speed: 22)
        var other = TransferJob(direction: .upload, item: item, stage: .queued, total: 60)
        var run = TransferRun()
        #expect(run.update([old], scans: []) == TransferRun.Update(pulse: nil))
        let status = try #require(run.update([old, job, other], scans: []).pulse)
        #expect(status.pending == 2 && status.progress == 0.1 && status.bytesPerSecond == 22)
        let data = try JSONEncoder().encode(status)
        let keys = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(Set(keys) == ["pending", "progress", "bytesPerSecond"])
        job.stage = .complete
        other.stage = .uploading
        other.bytes = 10
        #expect(run.update([job, other], scans: []).pulse?.progress == 0.5)
        other.stage = .failed
        #expect(run.update([job, other], scans: []) == TransferRun.Update(pulse: nil, completed: 1, failed: 1))
        #expect(run.update([job, other], scans: []) == TransferRun.Update(pulse: nil))
        other.stage = .queued
        _ = run.update([other], scans: [])
        other.stage = .paused
        #expect(run.update([other], scans: []) == TransferRun.Update(pulse: nil))
    }

    @Test func editedFileNotSilentlyReplacedOnDownload() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["id": "x", "name": "test", "web_content_link": "https://example.org/x", "size": "4"])
        ])
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        await #expect(throws: PikError.stale) {
            try await client.download(CloudItem(id: "x", name: "test", bytes: 5), id: UUID(), to: dir.appendingPathComponent("file"),
                                      staging: dir.appendingPathComponent("work"), provider: RangeDownloader(http: server)) { _,_,_ in }
        }
        #expect(await server.requests.count == 1)
    }
}
