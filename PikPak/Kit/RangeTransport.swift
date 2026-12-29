#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Progressive playback receives many large responses. Accumulate native
/// URLSession chunks, with a hard limit even if the server ignores Range or
/// doesn't report a Content-Length. The session never stores cookies or URLs.
final class RangeTransport: HTTPTransport, Sendable {
    static let shared = RangeTransport(configuration: .ephemeral)
    private let session: URLSession
    private let receiver: RangeReceiver

    init(configuration: URLSessionConfiguration, maximumRequests: Int? = nil) {
        receiver = RangeReceiver(maximumRequests: maximumRequests)
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 36
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPReply {
        guard let url = request.url, request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              let clean = RangeReceiver.request(from: request, to: url), (1...2 << 20).contains(limit)
        else { throw PikError.invalidInput }
        try Task.checkCancellation()
        let task = session.dataTask(with: clean)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.start(task: task, limit: limit, continuation: continuation)
            }
        } onCancel: {
            self.receiver.cancel(task)
        }
    }
}

/// Only the synchronous registration and cancellation paths run outside the
/// delegate queue. Complete each continuation exactly once and outside the lock.
private final class RangeReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Pending {
        let limit: Int
        let continuation: CheckedContinuation<HTTPReply, Error>
        var data = Data()
    }
    private let lock = NSLock()
    private var jobs: [Int: Pending] = [:]

    private var remaining: Int?
    init(maximumRequests: Int?) {
        remaining = maximumRequests
        super.init()
    }

    // Called under the job lock. Preview sessions count HTTPS redirects
    // and concurrent range fetches against the same request limit.
    private func reserve() -> Bool {
        guard let remaining else { return true }
        guard remaining > 0 else { return false }
        self.remaining = remaining - 1
        return true
    }

    static func request(from original: URLRequest, to url: URL) -> URLRequest? {
        guard url.absoluteString.asHTTPS != nil, let range = original.value(forHTTPHeaderField: "Range"),
              range.hasPrefix("bytes=") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.httpMethod = "GET"
        request.setValue(range, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(original.value(forHTTPHeaderField: "If-Range"), forHTTPHeaderField: "If-Range")
        return request
    }

    func start(task: URLSessionDataTask, limit: Int, continuation: CheckedContinuation<HTTPReply, Error>) {
        lock.lock()
        if Task.isCancelled {
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        guard reserve() else {
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: PikError.oversized)
            return
        }
        jobs[task.taskIdentifier] = Pending(limit: limit, continuation: continuation)
        lock.unlock()
        task.resume()
    }

    func cancel(_ task: URLSessionTask) {
        let entry = lock.withLock { jobs.removeValue(forKey: task.taskIdentifier) }
        task.cancel()
        entry?.continuation.resume(throwing: CancellationError())
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard lock.withLock({ jobs[task.taskIdentifier] != nil && reserve() }),
              let source = task.originalRequest, let url = request.url else { completionHandler(nil); return }
        completionHandler(Self.request(from: source, to: url))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier
        let maximum = lock.withLock { jobs[id]?.limit }
        guard let maximum, let http = response as? HTTPURLResponse,
              http.statusCode == 206, response.expectedContentLength <= Int64(maximum) else {
            let entry = lock.withLock { jobs.removeValue(forKey: id) }
            completionHandler(.cancel)
            entry?.continuation.resume(throwing: PikError.damaged)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        lock.lock()
        guard let limit = jobs[id]?.limit, let used = jobs[id]?.data.count else { lock.unlock(); return }
        if data.count > limit - used {
            let entry = jobs.removeValue(forKey: id)
            lock.unlock()
            dataTask.cancel()
            entry?.continuation.resume(throwing: PikError.oversized)
            return
        }
        jobs[id]?.data.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let entry = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error { entry.continuation.resume(throwing: error); return }
        guard let response = task.response as? HTTPURLResponse, response.statusCode == 206 else {
            entry.continuation.resume(throwing: PikError.damaged)
            return
        }
        var headers = [String: String]()
        for name in ["Content-Range", "ETag", "Content-Encoding", "Content-Type"] {
            headers[name] = response.value(forHTTPHeaderField: name)
        }
        entry.continuation.resume(returning: HTTPReply(data: entry.data, status: response.statusCode, headers: headers))
    }
}
#endif
