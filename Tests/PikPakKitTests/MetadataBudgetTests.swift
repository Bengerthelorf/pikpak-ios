import Foundation
import Testing
@testable import PikPakKit

private actor MetadataProbe {
    private(set) var active = 0
    private(set) var peak = 0
    private(set) var requested = [Int]()

    func visit(_ index: Int, milliseconds: Int = 15) async throws {
        requested.append(index)
        active += 1
        peak = max(active, peak)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(milliseconds))
    }
}

struct MetadataBudgetTests {
    @Test func serialQueriesStopWhenPrioritySourceSucceeds() async throws {
        let probe = MetadataProbe()
        let result = try await MetadataSearch.sites([0,1,2], parallel: false, exact: true, title: "Frost", year: 2026) { index in
            try await probe.visit(index)
            return [Metadata(provider: .rules, key: "\(index)", title: "Frost", year: 2026, category: .film)]
        }
        #expect(result.map(\.key) == ["0"])
        #expect(await probe.requested == [0])
    }

    @Test func aFastResponseDoesNotOverridePriorityOrYear() async throws {
        let probe = MetadataProbe()
        let result = try await MetadataSearch.sites([0,1,2,3], parallel: true, exact: true, title: "Frost", year: 2026) { index in
            try await probe.visit(index, milliseconds: index == 1 ? 50 : 3)
            return [Metadata(provider: .rules, key: "\(index)", title: "Frost", year: index == 0 ? 2023 : 2026, category: .film)]
        }
        #expect(result.map(\.key) == ["1"])
        #expect(await probe.requested.sorted() == [0,1,2])
        #expect(await probe.peak <= 3)
    }

    @Test func collectsPartialManualResultsWithSourceOrderAndNoDuplicates() async throws {
        let results = try await MetadataSearch.sites([0,1,2,3], parallel: true, exact: false, title: "Frost", year: nil) { index in
            if index == 1 { throw PikError.unavailable }
            return [Metadata(provider: .rules, key: String(index % 3), title: "Frost", category: .film)]
        }
        #expect(results.map(\.key) == ["0","2"])
        await #expect(throws: PikError.denied) {
            try await MetadataSearch.sites([1,2], parallel: true, exact: false, title: "Frost", year: nil) { _ in
                throw PikError.denied
            }
        }
    }

    @Test func sharesSiteCapacityAcrossConcurrentTitleLookups() async throws {
        var keys = ServiceKeys()
        #expect(keys.libraryLimit == 6 && !keys.querySitesTogether)
        keys.lookupLimit = 999
        #expect(keys.libraryLimit == 6)
        keys.libraryLimit = 3
        keys.querySitesTogether = true
        let budget = MetadataBudget(keys: keys)
        let probe = MetadataProbe()
        let codes = MetadataProbe()
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            for i in 0..<18 {
                tasks.addTask {
                    try await budget.perform(.site("source-\(i % 6)")) { try await probe.visit(i) }
                }
                if i < 5 { tasks.addTask { try await budget.perform(.codes) { try await codes.visit(i) } } }
            }
            try await tasks.waitForAll()
        }
        let maximum = await probe.peak
        #expect(maximum > 1 && maximum <= keys.libraryLimit)
        #expect(await codes.peak == 1)
        #expect(await probe.requested.sorted() == Array(0..<18))
        #expect(await probe.active == 0)
        let state = SyncContent(state: AccountState(), keys: keys)
        #expect(try state.export(.services).records.isEmpty)
        #expect(try JSON.wrap(keys).unpack(ServiceKeys.self).libraryLimit == 3)
        #expect(try JSON.wrap(ServiceKeys()).unpack(ServiceKeys.self).parallelSites == nil)
    }

    @Test func blocksOnlyThrottledLaneUntilNextRun() async throws {
        let budget = MetadataBudget(keys: ServiceKeys())
        await #expect(throws: PikError.service(429, "")) {
            try await budget.perform(.site("primary")) { throw PikError.service(429, "") }
        }
        await #expect(throws: PikError.unavailable) {
            try await budget.perform(.site("primary")) { 5 }
        }
        #expect(try await budget.perform(.site("backup")) { 7 } == 7)
        await #expect(throws: PikError.service(404, "")) {
            try await budget.perform(.site("backup")) { throw PikError.service(404, "") }
        }
        #expect(try await budget.perform(.site("backup")) { 8 } == 8)
        let next = MetadataBudget(keys: ServiceKeys())
        #expect(try await next.perform(.site("primary")) { 9 } == 9)
    }

    @Test func cancellationDoesNotKeepAQueuedLookupOrConsumeAPermit() async throws {
        let budget = MetadataBudget(keys: ServiceKeys())
        let (entered, signal) = AsyncStream.makeStream(of: Bool.self)
        let running = Task {
            try await budget.perform(.codes) {
                signal.yield(true)
                try await Task.sleep(for: .seconds(5))
            }
        }
        for await _ in entered { break }
        let waiting = Task { try await budget.perform(.codes) { true } }
        try await Task.sleep(for: .milliseconds(20))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(try await budget.perform(.codes) { true })
    }

    @Test func restrictsAutomaticRequestsByFileOwnerEvenForMergedSeasons() throws {
        let root = CloudItem(id: "public", name: "Library", folder: true)
        let other = CloudItem(id: "nested", name: "Private", parent: root.id, folder: true)
        let a = CloudItem(id: "a", name: "Glacier S01E01.mp4", parent: root.id)
        let b = CloudItem(id: "b", name: "Glacier S02E01.mp4", parent: other.id)
        let files = [root, other, a, b]
        let index = try DriveIndex(IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) }),
                                                cursor: nil, fullSync: .now, lastSync: .now))
        let work = Work(id: "work", title: "Glacier", category: .series, parts: [MediaPart(file: a), MediaPart(file: b)],
                        root: "public", confident: true)
        let api = MetadataServices(keys: ServiceKeys(tmdb: "fixture"), language: "zh-CN")
        var prefs = CatalogPreferences(roots: [root, other])
        func candidates() throws -> [MetadataQuery] {
            try MetadataQuery.candidates(catalog: Catalog([work]), index: index, preferences: prefs, api: api)
        }
        let all = try candidates()
        #expect(all.count == 2)
        #expect(all.map { $0.work.parts.map(\.id) } == [["b"], ["a"]])
        prefs.policies[other.id] = FolderPolicy(automatic: false)
        #expect(try candidates().map { $0.work.root } == ["public"])
        prefs.policies[other.id] = FolderPolicy(category: .restricted)
        #expect(try candidates().flatMap { $0.work.parts.map(\.id) } == ["a"])
        prefs.corrections["a"] = LibraryBinding(skipped: true)
        #expect(try candidates().isEmpty)
    }

    @Test func restrictedResultsNeverUsePublicLookupsAndMismatchedDetailsAreDiscarded() async throws {
        let http = Fixture(replies: [
            HTTPReply(["results":[["id":1, "title":"Ice", "release_date":"2026-01-01"]]]),
            HTTPReply(["id":1, "title":"Ice", "release_date":"2010-01-01"])
        ])
        let api = MetadataServices(keys: ServiceKeys(tmdb: "fixture", adultEnabled: true), language: "zh-CN", http: http)
        var work = Work(id: "a", title: "Ice", year: 2026, category: .restricted, parts: [], root: "")
        let privateQuery = MetadataQuery(work: work, policy: FolderPolicy())
        #expect(try await privateQuery.resolve(using: api).entry == nil)
        #expect(await http.requests.isEmpty)
        work.category = .film
        let publicQuery = MetadataQuery(work: work, policy: FolderPolicy())
        #expect(try await publicQuery.resolve(using: api).entry == nil)
        #expect(await http.requests.count == 2)
    }
}
