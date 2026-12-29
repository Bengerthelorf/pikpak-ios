import Foundation
import Testing
@testable import PikPakKit

struct ExternalPlaybackTests {
    private let media = CloudItem(id: "ab", name: "movie.mp4", bytes: 133, hash: "AA")

    @Test func callbackKeepsCDNQueryAsOneOpaqueArgument() throws {
        let url = try #require(URL(string: "https://cdn.example.invalid/a%20b.mp4?k=a+b%2Bv=&x-success=other%3A%2F%2F"))
        for app in [LinkDestination.vlc, .infuse] {
            let result = try app.destination(for: url)
            let parts = try #require(URLComponents(url: result, resolvingAgainstBaseURL: false))
            #expect(parts.host == "x-callback-url")
            #expect(parts.path == (app == .vlc ? "/stream" : "/play"))
            #expect(parts.queryItems == [URLQueryItem(name: "url", value: url.absoluteString)])
            #expect(!result.absoluteString.contains("+") && !result.absoluteString.contains("&"))
        }
        #expect(try LinkDestination.copy.destination(for: url) == url)
    }

    @Test func privateOrUnsafeURIsCannotBecomePlayerLinks() throws {
        for value in ["file:///test.mov", "http://example.org/movie", "https://login:secret@example.org/x",
                      "https://example.org/a#secret", "vlc://sample", "data:text/plain,abc"] {
            let url = try #require(URL(string: value))
            #expect(throws: PikError.invalidInput) { try LinkDestination.vlc.destination(for: url) }
            #expect(throws: PikError.invalidInput) { try LinkDestination.copy.destination(for: url) }
        }
    }

    @Test func copyAndPlaybackRespectIdentityAndAvailableVariants() throws {
        let details = try FileDetails(["id": "ab", "name": "movie.mp4", "size": 133, "hash": "aa", "medias": [
            ["media_name": "4K", "need_more_quota": true, "link": ["url": "https://example.org/premium"]],
            ["is_origin": true, "link": ["url": "https://example.org/original"]],
            ["media_name": "720p", "link": ["url": "https://example.org/low"]]
        ]])
        #expect(try LinkDestination.copy.link(for: media, details: details, quality: 720).path == "/original")
        let chosen = try LinkDestination.infuse.link(for: media, details: details, quality: 2160)
        #expect(chosen.absoluteString.hasSuffix("low"))
        var stale = media
        stale.bytes = 120
        #expect(throws: PikError.stale) { try LinkDestination.copy.link(for: stale, details: details, quality: 720) }
        let quota = try FileDetails(["id": "ab", "name": "movie.mp4", "medias": [
            ["media_name": "720p", "need_more_quota": true, "link": ["url": "https://example.org/limited"]]
        ]])
        #expect(throws: PikError.unavailable) { try LinkDestination.vlc.link(for: media, details: quota, quality: 720) }
    }
}
