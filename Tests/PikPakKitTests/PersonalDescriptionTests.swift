import Foundation
import Testing
@testable import PikPakKit

struct PersonalDescriptionTests {
    let first = CloudItem(id: "first", name: "Arctic.S01E01.1080p.mp4", parent: "folder")
    let second = CloudItem(id: "second", name: "Arctic.S02E03.2160p.mp4", parent: "folder")
    let third = CloudItem(id: "third", name: "Arctic.S02E03.1080p.mp4", parent: "folder")

    var series: Work {
        let info = Metadata(provider: .tmdb, key: "tv/42", title: "Arctic", year: 2024, summary: "Original",
                            category: .series, series: true, genres: ["Nature"], cast: [Person(id: "people", name: "Jane")])
        return Work(id: "original", title: "Arctic", year: 2024, category: .series,
                    parts: [MediaPart(file: first, season: 1, episode: 1, height: 1080),
                            MediaPart(file: second, season: 2, episode: 3, height: 2160),
                            MediaPart(file: third, season: 2, episode: 3, height: 1080)], root: "folder", metadata: info)
    }

    var details: PersonalDescription {
        PersonalDescription(title: "自选剧集", year: 2025, category: .documentary, people: ["小山", "Remy"],
                            genres: ["日常", "自然"], summary: "个人备注")
    }

    @Test func combinedWorkKeepsNavigationQualityAndOriginalSource() throws {
        let catalog = Catalog([series])
        let source = try #require(series.metadata)
        var library = CatalogPreferences()
        library.metadata[source.id] = source
        library.selectedSeasons[series.id] = 2
        library.favoriteIDs.insert(series.id)
        library.selectedSource[series.id + ":" + series.parts[2].slot] = third.id
        for file in [first, second, third] { library.corrections[file.id] = LibraryBinding(match: source.id) }
        let initial = library
        try PersonalEdit(work: series, library: library).apply(details, to: &library, catalog: catalog)
        let edited = catalog.applying(library.corrections)
        let work = try #require(edited.work(for: first.id))
        #expect(work.id == series.id)
        #expect(work.metadata?.provider == .personal)
        #expect(work.title == "自选剧集")
        #expect(work.category == .documentary)
        #expect(work.metadata?.cast.map(\.name) == ["小山", "Remy"])
        #expect(work.metadata?.summary == "个人备注")
        #expect(work.genres == ["日常", "自然"])
        #expect(work.seasons == [1, 2])
        #expect(work.next(history: [], choices: library.selectedSource, inSeason: 2)?.file == third)
        #expect(library.metadata[source.id] == source)
        #expect(library.favoriteIDs.contains(work.id))
        var amended = details
        amended.title = "重命名"
        try PersonalEdit(work: work, library: library).apply(amended, to: &library, catalog: edited)
        let next = catalog.applying(library.corrections)
        let final = try #require(next.work(for: second.id))
        #expect(final.title == "重命名")
        try PersonalEdit(work: final, library: library).apply(nil, to: &library, catalog: next)
        #expect(library == initial)
        #expect(catalog.applying(library.corrections).works.first?.metadata == source)
    }

    @Test func inputLimitsAndNames() throws {
        var local = PersonalDraft(work: series)
        #expect(local.people == "Jane" && local.genres == "Nature")
        local.title = "  海湾  "
        local.year = "2200"
        local.people = " A , a， 夏雨、 小周 \n夏雨,🌲"
        local.genres = "生活、生活，自然"
        let value = try #require(local.parsed)
        #expect(value.people == ["A", "夏雨", "小周", "🌲"])
        #expect(value.year == 2200)
        #expect(value.genres == ["生活", "自然"])
        #expect(value.title == "海湾")
        for year in ["1700", "2201", "２０２０", "year", "001800"] {
            local.year = year
            #expect(local.parsed == nil)
        }
        local.year = ""
        #expect(local.parsed != nil && local.parsed?.year == nil)
        local.title = String(repeating: "字", count: 251)
        #expect(local.parsed == nil)
        local.title = " \n "
        #expect(local.parsed == nil)
    }

    @Test func aLateChangeDoesNotOverwriteAnyPart() throws {
        let catalog = Catalog([series])
        var library = CatalogPreferences()
        let sheet = PersonalEdit(work: series, library: library)
        library.corrections[third.id] = LibraryBinding(skipped: true)
        let previous = library
        #expect(throws: PikError.stale) { try sheet.apply(details, to: &library, catalog: catalog) }
        #expect(library == previous)
        var changed = series
        changed.parts.removeLast()
        #expect(throws: PikError.stale) { try sheet.apply(details, to: &library, catalog: Catalog([changed])) }
        #expect(library == previous)
    }

    @Test func mustNotMergeAcrossRestrictionsOrOfferAProvider() throws {
        var library = CatalogPreferences()
        let catalog = Catalog([series])
        try PersonalEdit(work: series, library: library).apply(details, to: &library, catalog: catalog)
        var publicRow = series
        var restricted = series
        restricted.id = "sensitive"
        restricted.category = .restricted
        publicRow.parts = [series.parts[0]]
        restricted.parts = Array(series.parts.dropFirst())
        let separated = Catalog([publicRow, restricted]).applying(library.corrections)
        #expect(separated.works.count == 2)
        #expect(separated.work(for: second.id)?.category == .restricted)
        let privateWork = try #require(separated.work(for: second.id))
        let edit = PersonalEdit(work: privateWork, library: library)
        #expect(throws: PikError.invalidInput) { try edit.apply(details, to: &library, catalog: separated) }
        let lookup = MetadataServices(keys: ServiceKeys(), language: "zh-CN")
        #expect(!lookup.available(.personal))
        #expect(!lookup.allows(.personal, for: .series))
        #expect(!lookup.allows(.personal, for: .restricted))
    }

    @Test func androidPreviousAssignmentSurvivesEditingSyncAndReset() throws {
        let current = SyncContent(state: AccountState(), keys: ServiceKeys())
        let data = DroidData(groups: ["media-library/screen-bindings": [
            "first": ["title": "北边", "year": 2025, "kind": "Episode", "season": 2, "episode": 8, "partition": "local:first",
                      "local": ["category": "Series", "year":"2025", "title": "北边", "summary":"简介", "cast": "Liz, liz、明", "tags": "海岸、旅行"],
                      "previous": ["title": "North", "year": 2024, "kind": "Episode", "season": 1, "episode": 1, "partition": "file:first"]]
        ]])
        let imported = try data.plan(for: current, chosen: [.library], index: nil, known: [first]).applying(to: current)
        var library = imported.state.library
        let source = Catalog([series])
        let catalog = source.applying(library.corrections)
        let local = try #require(catalog.work(for: first.id))
        #expect(local.metadata?.cast.map(\.name) == ["Liz", "明"])
        #expect(local.title == "北边" && local.year == 2025)
        #expect(local.parts.first?.episode == 8)
        #expect(local.parts.first?.season == 2)
        #expect(local.parts.count == 1 && catalog.work(for: second.id)?.parts.count == 2)
        try PersonalEdit(work: local, library: library).apply(details, to: &library, catalog: catalog)
        var backup = current
        backup.state.library = library
        let archive = try backup.export(.library)
        var restored = current
        try restored.replace(.library, with: archive)
        let refreshed = source.applying(restored.state.library.corrections)
        let updated = try #require(refreshed.work(for: first.id))
        try PersonalEdit(work: updated, library: restored.state.library)
            .apply(nil, to: &restored.state.library, catalog: refreshed)
        let previous = restored.state.library.corrections[first.id]
        #expect(previous?.personal == nil)
        #expect(previous?.identity?.title == "North")
        #expect(previous?.identity?.partition == "file:first")
        #expect(previous?.identity?.episode == 1)
    }

    @Test func malformedPreviousRecordsAndSyncEditsAreRejected() throws {
        let before = SyncContent(state: AccountState(), keys: ServiceKeys())
        let bad = DroidData(groups: ["media-library/screen-bindings": [
            "first": ["title":"Ice", "kind":"Film", "partition":"local:first",
                      "local":["title":"Ice", "category":"Films"], "previous":["previous":["title":"extra"]]]
        ]])
        #expect(throws: PikError.malformed) { _ = try bad.plan(for: before, chosen: [.library], index: nil, known: [first]) }
        let broken = LibraryBinding(personal: details)
        let document = SyncDocument(records: ["corrections/first": try JSON.wrap(broken)])
        var result = before
        #expect(throws: PikError.malformed) { try result.replace(.library, with: document) }
    }
}
