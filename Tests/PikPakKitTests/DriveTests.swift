import Foundation
import Testing
@testable import PikPakKit

struct DriveTests {
    @Test func mixedPageAndScopedQuery() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["files": [["id": "file1", "name": "a.mp4", "size": "123", "tags": [["name": "STAR"]]]],
                       "next_page_token": "next"]),
            HTTPReply(["files": [["id": "folder2", "kind": "drive#folder", "name": "b", "size": 0],
                                ["id": "file1", "name": "duplicate"]]]),
        ])
        let result = try await client.files(.folder("folder"))
        #expect(result.count == 2)
        #expect(result[0].kind == .video && result[0].starred && result[0].bytes == 123)
        #expect(result[1].folder && result[1].parent == "folder")
        let requests = await server.requests
        #expect(requests[0].param("parent_id") == "folder")
        #expect(requests[1].param("page_token") == "next")
    }

    @Test func mutationBatchWaitsForCompletion() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["task": ["id": "job", "phase": "PHASE_TYPE_PENDING"]]),
            HTTPReply(["tasks": [["id": "job", "phase": "PHASE_TYPE_COMPLETE"]]]),
            HTTPReply(data: Data(), status: 204),
        ])
        try await client.mutate(.move("dest"), ids: (0...500).map(String.init))
        let requests = await server.requests
        #expect(requests.map { $0.httpMethod } == ["POST", "GET", "POST"])
        #expect(requests[0].body["ids"].list.count == 500)
        #expect(requests[0].body["to"]["parent_id"].text == "dest")
        #expect(requests[2].body["ids"].list.count == 1)
    }

    @Test func rejectInvalidDestination() async throws {
        let (client, server) = fixtureClient([])
        await #expect(throws: PikError.invalidInput) { try await client.mutate(.move("here"), ids: ["here"]) }
        await #expect(throws: PikError.invalidInput) { try await client.mutate(.trash, ids: []) }
        await #expect(throws: PikError.invalidInput) { try await client.details("../other") }
        #expect(await server.requests.isEmpty)
    }

    @Test func renameCycleAndConflicts() throws {
        let files = [CloudItem(id: "a", name: "2.MOV"), CloudItem(id: "b", name: "1.MOV")]
        let plan = try RenamePlan(files: files, listing: files, rule: .sequence, first: "", second: "1")
        #expect(plan.steps.count == 4)
        #expect(plan.changes.map(\.after) == ["1.MOV", "2.MOV"])
        #expect(throws: PikError.duplicate) {
            try RenamePlan(files: files, listing: files, rule: .replace, first: "2", second: "1")
        }
        #expect(throws: PikError.unsafeFile) {
            try RenamePlan(files: files, listing: files, rule: .affix, first: "../", second: "")
        }
    }

    @Test func indexDeltaAndOrphans() async throws {
        let cursor = "2026-06-10T00:00:00.002100+08:00"
        #expect(PikPakClient.lowerBound(cursor) == "2026-06-09T23:59:59.002100+08:00")
        let (client, server) = fixtureClient([
            HTTPReply(["files": [
                ["id": "f", "kind": "drive#folder", "parent_id": "", "name": "folder"],
                ["id": "a", "parent_id": "f", "name": "video.mp4", "size": "123", "hash": "123"],
                ["id": "b", "parent_id": "", "name": "other.mp4", "size": 123, "hash": "123"],
                ["id": "c", "parent_id": "", "name": "other2.mp4", "size": 123, "hash": "456"],
            ], "sync_time": JSON(cursor)]),
            HTTPReply(["files": [["id": "f", "trashed": true]], "sync_time": "2026-06-10T03:00:00+08:00"]),
        ])
        let index = try await client.synchronize(previous: nil)
        #expect(index.totals[""]?.bytes == 369)
        #expect(index.duplicates(in: "").first?.count == 2)
        #expect(index.search(FileQuery(term: "video", folder: "f")).count == 1)
        let updated = try await client.synchronize(previous: index.snapshot)
        #expect(updated.snapshot.rows["a"] == nil)
        #expect(updated.totals[""]?.bytes == 246)
        let filter = await server.requests[1].param("filters")
        #expect(filter?.contains("modified_time") == true && filter?.contains("trashed") == false)
    }

    @Test func failedScanPreservesCommittedFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try LocalFiles(owner: "a", container: dir)
        let (client, _) = fixtureClient([
            HTTPReply(["files": [["id": "a", "name": "Movie.mp4", "parent_id": ""]], "sync_time": "2026-06-10T00:00:00Z"]),
            HTTPReply(["files": [], "sync_time": "2026-06-11T00:00:00Z", "next_page_token": "next"]),
            HTTPReply([:], status: 500),
        ])
        let repo = DriveRepository(client: client, files: files)
        _ = try await repo.synchronize()
        await #expect(throws: PikError.service(500, "")) { try await repo.synchronize() }
        let stored = try files.read(IndexSnapshot.self, name: "index.json", cached: true)
        #expect(stored?.rows["a"]?.name == "Movie.mp4")
        let other = try LocalFiles(owner: "b", container: dir)
        #expect(try other.read(IndexSnapshot.self, name: "index.json", cached: true) == nil)
    }

    @Test func clearingCacheLeavesTransfersAndOtherAccounts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try LocalFiles(owner: "owner", container: dir)
        let other = try LocalFiles(owner: "other", container: dir)
        let media = Data(repeating: 5, count: 55)
        for folder in [files.offline, files.staging, files.cache, other.cache] {
            try media.write(to: folder.appendingPathComponent("material"))
        }
        try files.save("settings", name: "workspace.json")
        #expect(files.cacheUsage() == 55)
        try files.clearCache()
        #expect(files.cacheUsage() == 0)
        #expect(other.cacheUsage() == 55)
        for folder in [files.offline, files.staging] {
            #expect(try Data(contentsOf: folder.appendingPathComponent("material")) == media)
        }
        #expect(try files.read(String.self, name: "workspace.json") == "settings")
    }

    @Test func sourcePreferencesAndVisibility() throws {
        let details = try FileDetails(["id": "a", "name": "Film.mkv", "web_content_link": "https://example.org/raw",
            "medias": [
                ["is_origin": true, "link": ["url": "https://example.org/original"]],
                ["media_name": "1080p", "is_visible": false, "link": ["url": "https://example.org/1080"]],
                ["media_name": "4K", "link": ["url": "https://example.org/4k"]],
                ["media_name": "1080p", "need_more_quota": true, "link": ["url": "https://example.org/1080"]],
                ["media_name": "720p", "link": ["url": "https://example.org/720"]],
            ]])
        #expect(details.sources.count == 4)
        #expect(MediaSource.preferred(details.sources, height: 1080)?.height == 720)
        #expect(MediaSource.preferred(details.sources, height: 360)?.height == 720)
        #expect(MediaSource.preferred(details.sources, height: 0)?.original == true)
        let restricted = try FileDetails(["id": "a", "name": "Film", "web_content_link": "https://example.org/raw",
                                          "medias": [["is_visible": false]]])
        #expect(restricted.sources.isEmpty)
    }

    @Test func coalescesSeeksAndSendsFinalPosition() async throws {
        let (client, server) = fixtureClient([HTTPReply([:]), HTTPReply([:])])
        let reporter = ProgressReporter(client: client, interval: .milliseconds(50))
        await reporter.enqueue(HistoryEntry(id: "a", name: "Film", seconds: 23, duration: 100))
        while await server.requests.isEmpty { await Task.yield() }
        await reporter.enqueue(HistoryEntry(id: "a", name: "Film", seconds: 77, duration: 100))
        await reporter.enqueue(HistoryEntry(id: "a", name: "Film", seconds: 5.9, duration: 100))
        try await Task.sleep(for: .milliseconds(130))
        let values = await server.requests.map { $0.body["event"]["params"]["play_seconds"].text }
        #expect(values == ["23", "5"])
        await reporter.stop()
    }
}
extension DriveTests {
    @Test func resumeSearchHonorsPageLimitAndCancellation() async throws {
        let start = HTTPReply(["events": [], "next_page_token": "second"])
        let found = HTTPReply(["events": [["type": "TYPE_PLAY", "file_id": "A", "params":
            ["play_seconds": "18", "play_duration": "60"], "updated_time": "2025-12-12T00:00:00Z"]]])
        let (client, server) = fixtureClient([start, found])
        #expect(await client.resumeEntry(for: "A", pages: 0) == nil)
        #expect(await server.requests.isEmpty)
        let remote = try #require(await client.resumeEntry(for: "A", pages: 2))
        #expect(remote.resume == 18)
        #expect(await server.requests.last?.param("page_token") == "second")
        let (loop, calls) = fixtureClient([start, start, start])
        #expect(try await loop.progress(for: "A", pages: 1) == nil)
        await #expect(throws: PikError.repeatedPage) { try await loop.progress(for: "A", pages: 4) }
        #expect(await calls.requests.count == 3)

        var newer = remote
        newer.updated = remote.updated.addingTimeInterval(60)
        newer.seconds = 42
        var journal = WatchJournal(entries: [newer])
        journal.merge([remote])
        #expect(journal.entries.first?.seconds == 42)
        journal.remove(["A"], now: newer.updated)
        journal.merge([remote, newer])
        #expect(journal.entries.isEmpty)
        let slow = Fixture { _, _ in try await Task.sleep(for: .seconds(5)); return found }
        let stalled = PikPakClient(session: sampleSession(), http: slow)
        let clock = ContinuousClock()
        let time = clock.now
        #expect(await stalled.resumeEntry(for: "A", pages: 2, timeout: .milliseconds(100)) == nil)
        #expect(time.duration(to: clock.now) < .seconds(3))
    }
}

extension DriveTests {
    @Test(.timeLimit(.minutes(1)))
    func indexActivityOnlyReportsCountsAndAlwaysCloses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LocalFiles(owner: "local", container: root)
        let (client, _) = fixtureClient([
            HTTPReply(["files":[["id":"a","name":"private","parent_id":""]],"sync_time":"2026-06-10T00:00:00Z","next_page_token":"page"]),
            HTTPReply(["files":[["id":"b","name":"second","parent_id":""]],"sync_time":"2026-06-10T00:01:00Z"]),
            HTTPReply([:], status: 500)
        ])
        let repo = DriveRepository(client: client, files: storage)
        var updates = repo.indexUpdates.makeAsyncIterator()
        _ = try await repo.synchronize()
        for wanted in [0, 1, 2, nil] as [Int?] {
            let count = await updates.next()
            #expect(count == .some(wanted))
        }
        await #expect(throws: PikError.service(500, "")) { try await repo.synchronize() }
        #expect(await updates.next() == .some(0))
        #expect(await updates.next() == .some(nil))
        #expect(try JSON.wrap(IndexPulse(processed: 2)) == ["processed": 2])
    }
}

extension DriveTests {
    @Test(.timeLimit(.minutes(1)))
    func indexActivityStopsWhenAccountCloses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LocalFiles(owner: "local", container: root)
        let http = Fixture { _, _ in
            try await Task.sleep(for: .seconds(5))
            return HTTPReply(["files": [], "sync_time":"2026-06-10T00:00:00Z"])
        }
        let client = PikPakClient(session: sampleSession(), http: http)
        let repo = DriveRepository(client: client, files: storage)
        var updates = repo.indexUpdates.makeAsyncIterator()
        let scan = Task { try await repo.synchronize() }
        #expect(await updates.next() == .some(0))
        await repo.invalidate()
        #expect(await updates.next() == .some(nil))
        await #expect(throws: CancellationError.self) { try await scan.value }
    }
}
