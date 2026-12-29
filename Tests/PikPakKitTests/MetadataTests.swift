import Foundation
import Testing
@testable import PikPakKit

struct MetadataTests {
    let source = #"""
    {"schemaVersion":1,"id":"example_catalog","name":"测试","baseUrl":"https://catalog.example.org/films",
     "search":{"mode":"list","format":"json","path":"/search?q={query}","items":"results",
     "fields":{"id":{"path":"id"},"number":{"path":"code"},"title":{"path":"title"}}},
     "details":{"format":"json","path":"/api/movies/{id}","fields":{
      "number":{"path":"code"},"title":{"path":"title"},"cast":{"path":"performers.name"},
      "stills":{"path":"images.stills"},"summary":{"path":"description"},"genres":{"path":"tags"},"cover":{"path":"image"}}},
      "artwork":{"still":{"hosts":["@site","img.example.org"]}}}
    """#

    @Test func jsonRulesAndSeparation() async throws {
        let search: JSON = ["id": "f17", "title": "山间", "code": "EX-12"]
        var details = search
        details["performers"] = [["name":"演员甲"],["name":"演员乙"],["name":"演员甲"]]
        details["images"] = ["stills":["https://img.example.org/movie.jpg","https://forged.example.org/b.jpg","/1.jpg"]]
        details["tags"] = ["自然","纪录"]
        details["image"] = "https://img.example.org/not-allowed.jpg"
        let http = Fixture(replies: [HTTPReply(["results":[search]]), HTTPReply(details)])
        let rule = try CatalogRule(source)
        let query = "a?b+c/d"
        let found = try await rule.search(query, http: http)
        #expect(found.count == 1)
        let entry = try await rule.details(id: "f17", http: http)
        let requests = await http.requests
        #expect(requests.first?.param("q") == query)
        #expect(requests.last?.url?.path == "/films/api/movies/f17")
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(entry.code == "EX-12")
        #expect(entry.cast.map(\.name) == ["演员甲","演员乙"])
        #expect(entry.genres == ["自然","纪录"])
        #expect(entry.stills.count == 2)
        #expect(entry.posters.isEmpty)
        #expect(MetadataServices.unique(found, title: "EX12", year: nil)?.title == "山间")
    }

    @Test func invalidInputs() throws {
        for host in ["localhost","127.0.0.1","[::1]","192.168.0.1","foo.local","name@catalog.example.org","x.lan"] {
            #expect(throws: PikError.invalidInput) { try CatalogRule(source.replacingOccurrences(of: "catalog.example.org", with: host)) }
        }
        #expect(throws: PikError.invalidInput) { try CatalogRule(source.replacingOccurrences(of: "/search?", with: "//evil.example/")) }
        #expect(throws: PikError.oversized) { try CatalogRule(String(repeating: " ", count: 65 << 10)) }
    }

    @Test func bundledRulesAndSelectors() async throws {
        let bundle = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("PikPak/Resources/Rules")
        let local = try ["javbus", "jav321", "missav"].map { name in
            try CatalogRule(String(contentsOf: bundle.appendingPathComponent(name + ".json"), encoding: .utf8))
        }
        #expect(local.allSatisfy { $0.restricted })
        let listing = #"<div><a class="movie-box" href="/movie/keep"><date>EX-01</date><img title="海边"></a></div>"#
        let detail = #"<div><a class="bigImage"><img title="海边" src="/poster.jpg"></a><div class="info"><p><span>品番</span>：EX-01</p></div></div>"#
        let http = Fixture(replies: [.init(data: Data(listing.utf8), status: 200),.init(data: Data(detail.utf8), status: 200)])
        let result = try await local[0].search("EX-01", http: http)
        #expect(result.first?.key == "javbus/keep")
        let record = try await local[0].details(id: "keep", http: http)
        #expect(record.title == "海边")
        #expect(record.code == "EX-01")
        let redirect = Fixture(replies: [.init(data: Data(), status: 302, headers: ["Location": "https://elsewhere.example.org/video/ex"])])
        #expect(try await local[1].search("EX-01", http: redirect).isEmpty)
        #expect(await redirect.requests.count == 1)
    }

    @Test func tmdbMatchAndDetailsKeepTokenOnAPIHost() async throws {
        var item: JSON = ["id": 73, "title": "海岛日记", "release_date": "2026-08-21", "poster_path": "/poster.jpg",
                          "genres": [["id":99,"name":"纪录"]], "credits": ["cast": [["id":45,"name":"演员"]]]]
        item["images"] = ["backdrops": [["file_path":"/back.jpg"]]]
        let mock = Fixture(replies: [HTTPReply(["results":[item]]), HTTPReply(item),
                                     HTTPReply(["id":45, "name":"演员", "biography":"演员简介"])])
        let api = MetadataServices(keys: ServiceKeys(tmdb: "only-tmdb"), language: "zh-CN", http: mock)
        let results = try await api.search("海岛日记", using: .tmdb, series: false, year: 2026)
        let match = try #require(MetadataServices.unique(results, title: "海岛日记", year: 2026))
        #expect(MetadataServices.unique(results, title: "海岛日记", year: 2010) == nil)
        let detail = try await api.detail(match)
        #expect(detail.category == .documentary)
        #expect(detail.posters.first?.host == "image.tmdb.org")
        #expect(detail.stills.first?.lastPathComponent == "back.jpg")
        let actor = try #require(detail.cast.first)
        let person = try await api.biography(actor)
        #expect(person.biography == "演员简介")
        let requests = await mock.requests
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.url?.host == "api.themoviedb.org" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer only-tmdb" })
    }

    @Test func sourceOptInAndDetailValidation() async throws {
        let row: JSON = ["provider":"Studio", "id":"T1", "number":"EX-01", "title":"海岛日记"]
        var wrong = row
        wrong["number"] = "EX-02"
        let mock = Fixture(replies: [HTTPReply(["data":[row]]),HTTPReply(["data":wrong])])
        var keys = ServiceKeys(metaTube: "https://catalog.example.org", metaTubeToken: "catalog-only")
        var api = MetadataServices(keys: keys, language: "zh-CN", http: mock)
        await #expect(throws: PikError.unavailable) { try await api.search("EX-01", using: .metaTube) }
        #expect(await mock.requests.isEmpty)
        keys.adultEnabled = true
        api = MetadataServices(keys: keys, language: "zh-CN", http: mock)
        let values = try await api.search("EX-01", using: .metaTube)
        let found = try #require(values.first)
        await #expect(throws: PikError.malformed) { try await api.detail(found) }
        let requests = await mock.requests
        #expect(requests.last?.url?.path == "/v1/movies/Studio/T1")
    }
}

extension MetadataTests {
    @Test func packagedTMDBTakesPrecedenceAndIsNeverSynced() async throws {
        let key = String(repeating: "a", count: 32)
        let server = Fixture(replies: [HTTPReply([:]), HTTPReply([:]), HTTPReply([:])])
        var credentials = ServiceKeys()
        func configured(_ keys: ServiceKeys) -> MetadataServices {
            MetadataServices(keys: keys, language: "zh-CN", http: server, appTMDB: "build-test-token")
        }
        var api = configured(credentials)
        #expect(api.available(.tmdb))
        #expect(!api.allows(.tmdb, for: .restricted))
        #expect(try SyncContent(state: AccountState(), keys: api.keys).export(.services).empty)
        _ = try await api.tmdb("configuration")
        credentials.tmdb = key
        api = configured(credentials)
        _ = try await api.tmdb("configuration")
        let backup = try SyncContent(state: AccountState(), keys: api.keys).export(.services)
        #expect(backup.records["connections"]?["tmdb"].text == key)
        #expect(backup.records["connections"]?["tmdbEnabled"] == .null)
        let sourceBuild = MetadataServices(keys: credentials, language: "zh-CN", http: server, appTMDB: "")
        _ = try await sourceBuild.tmdb("configuration")
        credentials.tmdbEnabled = false
        api = configured(credentials)
        #expect(!api.available(.tmdb))
        await #expect(throws: PikError.unavailable) { try await api.tmdb("configuration") }
        let requests = await server.requests
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.url?.host == "api.themoviedb.org" })
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer build-test-token")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer build-test-token")
        #expect(requests[1].param("api_key") == nil)
        #expect(requests[2].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[2].param("api_key") == key)
        let saved = try JSON.wrap(api.keys)
        let restored = try JSON.object(saved.members.filter { $0.key != "tmdbEnabled" }).unpack(ServiceKeys.self)
        #expect(restored.tmdbEnabled == nil)
        #expect(MetadataServices(keys: restored, language: "en", appTMDB: "").available(.tmdb))
        #expect(!MetadataServices(keys: ServiceKeys(), language: "en", appTMDB: "").available(.tmdb))
    }
}
