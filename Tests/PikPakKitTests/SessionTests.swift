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

private actor AccountRecoveryProbe {
    private(set) var attempts = 0

    func recovered(_ old: Session) async throws -> Session {
        attempts += 1
        try await Task.sleep(for: .milliseconds(25))
        var new = old
        new.access = "reauthenticated"
        new.refresh = "next-token"
        new.expires = Date().addingTimeInterval(3600)
        return new
    }
}

extension SessionTests {
    @Test func concurrentExpirySharesOneSavedLogin() async throws {
        let probe = AccountRecoveryProbe()
        let http = Fixture { request, _ in
            if request.url?.path == "/v1/auth/token" { return HTTPReply([:], status: 401) }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer reauthenticated")
            #expect(request.body["password"] == .null)
            return HTTPReply(["files": []])
        }
        let client = PikPakClient(session: sampleSession(expired: true), http: http, recover: {
            try await probe.recovered($0)
        }, persist: { value in
            #expect(value.refresh == "next-token")
            #expect(value.subject == "alice")
        })
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            for _ in 0..<12 { tasks.addTask { _ = try await client.api("drive/v1/files") } }
            try await tasks.waitForAll()
        }
        #expect(await probe.attempts == 1)
        #expect(await http.requests.count == 13)
    }

    @Test func temporaryNetworkFailuresNeverUseStoredPasswords() async throws {
        let server = Fixture { _, _ in throw URLError(.timedOut) }
        let client = PikPakClient(session: sampleSession(expired: true), http: server, recover: { _ in
            Issue.record("A transient failure cannot initiate password sign-in")
            throw PikError.denied
        })
        await #expect(throws: URLError.self) { try await client.api("drive/v1/about") }
        #expect(await server.requests.count == 1)
    }

    @Test func rejectedRefreshAndRepeated401CannotLoop() async throws {
        let probe = AccountRecoveryProbe()
        let server = Fixture { _, _ in HTTPReply([:], status: 401) }
        let client = PikPakClient(session: sampleSession(), http: server, recover: {
            try await probe.recovered($0)
        })
        await #expect(throws: PikError.signedOut) { try await client.api("drive/v1/files") }
        #expect(await probe.attempts == 1)
        #expect(await server.requests.count == 3)
        try await client.retryLogin()
        #expect(await probe.attempts == 2)
    }

    @Test func newTokenRejectedThenSavedLoginSucceeds() async throws {
        let http = Fixture(replies: [HTTPReply([:], status: 401),
            HTTPReply(["access_token":"refreshed","expires_in":3600]),
            HTTPReply([:], status: 401), HTTPReply(["files":[]])])
        let probe = AccountRecoveryProbe()
        let client = PikPakClient(session: sampleSession(), http: http, recover: {
            try await probe.recovered($0)
        })
        _ = try await client.api("drive/v1/files")
        #expect(await probe.attempts == 1)
        #expect(await http.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer reauthenticated")
    }

    @Test func recoveryNeverAdoptsAnotherAccountOrASignedOutClient() async throws {
        let client = PikPakClient(session: sampleSession(), recover: { _ in sampleSession("bob") },
                                  persist: { _ in Issue.record("Saved a different identity") })
        await #expect(throws: PikError.ownerChanged) { try await client.retryLogin() }
        let probe = AccountRecoveryProbe()
        let old = PikPakClient(session: sampleSession(), recover: { try await probe.recovered($0) },
                               persist: { _ in Issue.record("Saved a removed account") })
        let task = Task { try await old.retryLogin() }
        while await probe.attempts == 0 { await Task.yield() }
        await old.invalidate()
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: PikError.ownerChanged) { try await old.retryLogin() }
    }
}

extension SessionTests {
    @Test func provider401DoesNotAskForPikPakLogin() async throws {
        let server = Fixture(replies: [HTTPReply([:], status: 401), HTTPReply([:], status: 401)])
        let services = MetadataServices(keys: ServiceKeys(), language: "en", http: server, appTMDB: "example")
        let comments = try CommentService(keys: ServiceKeys(appID: "example", appSecret: "example"), http: server)
        await #expect(throws: PikError.service(401, "")) { try await services.tmdb("configuration") }
        await #expect(throws: PikError.service(401, "")) { try await comments.search("sample") }
    }
}
