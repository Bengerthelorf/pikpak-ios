import Foundation
import Testing
@testable import PikPakKit

struct FolderBackupTests {
    private final class Fixture {
        let base: URL
        let root: URL
        let task: FolderBackup

        init() throws {
            base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            root = base.appendingPathComponent("Local", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            task = FolderBackup(source: UUID(), target: "target", disk: try LocalFiles(owner: "user", container: base))
        }
        func add(_ file: String, _ bytes: String = "hello") throws {
            try Data(bytes.utf8).write(to: root.appendingPathComponent(file))
        }
        deinit { try? FileManager.default.removeItem(at: base) }
    }

    @Test func checksAccountAndPowerEvenForManualRuns() throws {
        var schedule = BackupSchedule(enabled: true, start: 22 * 60, end: 120, target: "")
        #expect(!schedule.includes(1319) && schedule.includes(1320))
        #expect(schedule.includes(0) && schedule.includes(119) && !schedule.includes(120))
        var conditions = BackupConditions(active: false, minute: 200, powered: false, wifi: false, connected: false)
        #expect(throws: BackupReason.locked) { try schedule.check(conditions, manual: true) }
        conditions.active = true
        #expect(throws: BackupReason.outsideWindow) { try schedule.check(conditions) }
        #expect(throws: BackupReason.needsPower) { try schedule.check(conditions, manual: true) }
        conditions.powered = true
        #expect(throws: BackupReason.needsWiFi) { try schedule.check(conditions, manual: true) }
        schedule.wifi = false
        #expect(throws: BackupReason.offline) { try schedule.check(conditions, manual: true) }
        conditions.connected = true
        try schedule.check(conditions, manual: true)
        schedule.start = 120
        #expect(schedule.includes(120) && schedule.includes(1439))
        schedule.start = 1440
        #expect(schedule.next(after: .now) == nil)
    }

    @Test func nextWindowSurvivesLocalCalendarTransitions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let start = try #require(Date.cloud("2026-03-08T06:45:00Z"))
        let policy = BackupSchedule(enabled: true, start: 150, end: 240, target: "folder")
        let scheduled = try #require(policy.next(after: start, calendar: calendar))
        #expect(BackupSchedule.minute(scheduled, calendar: calendar) == 180)
        #expect(policy.next(after: scheduled, calendar: calendar) == scheduled)
    }

    @Test func noFollowHiddenOrNestedFiles() async throws {
        let f = try Fixture()
        try f.add("Movie.MP4")
        try f.add(".secret")
        let directory = f.root.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try f.add("Sub/child")
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("link"),
                                                   withDestinationURL: directory.appendingPathComponent("child"))
        let folder = f.root
        let report = await f.task.run(in: folder, check: {}, conflict: { _, _ in false }) { path, name, parent in
            #expect(path.deletingLastPathComponent() != folder)
            #expect(name == "Movie.MP4" && parent == "target")
            try Data("updated after staging".utf8).write(to: folder.appendingPathComponent(name))
            #expect(try Data(contentsOf: path) == Data("hello".utf8))
            return "remote"
        }
        #expect(report.sent == 1 && report.skipped == 3 && report.reason == .scanned)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.task.staging.path).isEmpty)
        let next = await f.task.run(in: folder, check: {}, conflict: { _, _ in true }) { _, _, _ in
            Issue.record("The changed local file must not replace its remote name")
            return "unused"
        }
        #expect(next.conflicts == 1 && next.sent == 0)
    }

    @Test func ambiguousWritesNeedExplicitReviewAcrossRestarts() async throws {
        let f = try Fixture()
        try f.add("cover.heic")
        let result = await f.task.run(in: f.root, check: {}, conflict: { _, _ in false }) { _, _, _ in throw PikError.pending }
        #expect(result.reason == .failed && result.review == 1)
        let stopped = await f.task.run(in: f.root, check: {}, conflict: { _, _ in false }) { _, _, _ in
            Issue.record("An uncertain previous upload must not be replayed")
            return "unused"
        }
        #expect(stopped.reason == .scanned && stopped.review == 1)
        var receipts = try #require(try f.task.disk.read(FolderReceipts.self, name: f.task.name))
        #expect(receipts.pending == 1)
        receipts.allowReview()
        try f.task.disk.save(receipts, name: f.task.name)
        let reviewed = await f.task.run(in: f.root, check: {}, conflict: { _, _ in true }) { _, _, _ in "unused" }
        #expect(reviewed.conflicts == 1 && reviewed.sent == 0)
    }

    @Test func quotasReceiptsAndSingleSourceIdentity() async throws {
        let f = try Fixture()
        for i in 0..<12 { try f.add("photo-\(i).jpg") }
        let first = await f.task.run(in: f.root, check: {}, conflict: { _, _ in false }) { _, _, _ in UUID().uuidString }
        #expect(first.sent == 10 && first.deferred == 2)
        let second = await f.task.run(in: f.root, check: {}, conflict: { _, _ in false }) { _, _, _ in UUID().uuidString }
        #expect(second.sent == 2 && second.unchanged == 10)
        let same = await f.task.run(in: f.root, check: {}, conflict: { _, _ in true }) { _, _, _ in "unused" }
        #expect(same.unchanged == 12 && same.conflicts == 0)
        let different = FolderBackup(source: UUID(), target: f.task.target, disk: f.task.disk)
        let other = await different.run(in: f.root, check: {}, conflict: { _, _ in true }) { _, _, _ in "unused" }
        #expect(other.conflicts == 12 && other.unchanged == 0)
        let blocked = await different.run(in: f.root, check: { throw BackupReason.locked },
                                          conflict: { _, _ in false }) { _, _, _ in "unused" }
        #expect(blocked.reason == .locked && blocked.sent == 0)
    }

    @Test func rejectsCaseAliasesAndOversizedFiles() throws {
        let f = try Fixture()
        try f.add("Mix.m4a")
        try f.add("mix.M4A")
        try f.add("big")
        let handle = try FileHandle(forWritingTo: f.root.appendingPathComponent("big"))
        try handle.truncate(atOffset: UInt64(FolderBackup.maximumFile + 1))
        try handle.close()
        let batch = try f.task.candidates(in: f.root, ledger: FolderReceipts())
        #expect(batch.report.skipped == 1)
        // Default macOS volumes can collapse these names at creation time.
        if try FileManager.default.contentsOfDirectory(atPath: f.root.path).count == 3 {
            #expect(batch.report.conflicts == 2 && batch.items.isEmpty)
        } else { #expect(batch.items.count == 1) }
    }

    @Test func conflictCheckIncludesAllPagesAndIncompleteWrites() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["files": [], "next_page_token": "2"]),
            HTTPReply(["files": [["name": "CLIP.mov", "phase": "PHASE_TYPE_RUNNING"]]]),
            HTTPReply(["files": [], "partial": true]),
            HTTPReply(["unrelated": []])
        ])
        #expect(try await client.backupConflict(parent: "", name: "clip.MOV"))
        #expect(await server.requests[0].param("filters")?.contains("phase") == false)
        for _ in 0..<2 {
            await #expect(throws: PikError.malformed) { try await client.backupConflict(parent: "", name: "clip.MOV") }
        }
    }
}
