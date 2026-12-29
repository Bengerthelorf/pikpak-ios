import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PikPakKit

extension HTTPReply {
    init(_ value: JSON, status: Int = 200) {
        self.init(data: Data(value.serialized.utf8), status: status)
    }
}

actor Fixture: HTTPTransport {
    typealias Handler = @Sendable (URLRequest, Int) async throws -> HTTPReply
    private let respond: Handler
    private(set) var requests: [URLRequest] = []

    init(_ handler: @escaping Handler) { respond = handler }

    init(replies: [HTTPReply]) {
        respond = { _, i in
            guard i < replies.count else { throw URLError(.badServerResponse) }
            return replies[i]
        }
    }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPReply {
        let number = requests.count
        requests.append(request)
        let result = try await respond(request, number)
        if result.data.count > limit { throw PikError.oversized }
        return result
    }
}

extension URLRequest {
    var body: JSON { (try? JSON(data: httpBody ?? Data())) ?? .null }
    func param(_ key: String) -> String? {
        guard let url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == key }?.value
    }
}

func sampleSession(_ subject: String = "alice", expired: Bool = false) -> Session {
    Session(username: "person@example.org", deviceID: "test-device", subject: subject,
            access: "old", refresh: "refresh-me", expires: expired ? .distantPast : .distantFuture,
            verification: "verified", verificationExpires: .distantFuture)
}

func fixtureClient(_ replies: [HTTPReply]) -> (PikPakClient, Fixture) {
    let server = Fixture(replies: replies)
    return (PikPakClient(session: sampleSession(), http: server), server)
}
