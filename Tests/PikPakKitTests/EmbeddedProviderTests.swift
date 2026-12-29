import Foundation
import Testing
@testable import PikPakKit

struct EmbeddedProviderTests {
    @Test func optInIsPerDevice() async throws {
        #expect(Set(LocalSource.movies.map(\.id)).count == 31)
        var keys = ServiceKeys()
        let source = try #require(LocalSource.movies.first)
        #expect(!EmbeddedProviders(keys: keys).available)
        keys.enabledRules.insert(source.consentKey)
        #expect(!EmbeddedProviders(keys: keys).available)
        keys.adultEnabled = true
        let api = EmbeddedProviders(keys: keys)
        #expect(api.available == EmbeddedProviders.linked)
        await #expect(throws: PikError.denied) { try await api.detail("nonexistent", key: "01") }
        #expect(try await api.portrait(Person(id: "tmdb-99", name: "Example")) == nil)
        let exported = try SyncContent(state: AccountState(), keys: keys).export(.services)
        #expect(!String(describing: exported.records).contains(source.consentKey))
    }

    @Test func restrictImagesAndValidateCatalogResponses() throws {
        let source = try #require(LocalSource.movies.first { $0.id == "FANZA" })
        let row: JSON = [
            "provider": "FANZA", "title": "Fixture", "number": "Example-4", "id": "004",
            "release_date": "2020-12-06", "actors": ["First", "First", "Second"],
            "cover_url": "https://pics.dmm.co.jp/fake.jpg",
            "thumb_url": "https://pics.dmm.co.jp.example.com/secret.jpg",
            "preview_images": ["http://www.dmm.co.jp/fake.jpg", "https://www.dmm.co.jp:444/a", "https://127.0.0.1/",
                               "https://www.dmm.co.jp/s.jpg", "https://user@www.dmm.co.jp/pic.jpg"]
        ]
        let record = try #require(source.decode(row))
        #expect(record.posters.map(\.absoluteString) == ["https://pics.dmm.co.jp/fake.jpg"])
        #expect(record.stills.map(\.absoluteString) == ["https://www.dmm.co.jp/s.jpg"])
        #expect(record.year == 2020)
        #expect(record.cast.count == 2)
        #expect(record.category == .restricted)
        #expect(LocalSource.movies.first?.decode(row) == nil)
        #expect(LocalSource.portraits.image(URL(string: "https://raw.githubusercontent.com/other/pics/a.jpg")!) == nil)
    }

    @Test func restoreDoesNotGrantArtworkPermission() throws {
        let source = try #require(LocalSource.movies.first { $0.id == "FANZA" })
        let artwork = URL(string: "https://pics.dmm.co.jp/fake.jpg")!
        let entry = Metadata(provider: .embedded, key: "FANZA/01", title: "Film", category: .restricted,
                             posters: [artwork], stills: [URL(string: "https://unrelated.example/s.png")!])
        var prefs = CatalogPreferences()
        prefs.metadata[entry.id] = entry
        prefs.corrections["A"] = LibraryBinding(match: entry.id, poster: artwork)
        var keys = ServiceKeys()
        let blocked = MetadataServices(keys: keys, language: "en-US").display(prefs)
        #expect(blocked.metadata[entry.id]?.posters == [])
        #expect(blocked.corrections["A"]?.poster == nil)
        keys.adultEnabled = true
        keys.enabledRules.insert(source.consentKey)
        let allowed = MetadataServices(keys: keys, language: "en-US").display(prefs)
        #expect(allowed.metadata[entry.id]?.posters == [artwork])
        #expect(allowed.corrections["A"]?.poster == artwork)
        #expect(allowed.metadata[entry.id]?.stills == [])
        #expect(prefs.metadata[entry.id]?.stills.count == 1)
    }

    #if canImport(CMetaTube)
    @Test func swiftAndGoRegistriesAgree() async throws {
        let names = try await EmbeddedProviders.registry()
        #expect(names.count == 32)
        for entry in LocalSource.movies { #expect(names[entry.id] == entry.host) }
        #expect(names["Gfriends"] == "github.com")
    }
    #endif
}
