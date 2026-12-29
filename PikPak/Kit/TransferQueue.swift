#if !arch(wasm32)
import Foundation
import Observation

/// At most two active transfers. A job's UUID is also its on-disk identity;
/// signed links and temporary OSS credentials are never put in the journal.
@MainActor @Observable
final class TransferQueue {
    private(set) var jobs: [TransferJob]
    private(set) var scans: [DownloadWalk]
    @ObservationIgnored private var walker: Task<Void, Never>?
    @ObservationIgnored private var scanning: UUID?
    private(set) var stopped = false
    private(set) var playbackPriority = false
    var error: String?
    var rateLimit = 0
    @ObservationIgnored var uploaded: (@MainActor () -> Void)?
    @ObservationIgnored private let client: PikPakClient
    @ObservationIgnored private let files: LocalFiles
    @ObservationIgnored private let downloader: any DownloadProvider
    @ObservationIgnored private var workers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var attempts: [UUID: UUID] = [:]
    @ObservationIgnored private var withdrawn: Set<UUID> = []
    @ObservationIgnored private var lastSample: [UUID: (Date, Int64, TransferStage)] = [:]

    var offline: [TransferJob] { jobs.filter { $0.direction == .download && $0.stage == .complete } }
    var activeCount: Int {
        jobs.filter { $0.stage.active || $0.stage == .queued }.count + scans.filter { !$0.paused }.count
    }

    init(client: PikPakClient, files: LocalFiles, downloader: (any DownloadProvider)? = nil) throws {
        self.client = client
        self.files = files
        self.downloader = downloader ?? RangeDownloader(http: client.http)
        scans = try files.read([DownloadWalk].self, name: "download-folders.json") ?? []
        let saved = try files.read([TransferJob].self, name: "transfers.json") ?? []
        self.jobs = saved.unique(by: \.id).map { job in
            var item = job
            item.speed = 0
            if job.stage.active {
                item.stage = job.direction == .download ? .queued : .paused
                if job.direction == .upload { item.message = L("请先确认云端是否已收到文件。") }
            }
            if job.direction == .download, let url = try? job.offlineURL(files) {
                if FileManager.default.fileExists(atPath: url.path) { item.stage = .complete }
                else if item.stage == .complete { item.stage = .failed; item.message = L("离线文件已移除。") }
            }
            return item
        }
    }

    func localURL(_ job: TransferJob) -> URL? {
        guard job.direction == .download, job.stage == .complete, let url = try? job.offlineURL(files),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func downloaded(_ id: String) -> URL? {
        offline.first { $0.item.id == id }.flatMap(localURL)
    }

    func estimate(_ items: [CloudItem]) -> DownloadEstimate {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: files.staging.path)
        let free = (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        return DownloadEstimate(items: items, jobs: jobs, available: free)
    }

    /// Move only waiting work. Existing uploads, verification and running
    /// transfers keep their slots. Persist the new order across relaunch.
    func prioritize(_ id: UUID) {
        guard !stopped, let i = jobs.firstIndex(where: { $0.id == id && $0.stage == .queued }) else { return }
        let next = jobs.remove(at: i)
        jobs.append(next)
        persist()
        start()
    }

    /// A player hold is deliberately not a user pause. Waiting jobs stay in
    /// their original order in the journal and can be paused explicitly while
    /// held. The next process starts with no playback hold.
    func yieldDownloads(_ enabled: Bool) {
        guard !stopped, playbackPriority != enabled else { return }
        playbackPriority = enabled
        if enabled {
            var changed = false
            for i in jobs.indices where jobs[i].direction == .download &&
                (jobs[i].stage == .preparing || jobs[i].stage == .downloading) {
                let id = jobs[i].id
                attempts[id] = nil
                workers[id]?.cancel()
                jobs[i].stage = .queued
                jobs[i].speed = 0
                changed = true
            }
            if changed { persist() }
        }
        start()
    }

    @discardableResult
    private func add(_ items: [CloudItem], path: [String]) throws -> Int {
        guard !stopped, path.allSatisfy(\.isSafeName) else { throw PikError.unsafeFile }
        var existing = Set(jobs.filter { $0.direction == .download && $0.stage != .failed }.map { DownloadKey($0.item) })
        var new = [TransferJob]()
        for item in items {
            guard !item.folder, item.name.isSafeName, item.id.isIdentifier else { throw PikError.unsafeFile }
            guard existing.insert(DownloadKey(item)).inserted else { continue }
            var file = item
            file.thumbnail = nil
            new.append(TransferJob(direction: .download, item: file, folderPath: path, total: file.bytes ?? 0))
        }
        guard !new.isEmpty else { return 0 }
        jobs.insert(contentsOf: new.reversed(), at: 0)
        do { try save() } catch { jobs.removeFirst(new.count); throw error }
        return new.count
    }

    func enqueueDownload(_ item: CloudItem, path: [String] = []) throws {
        guard try add([item], path: path) > 0 else { throw PikError.duplicate }
        start()
    }

    func downloadTree(_ items: [CloudItem]) async throws {
        guard !stopped else { throw PikError.ownerChanged }
        let pending = try items.filter(\.folder).unique(by: \.id).map(DownloadWalk.init)
        let count = try add(items.filter { !$0.folder }, path: [])
        defer { start() }
        if pending.isEmpty && count == 0 { throw PikError.duplicate }
        if !pending.isEmpty {
            let updated = scans + pending
            try files.save(updated, name: "download-folders.json")
            scans = updated
        }
    }

    private func nextFolder() {
        guard walker == nil, !stopped, let id = scans.first(where: { !$0.paused })?.id else { return }
        scanning = id
        walker = Task {
            defer { walker = nil; scanning = nil; nextFolder() }
            do {
                while var scan = scans.first(where: { $0.id == id }), !scan.paused, !stopped {
                    try Task.checkCancellation()
                    if let next = scan.remaining.last {
                        let children = try await client.files(.folder(next.id))
                        try Task.checkCancellation()
                        guard !stopped else { return }
                        let items = try scan.visit(next, items: children)
                        scan.added += try add(items, path: next.path)
                        start()
                    }
                    var updated = scans
                    guard let i = updated.firstIndex(where: { $0.id == id }) else { return }
                    if scan.remaining.isEmpty { updated.remove(at: i) }
                    else { updated[i] = scan }
                    try files.save(updated, name: "download-folders.json")
                    scans = updated
                }
            } catch {
                guard !Task.isCancelled, !stopped, let i = scans.firstIndex(where: { $0.id == id }) else { return }
                scans[i].paused = true
                scans[i].failure = error.localizedDescription
                persistWalks()
            }
        }
    }

    func setScan(_ id: UUID, paused: Bool) {
        guard let i = scans.firstIndex(where: { $0.id == id }) else { return }
        scans[i].paused = paused
        scans[i].failure = nil
        if paused && scanning == id { walker?.cancel() }
        persistWalks()
        nextFolder()
    }

    func cancelScan(_ id: UUID) {
        scans.removeAll { $0.id == id }
        if scanning == id { walker?.cancel() }
        persistWalks()
    }

    private func persistWalks() {
        do { try files.save(scans, name: "download-folders.json") }
        catch { self.error = error.localizedDescription }
    }

    func importURLs(_ urls: [URL], parent: String) async throws {
        var folders: [[String]: String] = [[]: parent]
        for url in urls {
            #if os(iOS) || os(macOS)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            #endif
            let inputs = try await Task.detached(priority: .userInitiated) { try InputTree.read(url) }.value
            for input in inputs {
                try Task.checkCancellation()
                guard !stopped else { throw PikError.ownerChanged }
                var path: [String] = []
                var current = parent
                for component in input.directories {
                    path.append(component)
                    if let folder = folders[path] { current = folder }
                    else {
                        let made = try await client.makeFolder(component, in: current)
                        current = made.id
                        folders[path] = current
                    }
                }
                try await enqueueUpload(input.source, name: input.name, parent: current)
            }
        }
    }

    func enqueueUpload(_ source: URL, name: String, parent: String) async throws {
        guard !stopped else { throw PikError.ownerChanged }
        let bytes = try ContentID.length(source)
        let item = CloudItem(id: UUID().uuidString, name: try name.fileName(), parent: parent, bytes: bytes)
        let job = TransferJob(direction: .upload, item: item, total: bytes)
        let stored = job.stageURL(files)
        do {
            try await Task.detached(priority: .userInitiated) { try FileManager.default.copyItem(at: source, to: stored) }.value
            try Task.checkCancellation()
            guard !stopped else { throw PikError.ownerChanged }
            jobs.insert(job, at: 0)
            try save()
        } catch {
            try? FileManager.default.removeItem(at: stored)
            jobs.removeAll { $0.id == job.id }
            throw error
        }
        start()
    }

    func start() {
        guard !stopped else { return }
        nextFolder()
        while workers.count < 2, let index = jobs.lastIndex(where: {
            $0.stage == .queued && workers[$0.id] == nil && (!playbackPriority || $0.direction == .upload)
        }) {
            let job = jobs[index]
            let id = job.id
            let attempt = UUID()
            attempts[id] = attempt
            jobs[index].stage = .preparing
            persist()
            let provider: any DownloadProvider = rateLimit > 0
                ? RangeDownloader(http: client.http, rateLimit: rateLimit) : downloader
            let relay = ProgressRelay { [weak self] stage, bytes, total in
                Task { @MainActor in
                    self?.update(id: id, attempt: attempt, stage: stage, bytes: bytes, total: total)
                }
            }
            workers[id] = Task {
                defer {
                    workers[id] = nil
                    attempts[id] = nil
                    lastSample[id] = nil
                    if withdrawn.remove(id) != nil { cleanup(job) }
                    persist()
                    start()
                }
                do {
                    let staging = job.stageURL(files)
                    if job.direction == .download {
                        try await client.download(job.item, id: id, to: job.offlineURL(files), staging: staging,
                                                  provider: provider, progress: { stage, bytes, total in relay.receive(stage, bytes, total) })
                    } else {
                        let remoteID = try await client.upload(staging, name: job.item.name, parent: job.item.parent, progress: { stage, bytes, total in relay.receive(stage, bytes, total) })
                        if let i = jobs.firstIndex(where: { $0.id == id }) {
                            jobs[i].item = CloudItem(id: remoteID, name: job.item.name, parent: job.item.parent, bytes: job.item.bytes)
                        }
                        try? FileManager.default.removeItem(at: staging)
                        if !stopped { uploaded?() }
                    }
                    guard let row = jobs.firstIndex(where: { $0.id == id }) else { return }
                    jobs[row].stage = .complete
                    jobs[row].message = nil
                    jobs[row].bytes = jobs[row].total
                    jobs[row].speed = 0
                } catch {
                    guard let row = jobs.firstIndex(where: { $0.id == id }), attempts[id] == attempt else { return }
                    jobs[row].stage = Task.isCancelled ? .paused : .failed
                    jobs[row].message = Task.isCancelled ? nil : error.localizedDescription
                    jobs[row].speed = 0
                }
            }
        }
    }

    func pause(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].stage != .complete else { return }
        attempts[id] = nil
        workers[id]?.cancel()
        jobs[i].stage = .paused
        jobs[i].speed = 0
        persist()
    }

    func retry(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), [.paused, .failed].contains(jobs[i].stage) else { return }
        jobs[i].stage = .queued
        jobs[i].message = nil
        persist()
        start()
    }

    func remove(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs.remove(at: i)
        attempts[id] = nil
        if let worker = workers[id] {
            withdrawn.insert(id)
            worker.cancel()
        } else { cleanup(job) }
        Task { await downloader.discard(id: id) }
        persist()
    }

    func stop() {
        stopped = true
        walker?.cancel()
        for id in Array(workers.keys) { pause(id) }
        uploaded = nil
    }

    private func cleanup(_ job: TransferJob) {
        let fm = FileManager.default
        let stage = job.stageURL(files)
        try? fm.removeItem(at: stage)
        try? fm.removeItem(at: stage.appendingPathExtension("identity"))
        if job.direction == .download {
            try? fm.removeItem(at: files.offline.appendingPathComponent(job.id.uuidString))
        }
    }

    private func update(id: UUID, attempt: UUID, stage: TransferStage, bytes: Int64, total: Int64) {
        guard attempts[id] == attempt, let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let now = Date()
        let last = lastSample[id] ?? (now, 0, stage)
        let interval = now.timeIntervalSince(last.0)
        if interval > 0.1, last.2 == stage, bytes >= last.1, [.uploading, .downloading].contains(stage) {
            jobs[i].speed = Double(bytes - last.1) / interval
        } else if last.2 != stage { jobs[i].speed = 0 }
        jobs[i].stage = stage
        jobs[i].bytes = bytes
        jobs[i].total = total
        lastSample[id] = (now, bytes, stage)
    }

    private func save() throws { try files.save(jobs, name: "transfers.json") }
    private func persist() {
        do { try save() } catch { self.error = error.localizedDescription }
    }
}

private final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var previous: TransferStage?
    private var time = Date.distantPast
    private let handler: TransferProgress

    init(_ handler: @escaping TransferProgress) { self.handler = handler }
    func receive(_ stage: TransferStage, _ bytes: Int64, _ total: Int64) {
        lock.withLock {
            let now = Date()
            if stage != previous || now.timeIntervalSince(time) >= 0.3 || bytes == total {
                time = now
                previous = stage
                handler(stage, bytes, total)
            }
        }
    }
}
#endif
