#if os(iOS)
import UIKit
import Combine
@preconcurrency import UserNotifications

@MainActor
final class AppDelegate: NSObject, ObservableObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let accounts = Accounts()
    @Published var notificationRoute: URL?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        #if DEBUG
        if NativeSample.launch != nil { return true }
        #endif
        UNUserNotificationCenter.current().delegate = self
        ScheduledWork.register(accounts: accounts)
        QuickActionScene.register(application, delegate: self)
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let route = response.notification.request.content.userInfo["destination"] as? String
        Task { @MainActor [weak self] in
            if let route, ["transfers", "updates"].contains(route) {
                self?.notificationRoute = URL(string: AppGroup.scheme + "://" + route)
            }
            completionHandler()
        }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        #if DEBUG
        if NativeSample.launch != nil { completionHandler(); return }
        #endif
        guard identifier == BackgroundDownloads.identifier else { completionHandler(); return }
        BackgroundDownloads.shared.reconnect(completionHandler)
    }
}

/// A single background session survives process termination. The OS returns
/// a temporary file that is valid only for the duration of the delegate call.
/// Stage it synchronously, then let the owning account check length and GCID
/// before moving it into its private offline directory.
final class BackgroundDownloads: NSObject, DownloadProvider, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundDownloads()
    static let identifier = (Bundle.main.bundleIdentifier ?? "com.snaix.pikpak.ios") + ".downloads"
    private let serial = DispatchQueue(label: identifier)
    private var session: URLSession!
    private var consumers = [String: Consumer]()
    private var wake: (() -> Void)?
    private var discarded = Set<Int>()
    private let root: URL

    private struct Consumer {
        let task: URLSessionDownloadTask
        let request: DownloadRequest
        let progress: TransferProgress
        let continuation: CheckedContinuation<Void, Error>
    }

    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func cancel() { lock.withLock { value = true } }
        var cancelled: Bool { lock.withLock { value } }
    }

    private override init() {
        root = URL.applicationSupportDirectory.appendingPathComponent("BackgroundTransfers", isDirectory: true)
        super.init()
        var url = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ])
        var attrs = URLResourceValues()
        attrs.isExcludedFromBackup = true
        try? url.setResourceValues(attrs)
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForResource = 7 * 86400
        let delegate = OperationQueue()
        delegate.maxConcurrentOperationCount = 1
        delegate.underlyingQueue = serial
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegate)
    }

    func reconnect(_ completion: @escaping () -> Void) {
        serial.async {
            self.wake = completion
            self.session.getAllTasks { _ in }
        }
    }

    private func key(_ request: DownloadRequest) -> String {
        let signature = [request.fileID, String(request.length ?? -1), request.hash ?? ""].joined(separator: "\n")
        return request.id.uuidString + "." + Digest.sha256(Data(signature.utf8)).hex
    }

    private func valid(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && parts[1].count == 64 &&
            parts[1].allSatisfy(\.isHexDigit)
    }
    private func file(_ key: String) -> URL { root.appendingPathComponent(key + ".download") }
    private func resumeFile(_ key: String) -> URL { root.appendingPathComponent(key + ".resume") }

    private func tasks() async -> [URLSessionTask] {
        await withCheckedContinuation { next in
            session.getAllTasks { list in next.resume(returning: list) }
        }
    }

    func retrieve(_ request: DownloadRequest, progress: @escaping TransferProgress) async throws {
        let key = key(request)
        let taskList = await tasks()
        let flag = StopFlag()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                serial.async { [self] in
                    guard !flag.cancelled else { continuation.resume(throwing: CancellationError()); return }
                    guard consumers[key] == nil else { continuation.resume(throwing: PikError.duplicate); return }
                    if FileManager.default.fileExists(atPath: file(key).path) {
                        do { try handOff(key, request: request); continuation.resume() }
                        catch { continuation.resume(throwing: error) }
                        return
                    }
                    let task: URLSessionDownloadTask
                    if let active = taskList.compactMap({ $0 as? URLSessionDownloadTask }).first(where: {
                        $0.taskDescription == key && ($0.state == .running || $0.state == .suspended)
                    }) {
                        task = active
                    } else if let saved = try? Data(contentsOf: resumeFile(key)) {
                        try? FileManager.default.removeItem(at: resumeFile(key))
                        task = session.downloadTask(withResumeData: saved)
                    } else {
                        task = session.downloadTask(with: request.url)
                    }
                    task.taskDescription = key
                    consumers[key] = Consumer(task: task, request: request, progress: progress, continuation: continuation)
                    progress(.downloading, max(0, task.countOfBytesReceived), request.length ?? 0)
                    task.resume()
                }
            }
        } onCancel: {
            flag.cancel()
            self.serial.async { self.pause(key) }
        }
    }

    private func pause(_ key: String) {
        guard let consumer = consumers.removeValue(forKey: key) else { return }
        let taskID = consumer.task.taskIdentifier
        consumer.task.cancel { data in
            self.serial.async {
                let removed = self.discarded.remove(taskID) != nil
                if !removed, let data, self.consumers[key] == nil {
                    try? data.write(to: self.resumeFile(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
                consumer.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func discard(id: UUID) async {
        let tasks = await self.tasks()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            serial.async { [self] in
                let prefix = id.uuidString + "."
                for task in tasks where task.taskDescription?.hasPrefix(prefix) == true {
                    discarded.insert(task.taskIdentifier)
                    task.cancel()
                }
                let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                for item in items ?? [] where item.lastPathComponent.hasPrefix(prefix) {
                    try? FileManager.default.removeItem(at: item)
                }
                done.resume()
            }
        }
    }

    private func handOff(_ key: String, request: DownloadRequest) throws {
        let fm = FileManager.default
        let source = file(key)
        if let length = request.length, try ContentID.length(source) != length {
            try? fm.removeItem(at: source)
            throw PikError.damaged
        }
        try? fm.removeItem(at: request.staging)
        try? fm.removeItem(at: request.staging.appendingPathExtension("identity"))
        try? fm.removeItem(at: resumeFile(key))
        try fm.moveItem(at: source, to: request.staging)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription, let consumer = consumers[key],
              consumer.task.taskIdentifier == downloadTask.taskIdentifier else { return }
        if let expected = consumer.request.length, totalBytesWritten > expected {
            consumers.removeValue(forKey: key)
            downloadTask.cancel()
            consumer.continuation.resume(throwing: PikError.damaged)
            return
        }
        consumer.progress(.downloading, totalBytesWritten, consumer.request.length ?? max(0, totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription, valid(key), !discarded.contains(downloadTask.taskIdentifier) else { return }
        if let latest = consumers[key], latest.task.taskIdentifier != downloadTask.taskIdentifier { return }
        let consumer = consumers.removeValue(forKey: key)
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  response.url?.absoluteString.asHTTPS != nil else { throw PikError.malformed }
            guard [200, 206].contains(response.statusCode) else { throw PikError.service(response.statusCode, "") }
            let staged = file(key)
            let fm = FileManager.default
            try? fm.removeItem(at: staged)
            try fm.moveItem(at: location, to: staged)
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: staged.path)
            if let consumer {
                try handOff(key, request: consumer.request)
                consumer.continuation.resume()
            }
        } catch { consumer?.continuation.resume(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let key = task.taskDescription, let error,
              let consumer = consumers[key], consumer.task.taskIdentifier == task.taskIdentifier else { return }
        consumers.removeValue(forKey: key)
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
           !discarded.contains(task.taskIdentifier) {
            try? data.write(to: resumeFile(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        consumer.continuation.resume(throwing: error)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let handler = wake else { return }
        wake = nil
        DispatchQueue.main.async { handler() }
    }
}
#endif
