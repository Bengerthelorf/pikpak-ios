import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PikPakKit

/// Closed URLProtocol harness. No socket or production account is used.
private final class RangeServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "fixture.invalid", request.httpMethod == "GET",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "X-Device-Id") == nil,
              request.value(forHTTPHeaderField: "Range") == "bytes=0-3",
              request.value(forHTTPHeaderField: "If-Range") == "\"test\"" else {
            client?.urlProtocol(self, didFailWithError: PikError.credentials)
            return
        }
        if url.lastPathComponent == "wait" { return }
        let headers = ["Content-Range": "bytes 0-3/8", "ETag": "\"test\"", "Set-Cookie": "ignore=true"]
        let response = HTTPURLResponse(url: url, statusCode: url.lastPathComponent == "whole" ? 200 : 206,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([1, 2]))
        client?.urlProtocol(self, didLoad: Data([3, 4]))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

struct RangeTransportTests {
    private func client() -> RangeTransport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RangeServer.self]
        return RangeTransport(configuration: config)
    }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://fixture.invalid/" + path)!)
        request.setValue("bytes=0-3", forHTTPHeaderField: "Range")
        request.setValue("\"test\"", forHTTPHeaderField: "If-Range")
        request.setValue("not-a-credential", forHTTPHeaderField: "Authorization")
        request.setValue("device", forHTTPHeaderField: "X-Device-Id")
        return request
    }

    @Test func chunksAreBoundedAndCarryOnlyRangeHeaders() async throws {
        let transport = client()
        let result = try await transport.send(request("ok"), limit: 4)
        #expect(result.status == 206 && result.data == Data([1, 2, 3, 4]))
        #expect(result.header("ETag") == "\"test\"")
        #expect(result.header("Set-Cookie") == nil)
        await #expect(throws: PikError.self) { try await transport.send(request("whole"), limit: 4) }
        await #expect(throws: PikError.self) { try await transport.send(request("overflow"), limit: 3) }
        var noRange = request("no-range")
        noRange.setValue(nil, forHTTPHeaderField: "Range")
        await #expect(throws: PikError.invalidInput) { try await transport.send(noRange, limit: 4) }
    }

    @Test func isolatedPreviewTransportEnforcesItsOwnRequestCap() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RangeServer.self]
        let transport = RangeTransport(configuration: config, maximumRequests: 2)
        _ = try await transport.send(request("ok"), limit: 4)
        _ = try await transport.send(request("ok"), limit: 4)
        await #expect(throws: PikError.oversized) { try await transport.send(request("ok"), limit: 4) }
    }

    @Test func cancelledTasksDoNotConsumeTheNextResponse() async throws {
        let transport = client()
        let blocked = request("wait")
        let reader = Task { try await transport.send(blocked, limit: 4) }
        try await Task.sleep(for: .milliseconds(30))
        reader.cancel()
        await #expect(throws: CancellationError.self) { try await reader.value }
        let ok = try await transport.send(request("ok"), limit: 4)
        #expect(ok.data == Data([1, 2, 3, 4]))
    }
}
