import Foundation
import Testing
@testable import PikPakKit

struct SampleLibraryTests {
    private func drive(_ entries: [CloudItem]) throws -> DriveIndex {
        try DriveIndex(IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }),
                                     cursor: nil, fullSync: .now, lastSync: .now))
    }

    @Test func newlySavedFilesOnlyAppearInsideSelectedRoots() throws {
        let added = CloudItem(id: "saved", name: "Lagoon.mov", parent: "photos")
        let index = try drive(SampleSpace.entries() + [added])
        let movies = try #require(index.snapshot.rows["movies"])
        let shows = try #require(index.snapshot.rows["shows"])
        let photos = try #require(index.snapshot.rows["photos"])
        let base = SampleSpace.catalog(index, roots: [movies, shows])
        #expect(base.works.count == 7)
        #expect(base.work(for: added.id) == nil)
        #expect(base.work(for: "e2")?.metadata?.cast.first?.id == base.work(for: "pine")?.metadata?.cast.first?.id)
        let expanded = SampleSpace.catalog(index, roots: [movies, photos, shows])
        let result = try #require(expanded.work(for: added.id))
        #expect(result.title == "Lagoon" && result.root == "photos" && result.category == .unknown)
        #expect(result.parts.map(\.file) == [added])
        #expect(SampleSpace.catalog(index, roots: []).works.isEmpty)
    }

    @Test func nestedSelectionsDoNotDuplicateEpisodesOrResurrectRemovedOnes() throws {
        var entries = SampleSpace.entries().filter { $0.id != "e3" }
        let moved = try #require(entries.firstIndex(where: { $0.id == "e4" }))
        entries[moved].parent = "movies"
        let index = try drive(entries)
        let north = try #require(index.snapshot.rows["north"])
        let roots = try [#require(index.snapshot.rows["shows"]), north, #require(index.snapshot.rows["movies"])]
        let library = SampleSpace.catalog(index, roots: roots)
        let series = try #require(library.work(for: "e2"))
        #expect(series.id == "north" && series.root == north.id)
        #expect(series.parts.map(\.id) == ["e1", "e2", "e2hd"])
        #expect(library.work(for: "e3") == nil)
        #expect(library.work(for: "e4")?.root == "movies")
        #expect(library.byFile.count == library.works.flatMap(\.parts).count)
        let single = SampleSpace.catalog(index, roots: [north])
        #expect(single.works.count == 1 && single.works.first?.root == north.id)
    }

    @Test func transferringMediaKeepsArtworkButCreatesIndependentFileIDs() throws {
        var cloud = SampleCloud()
        cloud.prepare()
        let share = try cloud.open(SampleCloud.sharedID, code: "")
        let original = try #require(share.files.first { $0.kind == .video })
        let copies = try cloud.copies(share, selected: [original.id], parent: "photos", existing: [original])
        let copy = try #require(copies.first)
        #expect(copy.id != original.id && copy.name != original.name)
        #expect(SampleSpace.scene(copy) == 1 && SampleSpace.scene(original) == 1)
        #expect(copy.bytes == original.bytes && copy.hash == original.hash)
        #expect(SampleSpace.scene(CloudItem(id: "fresh", name: "Sunrise.mov")) != nil)
        #expect(SampleSpace.scene(CloudItem(id: "text", name: "Readme.txt")) == nil)
    }

    @Test func seasonSelectionScopesResumeAndVersionWithoutChangingAutomaticAdvance() throws {
        let index = try drive(SampleSpace.entries())
        let north = try #require(index.snapshot.rows["north"])
        let work = try #require(SampleSpace.catalog(index, roots: [north]).work(for: "e2"))
        let first = HistoryEntry(id: "e2", name: "S01E02", seconds: 61, duration: 200)
        let last = HistoryEntry(id: "e3", name: "S01E03", seconds: 199, duration: 200)
        let second = HistoryEntry(id: "e4", name: "S02E01", seconds: 52, duration: 200)
        let preferred = try #require(work.parts.first { $0.id == "e2hd" })
        let choices = [work.id + ":" + preferred.slot: preferred.id]
        #expect(work.next(history: [first], choices: [:], inSeason: 2)?.id == "e4")
        #expect(work.next(history: [second, first], choices: [:], inSeason: 1)?.id == "e2")
        #expect(work.next(history: [second, first], choices: choices, inSeason: 1)?.id == "e2hd")
        #expect(work.next(history: [last], choices: [:], inSeason: 1)?.season == 1)
        #expect(work.next(history: [last], choices: [:])?.id == "e4")
        #expect(work.next(history: [first], choices: [:], inSeason: 3) == nil)
    }
}
