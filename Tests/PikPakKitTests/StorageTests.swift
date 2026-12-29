import Foundation
import Testing
@testable import PikPakKit

struct StorageTests {
    @Test func diskArtworkIsOptInAndHonorsBothLimits() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = ["a", "b", "c"].map { Digest.sha256(Data($0.utf8)).hex }
        var cache = BoundedDisk(directory: root)
        try cache.store(Data([1]), key: urls[0])
        #expect(cache.load(urls[0]) == nil)
        cache.configure(PreviewLimits(enabled: true, megabytes: 4, count: 2))
        let date = Date(timeIntervalSinceReferenceDate: 1000)
        try cache.store(Data([1]), key: urls[0], now: date)
        try cache.store(Data([2]), key: urls[1], now: date.addingTimeInterval(1))
        #expect(cache.load(urls[0], now: date.addingTimeInterval(2)) == Data([1]))
        try cache.store(Data([3]), key: urls[2], now: date.addingTimeInterval(3))
        #expect(cache.load(urls[1]) == nil)
        #expect(cache.used == 2 && cache.count == 2)
        let large = Data(repeating: 4, count: 800_000)
        try cache.store(large, key: urls[0], now: date.addingTimeInterval(4))
        try cache.store(large, key: urls[2], now: date.addingTimeInterval(5))
        cache.configure(PreviewLimits(enabled: true, megabytes: 1, count: 2))
        #expect(cache.used == 800_000 && cache.load(urls[0]) == nil)
        #expect(cache.load(urls[2]) == large)
        #expect(throws: PikError.unsafeFile) { try cache.store(Data([1]), key: "../file") }
        #expect(throws: PikError.oversized) { try cache.store(large + large, key: urls[1]) }
        var reopened = BoundedDisk(directory: root)
        reopened.configure(cache.limits)
        #expect(reopened.count == 1 && reopened.load(urls[2]) == large)
        try reopened.clear()
        #expect(reopened.used == 0 && reopened.count == 0 && reopened.load(urls[2]) == nil)
    }

    @Test func recentIndexWinsAndCleanupIsScoped() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalFiles(owner: "one", container: root)
        let file = CloudItem(id: "file", name: "new.mp4")
        let saved = IndexSnapshot(rows: [file.id: file], cursor: nil, fullSync: .now, lastSync: .now)
        try disk.save(saved, name: "index.json", cached: true)
        try disk.save([CloudItem](), name: disk.listingName(""), cached: true)
        let listing = disk.cache.appendingPathComponent(disk.listingName(""))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-90)], ofItemAtPath: listing.path)
        try disk.save(AccountState(), name: "workspace.json")
        let other = disk.cache.appendingPathComponent("image")
        try Data([1]).write(to: other)
        let (client, _) = fixtureClient([])
        let repo = DriveRepository(client: client, files: disk)
        #expect(await repo.cached(.folder("")) == [file])
        try await repo.clear(directoriesOnly: true)
        #expect(await repo.cached(.folder("")) == nil)
        #expect(try Data(contentsOf: other) == Data([1]))
        #expect(try disk.read(AccountState.self, name: "workspace.json") != nil)
    }
}
