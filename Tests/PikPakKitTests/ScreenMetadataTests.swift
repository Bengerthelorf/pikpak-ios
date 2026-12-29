import Foundation
import Testing
@testable import PikPakKit

struct ScreenMetadataTests {
    private let tv = Metadata(provider: .tmdb, key: "tv/12", title: "North", category: .series, series: true)
    private func api(_ http: Fixture) -> MetadataServices {
        MetadataServices(keys: ServiceKeys(tmdb: "test-tmdb"), language: "zh-CN", http: http)
    }

    @Test func seasonGuideKeepsLocalVersionsAndHasNoInventedFiles() async throws {
        var season: JSON = ["season_number": 2]
        season["episodes"] = [
            ["episode_number": 3, "name": "Winter", "runtime": -1, "still_path": "//other.site/foreign"],
            ["episode_number": 1, "name": "New Snow", "season_number": 2, "still_path": "/snow.jpg",
             "air_date":"2026-01-01", "runtime": 49],
            ["episode_number": 2, "name": "Fishermen"],
            ["episode_number": 2, "name": "Duplicated"],
            ["episode_number": 8, "season_number": 3],
            ["episode_number": 0],
            ["episode_number": 4,"adult":true]
        ]
        let stills: JSON = ["stills": [["file_path": "/1.jpg"], ["file_path": "/x..y"], ["file_path": "/1.jpg"]]]
        let fixture = Fixture(replies: [HTTPReply(season), HTTPReply(stills)])
        let service = api(fixture)
        let guide = try await service.guide(tv, season: 2)
        #expect(guide.entries.map(\.id) == [1,2,3])
        #expect(guide.entries.first?.date == "2026-01-01")
        #expect(guide.entries.first?.minutes == 49)
        #expect(guide.entries[2].image == nil)
        #expect(guide.entries.first?.image?.absoluteString == "https://image.tmdb.org/t/p/w300/snow.jpg")
        let images = try await service.photographs(tv, season: 2, episode: 1)
        #expect(images.map(\.lastPathComponent) == ["1.jpg"])
        let requests = await fixture.requests
        #expect(requests.first?.url?.path == "/3/tv/12/season/2")
        #expect(requests.last?.url?.path == "/3/tv/12/season/2/episode/1/images")
        #expect(requests.first?.param("language") == "zh-CN")

        func part(_ id: String, season: Int = 2, ep: Int = 1, end: Int? = 2) -> MediaPart {
            MediaPart(file: CloudItem(id: id, name: id + ".mp4"), season: season, episode: ep, through: end)
        }
        let originals = [part("first", season: 1), part("hd"), part("uhd")]
        var work = Work(id: "north", title: "North", category: .series, parts: originals, root: "", metadata: tv)
        let choices = [work.id + ":" + originals[1].slot: "uhd"]
        let files = guide.files(in: work, choices: choices)
        #expect(files[1]?.id == "uhd" && files[2]?.id == "uhd" && files[3] == nil)
        work.parts.append(part("single", ep: 2, end: nil))
        #expect(guide.files(in: work, choices: choices)[2]?.id == "single")
        work.category = .restricted
        #expect(guide.files(in: work, choices: choices).isEmpty)
        work.category = .series
        work.metadata?.key = "tv/13"
        #expect(guide.files(in: work, choices: choices).isEmpty)
    }

    @Test func guideRejectsUnsupportedOriginsAndMismatchedSeasons() async throws {
        let fixture = Fixture(replies: [HTTPReply(["season_number": 1, "episodes": []])])
        let service = api(fixture)
        var invalid = tv
        invalid.key = "tv/12/../34"
        await #expect(throws: PikError.invalidInput) { try await service.guide(invalid, season: 1) }
        invalid = tv
        invalid.category = .restricted
        await #expect(throws: PikError.invalidInput) { try await service.guide(invalid, season: 1) }
        await #expect(throws: PikError.invalidInput) { try await service.photographs(tv, season: 1, episode: 0) }
        #expect(await fixture.requests.isEmpty)
        await #expect(throws: PikError.malformed) { try await service.guide(tv, season: 2) }
    }

    @Test func creatorsAndAdditionalCreditsAreDeduplicated() async throws {
        var data: JSON = ["id": 12, "name":"North", "vote_count":10, "vote_average":8,
                          "first_air_date":"2026-01-08", "origin_country":["US","US","ZZZZ"], "original_language":"en"]
        data["created_by"] = [["id": 12, "name":"Rae"]]
        data["aggregate_credits"] = [
            "crew":[["id":12, "name":"Rae", "jobs":[["job":"Director"],["job":"Writer"]]]],
            "cast":[["id":40,"name":"Actor","roles":[["character":"Sailor"],["character":"Sailor"]]]]
        ]
        data["content_ratings"] = ["results":[["iso_3166_1":"US","rating":"TV-PG"]]]
        let fixture = Fixture(replies: [HTTPReply(data)])
        let result = try await api(fixture).detail(tv)
        let facts = try #require(result.facts)
        #expect(facts.countries == ["US"])
        #expect(facts.certifications.first?.rating == "TV-PG")
        #expect(facts.crew.map(\.name) == ["Rae"])
        #expect(facts.crew.first?.credits == [.creator,.director,.writer])
        #expect(result.cast.first?.role == "Sailor")
        #expect(result.directors == ["Rae"])
        #expect(facts.votes == 10)
        #expect(result.rating == 8)
        let request = await fixture.requests.first
        #expect(request?.param("append_to_response")?.contains("aggregate_credits") == true)
    }

    @Test func highlightsExcludeUnrelatedResultsAndUseTheatricalRatings() async throws {
        let film = Metadata(provider: .tmdb, key: "movie/44", title: "Film", category: .film)
        let dates: JSON = ["iso_3166_1":"GB","release_dates":[
            ["type":4,"certification":"15"], ["type":3,"certification":"12A"]]]
        let entry: JSON = ["id":44, "title":"Film", "release_dates": ["results":[dates]]]
        let known: JSON = ["id":44, "media_type":"movie", "title":"Film", "vote_count":5, "release_date":"2020-05-02"]
        let other: JSON = ["id":44, "media_type":"tv", "name":"Series", "vote_count":7]
        let excluded: JSON = ["id":99, "media_type":"tv", "name":"Other", "adult":true, "vote_count":10]
        let credits: JSON = ["cast":[known, excluded], "crew":[other, known]]
        let fixture = Fixture(replies: [HTTPReply(entry), HTTPReply(["id": 7, "combined_credits": credits]),
                                         HTTPReply(["id":7, "adult":true])])
        let data = try await api(fixture).detail(film)
        #expect(data.facts?.certifications.first?.rating == "12A")
        let person = Person(id: "tmdb-7", name: "Rae")
        let updated = try await api(fixture).biography(person)
        #expect(updated.highlights == ["Series","Film · 2020"])
        await #expect(throws: PikError.malformed) { try await api(fixture).biography(person) }
    }

    @Test func artworkImportAndBackupKeepPosterAndHeroIndependent() throws {
        let views: [String: JSON] = [
            "tv:12": ["poster":["type":"Poster","path":"/film.jpg"],
                      "hero":["type":"Backdrop","path":"/hero.jpg"]]
        ]
        let payload = DroidData(groups: ["media-library/tmdb-matches":["episode":["kind":"Tv","id":12]],
                                         "media-library/tmdb-artwork": views])
        var local = SyncContent(state: AccountState(), keys: ServiceKeys())
        let file = CloudItem(id:"episode", name:"North.S02E01.mp4")
        let imported = try payload.plan(for: local, chosen: [.library], index: nil, known: [file]).applying(to: local)
        try local.replace(.library, with: imported.export(.library))
        let display = api(Fixture(replies: [])).display(local.state.library)
        #expect(display.corrections["episode"]?.poster?.lastPathComponent == "film.jpg")
        #expect(display.corrections["episode"]?.backdrop?.lastPathComponent == "hero.jpg")
        let unwelcome = URL(string: "https://other.example.org/t/p/w1280/unapproved.jpg")!
        local.state.library.corrections["episode"]?.backdrop = unwelcome
        var record = tv
        record.facts = ScreenFacts(crew: [Person(id: "tmdb-1", name: "Rae", portrait: unwelcome)])
        local.state.library.metadata[tv.id] = record
        let safe = api(Fixture(replies: [])).display(local.state.library)
        #expect(safe.corrections["episode"]?.backdrop == nil)
        #expect(safe.metadata[tv.id]?.facts?.crew.first?.portrait == nil)
        #expect(safe.corrections["episode"]?.poster?.lastPathComponent == "film.jpg")
    }
}
