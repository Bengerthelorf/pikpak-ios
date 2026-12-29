import Foundation
import Testing
@testable import PikPakKit

struct QueuePolicyTests {
    static func file(_ name: String, _ size: Int64? = 100) -> CloudItem {
        CloudItem(id: name, name: name + ".mp4", bytes: size)
    }

    @Test func downloadEstimateAvoidsDuplicatesAndBudgetsOtherWork() {
        let music = Self.file("music"), a = Self.file("a"), b = Self.file("b")
        let jobs = [
            TransferJob(direction: .download, item: music, stage: .downloading, bytes: 80, total: 100),
            TransferJob(direction: .upload, item: a, stage: .preparing, total: 999),
            TransferJob(direction: .download, item: b, stage: .failed, total: 100)
        ]
        let plan = DownloadEstimate(items: [music, a, b, a], jobs: jobs, available: 219)
        #expect(plan.files == 2 && plan.bytes == 200)
        #expect(plan.pending == 20 && plan.insufficient)
        #expect(plan.needsConfirmation)
        let simple = DownloadEstimate(items: [a], jobs: jobs, available: 120)
        #expect(!simple.insufficient && !simple.needsConfirmation)
        let complete = TransferJob(direction: .download, item: a, stage: .complete, total: 100)
        let repeated = DownloadEstimate(items: [a], jobs: [complete], available: 0)
        #expect(repeated.files == 0 && !repeated.insufficient)
        var changed = a
        changed.bytes = 200
        #expect(DownloadEstimate(items: [changed], jobs: [complete], available: 1000).files == 1)
    }

    @Test func downloadEstimateKeepsUnknownSizesAndFoldersSeparate() {
        let folder = CloudItem(id: "folder", name: "Videos", folder: true, bytes: 800)
        let plan = DownloadEstimate(items: [Self.file("a", nil), folder, folder, Self.file("c")], jobs: [], available: nil)
        #expect(plan.files == 2 && plan.folders == 1 && plan.unknown == 1)
        #expect(plan.bytes == 100 && !plan.insufficient && plan.needsConfirmation)
        let many = DownloadEstimate(items: [Self.file("a", .max), Self.file("b", .max)], jobs: [], available: 123)
        #expect(many.bytes == .max && many.insufficient)
    }

    @Test func bufferingHasIndependentHysteresisAndLocalPlaybackNeverHoldsDownloads() {
        #expect(PlaybackDemand.resolve(active: false, local: false, buffering: true, playing: false) == .idle)
        #expect(PlaybackDemand.resolve(active: true, local: true, buffering: true, playing: false) == .idle)
        #expect(PlaybackDemand.resolve(active: true, local: false, buffering: true, playing: false) == .buffering)
        #expect(PlaybackDemand.resolve(active: true, local: false, buffering: false, playing: true) == .playing)
        #expect(PlaybackDemand.buffering.delay(forHeldDownloads: false) == .milliseconds(400))
        #expect(PlaybackDemand.playing.delay(forHeldDownloads: true) == .seconds(2))
        #expect(PlaybackDemand.idle.delay(forHeldDownloads: true) == .zero)
        #expect(PlaybackDemand.playing.delay(forHeldDownloads: false) == nil)
        #expect(PlaybackDemand.buffering.delay(forHeldDownloads: true) == nil)
    }

    @Test @MainActor func bufferingKeepsManualPausesAndQueuePriorityAcrossRestarts() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try LocalFiles(owner: "one", container: dir)
        let (client, server) = fixtureClient([
            HTTPReply(["id":"b", "name":"b.mp4", "size":"3", "web_content_link":"https://example.org/b"]),
            HTTPReply(data: Data("abc".utf8), status: 200)
        ])
        let queue = try TransferQueue(client: client, files: disk)
        queue.yieldDownloads(true)
        try await queue.downloadTree([Self.file("a",3), Self.file("b",3), Self.file("c",3)])
        let first = try #require(queue.jobs.first { $0.item.id == "a" })
        let second = try #require(queue.jobs.first { $0.item.id == "b" })
        let third = try #require(queue.jobs.first { $0.item.id == "c" })
        #expect(queue.jobs.allSatisfy { $0.stage == .queued })
        #expect(queue.jobs.inTransferOrder.map(\.item.id) == ["a","b","c"])
        queue.prioritize(third.id)
        #expect(queue.jobs.inTransferOrder.map(\.item.id) == ["c","a","b"])
        queue.pause(first.id)
        queue.prioritize(second.id)
        let restored = try TransferQueue(client: client, files: disk)
        #expect(!restored.playbackPriority)
        #expect(restored.jobs.inTransferOrder.map(\.item.id) == ["b","c","a"])
        #expect(await server.requests.isEmpty)
        queue.pause(third.id)
        queue.yieldDownloads(false)
        for _ in 0..<100 where queue.activeCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(queue.downloaded("b") != nil)
        #expect(queue.jobs.filter { $0.stage == .paused }.count == 2)
        #expect(await server.requests.count == 2)
    }
}
extension QueuePolicyTests {
    private actor PausableDownload: DownloadProvider {
        private(set) var attempts = 0
        func retrieve(_ request: DownloadRequest, progress: @escaping TransferProgress) async throws {
            attempts += 1
            progress(.downloading, 1, 3)
            if attempts == 1 { try await Task.sleep(for: .seconds(30)) }
            try Task.checkCancellation()
            try Data("abc".utf8).write(to: request.staging)
        }
    }

    @Test @MainActor func stalledPlaybackRequeuesAnActiveTransferAndUserPauseWinsRace() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try LocalFiles(owner: "sample", container: dir)
        let reply = HTTPReply(["id":"x", "name":"x.mp4", "size":"3", "web_content_link":"https://example.org/x"])
        let (client, _) = fixtureClient([reply, reply])
        let provider = PausableDownload()
        let queue = try TransferQueue(client: client, files: disk, downloader: provider)
        try queue.enqueueDownload(Self.file("x", 3))
        for _ in 0..<100 where queue.jobs.first?.stage != .downloading { try await Task.sleep(for: .milliseconds(10)) }
        let job = try #require(queue.jobs.first)
        #expect(job.stage == .downloading)
        queue.yieldDownloads(true)
        #expect(queue.jobs.first?.stage == .queued)
        queue.pause(job.id)
        queue.yieldDownloads(false)
        await Task.yield()
        #expect(queue.jobs.first?.stage == .paused)
        #expect(await provider.attempts == 1)
        queue.retry(job.id)
        for _ in 0..<100 where queue.activeCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(queue.downloaded("x") != nil)
        #expect(await provider.attempts == 2)
    }
}
