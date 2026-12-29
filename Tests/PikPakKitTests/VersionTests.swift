import Foundation
import Testing
@testable import PikPakKit

struct VersionTests {
    private let a = CloudItem(id: "a", name: "Arctic.S01E02.1080p.mp4", parent: "folder")
    private let b = CloudItem(id: "b", name: "Arctic.S01E02.2160p.mp4", parent: "folder")
    private let movie = CloudItem(id: "c", name: "Dune (2025).mp4", parent: "folder")
    private var source: Catalog {
        Catalog([
            Work(id: "series1", title: "Arctic", year: 2024, category: .series,
                 parts: [MediaPart(file: a, season: 1, episode: 2, height: 1080),
                         MediaPart(file: b, season: 1, episode: 2, height: 2160)], root: "folder"),
            Work(id: "film1", title: "Dune", year: 2025, category: .film,
                 parts: [MediaPart(file: movie)], root: "folder")
        ])
    }

    @Test func selectSplitRejoinAndRestore() throws {
        var library = CatalogPreferences()
        let catalog = source
        let base = catalog.identity(for: a, bindings: [:])
        let separate = base.separated(fileID: a.id)
        try library.setIdentity(separate, for: a, expected: nil)
        let split = catalog.applying(library.corrections)
        #expect(split.works.count == 3)
        #expect(split.work(for: a.id)?.id != split.work(for: b.id)?.id)
        #expect(split.work(for: b.id)?.parts.count == 1)
        #expect(throws: PikError.stale) { try library.setIdentity(nil, for: a, expected: nil) }
        try library.setIdentity(base, for: a, expected: separate)
        let merged = catalog.applying(library.corrections)
        let series = try #require(merged.work(for: a.id))
        #expect(series.parts.count == 2 && series.order(choices: [:]).count == 1)
        #expect(series.order(choices: [:]).first?.id == b.id)
        #expect(series.next(history: [], choices: ["series1:1.2": a.id])?.id == a.id)
        try library.setIdentity(base, for: movie, expected: nil)
        #expect(catalog.applying(library.corrections).work(for: movie.id)?.id == series.id)
        try library.setIdentity(nil, for: movie, expected: base)
        try library.setIdentity(nil, for: a, expected: base)
        #expect(library.corrections.isEmpty)
        #expect(catalog.applying(library.corrections).work(for: movie.id)?.id == "film1")
    }

    @Test func rangeCollectionAndSpecialTypesHaveDistinctSlots() throws {
        let ova = VersionIdentity(title: "Arctic", year: 2024, kind: .ova, episode: 2, partition: "directory:folder")
        let oad = VersionIdentity(title: "Arctic", year: 2024, kind: .oad, episode: 2, partition: "directory:folder")
        let combined = VersionIdentity(title: "Arctic", year: 2024, kind: .collection, season: 1, episode: 2, last: 5,
                                       partition: "directory:folder")
        let library = source.applying(["a": LibraryBinding(identity: ova), "b": LibraryBinding(identity: oad),
                                       "c": LibraryBinding(identity: combined)])
        let series = try #require(library.work(for: "b"))
        #expect(series.order(choices: [:]).count == 3)
        #expect(series.seasons == [0, 1])
        #expect(series.parts.last?.episodeLabel.contains("2–5") == true)
        #expect(series.parts.last?.slot != source.works[0].parts[0].slot)
    }

    @Test func malformedDraftCannotOverwriteLocalChoices() throws {
        let identity = source.identity(for: a, bindings: [:])
        var draft = VersionDraft(identity)
        #expect(draft.identity == identity)
        draft.year = "3000"
        #expect(draft.identity == nil)
        draft.year = "abc"
        #expect(draft.identity == nil)
        draft.year = ""
        draft.episode = ""
        #expect(draft.identity == nil)
        draft.kind = .film
        #expect(draft.identity?.season == nil && draft.identity?.kind == .film)
        draft.kind = .collection
        draft.episode = "6"
        draft.last = "5"
        #expect(draft.identity == nil)
        draft.last = "7"
        #expect(draft.identity?.valid == true)
        draft.partition = "file:../x"
        #expect(draft.identity == nil)
        var settings = CatalogPreferences()
        var bad = identity
        bad.title = "  "
        #expect(throws: PikError.invalidInput) { try settings.setIdentity(bad, for: a, expected: nil) }
        #expect(settings.corrections.isEmpty)
    }

    @Test func privatePartitionsStayPrivateEvenAfterAnImportedJoin() throws {
        var entries = source.works
        entries[1].category = .restricted
        let value = source.identity(for: a, bindings: [:])
        let catalog = Catalog(entries).applying([movie.id: LibraryBinding(identity: value)])
        #expect(catalog.work(for: movie.id)?.category == .restricted)
        #expect(catalog.work(for: movie.id)?.id != catalog.work(for: a.id)?.id)
    }

    @Test func androidAndSwiftArchivesKeepTheCompleteAssignment() throws {
        let before = SyncContent(state: AccountState(), keys: ServiceKeys())
        let droid = DroidData(groups: ["media-library/screen-bindings": [
            "a": ["title": "Arctic", "year": 2024, "kind": "Collection", "season": 1,
                  "episode": 2, "last": 5, "partition": "file:a"]
        ]])
        let plan = try droid.plan(for: before, chosen: [.library], index: nil, known: [a])
        let imported = try plan.applying(to: before)
        let expected = VersionIdentity(title: "Arctic", year: 2024, kind: .collection, season: 1, episode: 2,
                                       last: 5, partition: "file:a")
        #expect(imported.state.library.corrections["a"]?.identity == expected)
        let doc = try imported.export(.library)
        var restored = before
        try restored.replace(.library, with: doc)
        #expect(restored.state.library.corrections["a"]?.identity == expected)
    }

    @Test func technicalSummaryReflectsTheOriginalVariant() throws {
        let details = try FileDetails(["id":"a", "name":"track.mov", "medias":[
            ["is_origin":false, "video":["height":720, "video_codec":"AVC"]],
            ["is_origin":true, "video":["width":"3840", "height":2160, "video_codec":"HEVC"]]
        ]])
        #expect(details.originalDescription == "3840 × 2160 · HEVC")
    }
}
