import Foundation
import Testing
@testable import PikPakKit

struct SessionTests {
    @Test func credentialsStayAtAuthHost() async throws {
        let server = Fixture(replies: [
            HTTPReply(["captcha_token": "initial", "expires_in": 3600]),
            HTTPReply(["sub": "user", "access_token": "access", "refresh_token": "renew", "expires_in": 3600]),
            HTTPReply(["files": []]),
        ])
        let login = try await SignIn.login(username: " test@example.org ", password: "testPassword", http: server)
        let client = PikPakClient(session: login, http: server)
        _ = try await client.api("drive/v1/files")
        let requests = await server.requests
        #expect(requests.count == 3)
        #expect(requests[0].url?.host == "user.mypikpak.com")
        #expect(requests[0].body["password"] == .null)
        #expect(requests[1].body["password"].text == "testPassword")
        #expect(requests[1].body["captcha_token"].text == "initial")
        #expect(requests[2].url?.host == "api-drive.mypikpak.com")
        #expect(requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer access")
        #expect(requests[2].httpBody == nil)
        let stored = try JSONEncoder().encode(login)
        #expect(!String(decoding: stored, as: UTF8.self).contains("testPassword"))
    }

    @Test func challengeIsInteractive() async throws {
        let url = try #require(URL(string: "https://user.mypikpak.com/check"))
        let server = Fixture(replies: [HTTPReply(["url": JSON(url.absoluteString)])])
        do {
            _ = try await SignIn.login(username: "test", password: "test", http: server)
            Issue.record("Challenge was not presented")
        } catch PikError.verify(let destination, let expected) {
            #expect(url == destination)
            let state = try #require(expected)
            let redirect = try #require(await server.requests.first?.body["redirect_uri"].text)
            #expect(redirect == ServiceChallenge.scheme + "://xbase.cloud/callback?state=" + state)
            #expect(await server.requests.count == 1)
        }
    }

    @Test func authenticationBindsTheCallbackToOneRequestAndOneValue() throws {
        let request = ServiceChallenge()
        let other = ServiceChallenge()
        let callback = try #require(URL(string: request.redirect + "&captcha_token=signed%2Bvalue%3D"))
        #expect(try ServiceChallenge.response(callback, expected: request.state) == "signed+value=")
        #expect(throws: PikError.denied) { try ServiceChallenge.response(callback, expected: other.state) }
        for value in [
            request.redirect,
            request.redirect + "&captcha_token=one&captcha_token=two",
            request.redirect + "&captcha_token=one&state=two",
            request.redirect + "&captcha_token=%0A",
            request.redirect + "&captcha_token=abc&error=denied",
            "xlaccsdk01://xbase.cloud/callback?captcha_token=value",
            "xlaccsdk01://user@xbase.cloud/callback?state=" + request.state + "&captcha_token=one",
            "xlaccsdk01://xbase.cloud.different.example/callback?captcha_token=value",
            "https://xbase.cloud/callback?captcha_token=value"
        ] {
            let url = try #require(URL(string: value))
            #expect(throws: PikError.denied) { try ServiceChallenge.response(url, expected: request.state) }
        }
    }

    @Test func challengeHostsDisallowCredentialsAndForeignOrigins() throws {
        let good = try #require(URL(string: "https://user.mypikpak.com:443/check"))
        #expect(ServiceChallenge.allows(good))
        for url in ["http://mypikpak.com/", "https://badmypikpak.com/", "https://user@user.mypikpak.com/",
                    "https://mypikpak.com:8443/", "https://mypikpak.com.example.org/"] {
            let candidate = try #require(URL(string: url))
            #expect(!ServiceChallenge.allows(candidate))
        }
    }

    @Test func concurrentExpiryUsesOneRenewal() async throws {
        let server = Fixture { request, _ in
            if request.url?.path == "/v1/auth/token" {
                try await Task.sleep(for: .milliseconds(20))
                return HTTPReply(["access_token": "fresh", "expires_in": 3600, "sub": "alice"])
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
            return HTTPReply(["files": []])
        }
        let client = PikPakClient(session: sampleSession(expired: true), http: server)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { _ = try await client.api("drive/v1/files") } }
            try await group.waitForAll()
        }
        #expect(await server.requests.count == 21)
    }

    @Test func invalidationDropsLaterResults() async throws {
        let server = Fixture { _, _ in
            try await Task.sleep(for: .milliseconds(30))
            return HTTPReply(["files": [["id": "old"]]])
        }
        let client = PikPakClient(session: sampleSession(), http: server)
        let request = Task { try await client.api("drive/v1/files") }
        while await server.requests.isEmpty { await Task.yield() }
        await client.invalidate()
        await #expect(throws: PikError.ownerChanged) { try await request.value }
        await #expect(throws: PikError.ownerChanged) { try await client.api("drive/v1/about") }
        #expect(await server.requests.count == 1)
    }

    @Test func rejectsRotatedIdentity() async throws {
        let server = Fixture(replies: [HTTPReply(["access_token": "fresh", "expires_in": 3600, "sub": "bob"])])
        let client = PikPakClient(session: sampleSession(expired: true), http: server)
        await #expect(throws: PikError.ownerChanged) { try await client.api("drive/v1/files") }
        #expect(await server.requests.count == 1)
    }

    @Test func authorizationRetriesOnce() async throws {
        let (client, server) = fixtureClient([
            HTTPReply([:], status: 401), HTTPReply(["access_token": "renewed", "expires_in": 3600]),
            HTTPReply([:], status: 401),
        ])
        await #expect(throws: PikError.signedOut) { try await client.api("drive/v1/about") }
        let requests = await server.requests
        #expect(requests.count == 3)
        #expect(requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer renewed")
    }

    @Test func ambiguousMutationsAreNotReplayed() async throws {
        let server = Fixture { _, _ in throw URLError(.timedOut) }
        let client = PikPakClient(session: sampleSession(), http: server)
        await #expect(throws: PikError.pending) { try await client.api("drive/v1/files", "POST") }
        #expect(await server.requests.count == 1)
    }

    @Test func detectsCursorCyclesAndPreservesPlus() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["files": [], "next_page_token": "a+b"]),
            HTTPReply(["files": [], "next_page_token": "c"]),
            HTTPReply(["files": [], "next_page_token": "a+b"]),
        ])
        await #expect(throws: PikError.repeatedPage) {
            try await client.pages("drive/v1/files", key: "files", query: [])
        }
        let requests = await server.requests
        #expect(requests[1].url?.absoluteString.contains("a%2Bb") == true)
    }
}
