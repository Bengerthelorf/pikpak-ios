#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HTTPReply: Sendable {
    let data: Data
    let status: Int
    var headers: [String: String] = [:]

    var succeeded: Bool { (200..<300).contains(status) }
    func header(_ key: String) -> String? { headers.first { $0.key.lowercased() == key.lowercased() }?.value }
    var json: JSON { (try? JSON(data: data)) ?? .null }

    func checkedJSON() throws -> JSON {
        if succeeded && data.isEmpty { return [:] }
        let value = json
        let errorCode = value["error_code"].text
        let reason = value["error"].text
        guard succeeded, reason.isEmpty, errorCode.isEmpty || errorCode == "0" else {
            // Do not include raw replies, signed URLs, credentials or user text in alerts.
            let safe = reason.isIdentifier && reason.count <= 64 ? reason : ""
            if status == 401 { throw PikError.signedOut }
            if status == 403 && safe.isEmpty { throw PikError.denied }
            throw PikError.service(status, safe)
        }
        guard value != .null else { throw PikError.malformed }
        return value
    }
}

protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, limit: Int) async throws -> HTTPReply
    func isolated(_ request: URLRequest, limit: Int) async throws -> HTTPReply
}

extension HTTPTransport {
    func isolated(_ request: URLRequest, limit: Int) async throws -> HTTPReply {
        try await send(request, limit: limit)
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = RejectRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// No ambient cookies, bearer tokens in caches, or credentials following redirects.
final class HTTPClient: NSObject, URLSessionTaskDelegate, HTTPTransport, @unchecked Sendable {
    static let shared = HTTPClient()
    private let session: URLSession
    override init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 600
        session = URLSession(configuration: config)
        super.init()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let original = task.originalRequest
        let canRedirect = original?.httpMethod == "GET" && original?.value(forHTTPHeaderField: "Authorization") == nil
            && original?.value(forHTTPHeaderField: "X-Device-Id") == nil && request.url?.absoluteString.asHTTPS != nil
        completionHandler(canRedirect ? request : nil)
    }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPReply {
        try await fetch(request, limit: limit, delegate: self)
    }

    func isolated(_ request: URLRequest, limit: Int) async throws -> HTTPReply {
        try await fetch(request, limit: limit, delegate: RejectRedirects.shared)
    }

    private func fetch(_ request: URLRequest, limit: Int, delegate: any URLSessionTaskDelegate) async throws -> HTTPReply {
        guard request.url?.absoluteString.asHTTPS != nil, limit > 0 else { throw PikError.invalidInput }
        try Task.checkCancellation()
        #if os(Linux)
        let (data, response) = try await session.data(for: request, delegate: delegate)
        #else
        let (stream, response) = try await session.bytes(for: request, delegate: delegate)
        guard response.expectedContentLength <= Int64(limit) else { stream.task.cancel(); throw PikError.oversized }
        var data = Data()
        data.reserveCapacity(min(max(0, Int(response.expectedContentLength)), limit))
        for try await byte in stream {
            guard data.count < limit else { stream.task.cancel(); throw PikError.oversized }
            data.append(byte)
        }
        #endif
        guard data.count <= limit else { throw PikError.oversized }
        guard let http = response as? HTTPURLResponse else { throw PikError.malformed }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields { headers[String(describing: key)] = String(describing: value) }
        return HTTPReply(data: data, status: http.statusCode, headers: headers)
    }
}

enum DriveEndpoint {
    static let url = URL(string: "https://api-drive.mypikpak.com")!
    static let version = "1.53.2"
    static let package = "com.pikcloud.pikpak"
    static let agent = "ANDROID-\(package)/\(version)"
}

extension URLRequest {
    mutating func authorizeDrive(device: String, verification: String, access: String) {
        setValue(DriveEndpoint.agent, forHTTPHeaderField: "User-Agent")
        setValue(device, forHTTPHeaderField: "X-Device-Id")
        setValue(verification, forHTTPHeaderField: "X-Captcha-Token")
        setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
    }

    init(https url: URL, method: String = "GET", query: [(String, String)] = [], json: JSON? = nil) throws {
        guard let safeURL = url.absoluteString.asHTTPS,
              var parts = URLComponents(url: safeURL, resolvingAgainstBaseURL: false)
        else { throw PikError.invalidInput }
        if !query.isEmpty {
            parts.queryItems = (parts.queryItems ?? []) + query.map { URLQueryItem(name: $0.0, value: $0.1) }
            // PHP/form-style parsers would otherwise turn '+' in offsets and cursors into spaces.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let result = parts.url else { throw PikError.invalidInput }
        self.init(url: result)
        httpMethod = method
        if let json {
            httpBody = try json.encoded()
            setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        setValue("application/json", forHTTPHeaderField: "Accept")
    }
}
#endif
