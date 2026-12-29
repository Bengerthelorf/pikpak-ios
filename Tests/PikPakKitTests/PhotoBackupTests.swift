import Foundation
import Testing
@testable import PikPakKit

struct PhotoBackupTests {
    private final class Fixture {
        let base: URL
        let engine: FolderBackup
        init() throws {
            base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            engine = FolderBackup(source: UUID(), target: "cloud", disk: try LocalFiles(owner: "test", container: base))
        }
        deinit { try? FileManager.default.removeItem(at: base) }
    }

    @Test func oldFolderBookmarksStayFolderOnly() throws {
        let saved = BackupSource(id: UUID(), name: "Photos", bookmark: Data([1, 2, 3]))
        let original = try JSON.wrap(saved)
        #expect(original["album"] == .null)
        #expect(try original.unpack(BackupSource.self) == saved)
        let album = BackupSource(id: UUID(), name: "Albums", bookmark: Data(), album: "opaque/L0/001")
        let decoded = try JSON.wrap(album).unpack(BackupSource.self)
        #expect(decoded == album)
        #expect(decoded.bookmark.isEmpty)
    }

    @Test func pathsAndCollisionsAreCheckedBeforeSending() throws {
        let fixture = try Fixture()
        let engine = fixture.engine
        for unsafe in ["", ".DS_Store", ".", "..", "../../x", "a/b", "foo\\bar", "name\t.jpg"] {
            #expect(engine.photoItem(filename: unsafe, modified: nil) == nil)
        }
        let names = ["IMG_0103.HEIC", "IMG_0103.MOV", "IMG_0031.JPG", "img_0031.jpg", "family.mov"]
        let items = names.compactMap { engine.photoItem(filename: $0, modified: nil) }
        let batch = engine.ordered(.init(items: items), ledger: FolderReceipts())
        #expect(batch.report.conflicts == 2)
        #expect(Set(batch.items.map(\.name)) == ["IMG_0103.HEIC", "IMG_0103.MOV", "family.mov"])
    }

    @Test func rejectOverBudgetAndLateCallbacksWithoutAppending() throws {
        let fixture = try Fixture()
        let file = fixture.base.appendingPathComponent("output")
        let writer = try BoundedMediaWriter(url: file, limit: 4)
        #expect(writer.accept(Data([1, 2, 3])))
        #expect(!writer.accept(Data([4, 5])))
        #expect(!writer.accept(Data([6])))
        #expect(throws: StagingIssue.self) { _ = try writer.finish(sourceFailed: false) }
        #expect(!writer.accept(Data()))
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        #expect(throws: PikError.stale) { _ = try writer.finish(sourceFailed: false) }
        #expect(throws: (any Error).self) { _ = try BoundedMediaWriter(url: file, limit: 10) }
    }

    @Test func cancellationClosesTheFileBeforeAnyLateChunk() throws {
        let fixture = try Fixture()
        let file = fixture.base.appendingPathComponent("cancelled")
        let writer = try BoundedMediaWriter(url: file, limit: 8)
        #expect(writer.accept(Data([1, 2])))
        writer.cancel()
        writer.cancel()
        #expect(!writer.accept(Data([3, 4])))
        #expect(try Data(contentsOf: file) == Data([1, 2]))
        #expect(throws: PikError.stale) { _ = try writer.finish(sourceFailed: true) }
    }

    @Test func noPartialUploadsAndReceiptsCarryOverBetweenRuns() async throws {
        let fixture = try Fixture()
        let engine = fixture.engine
        let rows = ["example.heic", "missing.mov", "other.jpg", "hidden.mov"].compactMap { engine.photoItem(filename: $0, modified: nil) }
        let listing: FolderBackup.Listing = { engine.ordered(.init(items: rows), ledger: $0) }
        let stage: FolderBackup.Staging = { row, destination, budget in
            #expect(budget <= FolderBackup.maximumFile && budget > 0)
            let writer = try BoundedMediaWriter(url: destination, limit: budget)
            #expect(writer.accept(Data([10, 11])))
            #expect(writer.accept(Data([12, 13])))
            if row.name == "hidden.mov" { throw PikError.stale }
            return try writer.finish(sourceFailed: row.name == "missing.mov")
        }
        let send: FolderBackup.Send = { path, name, target in
            #expect(name == "example.heic" && target == "cloud")
            let contents = try Data(contentsOf: path)
            #expect(contents == Data([10, 11, 12, 13]))
            return "uploaded"
        }
        let conflict: FolderBackup.Conflict = { _, name in name == "other.jpg" }
        let once = await engine.run(listing: listing, stage: stage, check: {}, conflict: conflict, send: send)
        #expect(once.sent == 1 && once.deferred == 1 && once.conflicts == 1 && once.skipped == 1)
        let twice = await engine.run(listing: listing, stage: stage, check: {}, conflict: conflict, send: send)
        #expect(twice.sent == 0 && twice.unchanged == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: engine.staging.path).isEmpty)
    }

    @Test func accessRevokedBeforeSendingPreservesNoUpload() async throws {
        let fixture = try Fixture()
        let engine = fixture.engine
        let record = try #require(engine.photoItem(filename: "Private.mov", modified: nil))
        let report = await engine.run(listing: { _ in .init(items: [record]) }, stage: { _, _, _ in
            throw BackupReason.noAccess
        }, check: {}, conflict: { _, _ in
            Issue.record("Must not check the cloud folder for a revoked album")
            return false
        }, send: { _, _, _ in
            Issue.record("Revoked permission must stop upload")
            return "unexpected"
        })
        #expect(report.reason == .noAccess && report.sent == 0 && report.review == 0)
    }

    @Test func inconsistentSizesCannotBeUploadedOrFillTheDisk() async throws {
        let fixture = try Fixture()
        let engine = fixture.engine
        let rows = (1...12).compactMap { engine.photoItem(filename: "IMG_\($0).jpeg", modified: nil) }
        let result = await engine.run(listing: { _ in .init(items: rows) }, stage: { _, target, _ in
            try Data([1]).write(to: target)
            return 2
        }, check: {}, conflict: { _, _ in false }, send: { _, _, _ in
            Issue.record("Mismatched file sizes must be rejected")
            return "unexpected"
        })
        #expect(result.sent == 0)
        #expect(result.skipped == 4 && result.deferred == 8)
        #expect(try FileManager.default.contentsOfDirectory(atPath: engine.staging.path).isEmpty)
    }
}
