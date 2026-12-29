#if os(iOS)
import SwiftUI
import Combine
import Observation

/// The view graph and all of these services have the same lifetime. No global
/// current client. An outgoing account cannot update the incoming workspace.
@MainActor
final class NativeServices {
    let namespace: String
    let username: String
    let client: PikPakClient
    let repo: DriveRepository
    let disk: LocalFiles
    let transfers: TransferQueue
    private let announcements = TransferAnnouncements()
    private let indexAnnouncements = IndexAnnouncements()
    private var indexObserver: Task<Void, Never>?
    let reporter: ProgressReporter
    let journal: OperationJournal
    let images: ImageStorage
    let streams: StreamCache
    var keys: ServiceKeys
    weak var model: Workspace?
    weak var accounts: Accounts?
    lazy var player = PlayerSession(services: self)
    lazy var backup = SyncManager(services: self)
    lazy var folderBackup = BackupController(services: self)
    lazy var follows = FollowController(services: self)
    lazy var files = FilesBridge(services: self)
    lazy var matches = MatchingService(services: self)
    lazy var warmer = CacheWarmer(services: self)
    var seenImports = Set<UUID>()
    var widgetUpdate: Task<Void, Never>?
    var lastWidgetRefresh = Date.distantPast
    var queuedWidget: URL?
    var catalogReady = false
    private(set) var closed = false
    private let store: AccountWriter
    private var lastSaved: AccountState?
    private var lastSyncSettings: SyncConfiguration?
    private var tasks = [UUID: Task<Void, Never>]()
    private var subscriptions = Set<AnyCancellable>()
    private var started = false
    private var lastCheck = Date.distantPast
    private var visibleActions = [(UUID, String)]()
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    private var reindex: Task<Void, Never>?
    var resolvingURL: URL?

    init(session: Session, accounts: Accounts) throws {
        namespace = session.namespace
        username = session.username
        keys = try Keychain.read(ServiceKeys.self, key: session.serviceKey) ?? ServiceKeys()
        let disk = try LocalFiles(owner: session.owner)
        self.disk = disk
        store = AccountWriter(disk: disk)
        let client = PikPakClient(session: session, recover: { [weak accounts] previous in
            guard let accounts else { throw CancellationError() }
            return try await accounts.recover(previous)
        }, persist: { value in
            try Keychain.write(value, key: value.credentialKey)
        })
        self.client = client
        repo = DriveRepository(client: client, files: disk)
        reporter = ProgressReporter(client: client)
        journal = OperationJournal(client: client, storage: disk)
        transfers = try TransferQueue(client: client, files: disk, downloader: BackgroundDownloads.shared)
        streams = StreamCache(directory: disk.cache.appendingPathComponent("streams", isDirectory: true))
        images = ImageStorage(directory: disk.cache.appendingPathComponent("art", isDirectory: true))
    }

    func attach(_ workspace: Workspace) {
        model = workspace
        indexObserver = Task { [weak self, updates = repo.indexUpdates] in
            var lastUpdate = ContinuousClock.now
            for await count in updates {
                guard let self, !self.closed, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                if let count, count > 0, now - lastUpdate < .milliseconds(250) { continue }
                lastUpdate = now
                self.model?.indexProgress = count
                self.refreshIndexActivity()
                if count == nil && self.transfers.activeCount == 0 && self.player.item == nil {
                    self.endGracePeriod()
                }
            }
        }
        AppBridge.setScope(namespace)
        Task {
            await streams.configure(megabytes: workspace.state.streamMegabytes)
            await images.configure(keys)
            await images.setLimits(workspace.state.previewLimits)
        }
        lastSaved = workspace.snapshot()
        lastSyncSettings = workspace.syncState
        workspace.objectWillChange
            .debounce(for: .milliseconds(450), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.persist() }
            .store(in: &subscriptions)
        transfers.rateLimit = workspace.state.settings.transferLimit
        transfers.uploaded = { [weak self] in self?.didChangeFiles() }
        // A background wake only restores the account. Defer inbox, playback,
        // transfer-queue and matching side effects until a scene is foreground.
        if UIApplication.shared.applicationState != .background { foreground() }
    }

    private func startForegroundServices() {
        guard !started else { return }
        started = true
        observeJobs()
        transfers.start()
        folderBackup.schedule()
        follows.schedule()
        run { services, model in
            if let index = await services.repo.cachedIndex(), model.index == nil {
                model.index = index
                services.rebuildCatalog()
            }
        }
    }

    private func observeJobs() {
        guard let model, !closed else { return }
        withObservationTracking {
            let jobs = transfers.jobs
            if model.playbackPriority != transfers.playbackPriority { model.playbackPriority = transfers.playbackPriority }
            if model.folderScans != transfers.scans { model.folderScans = transfers.scans }
            if model.jobs != jobs { model.jobs = jobs }
            announcements.update(jobs, scans: transfers.scans, preferences: model.state)
            if let message = transfers.error, model.error != message { model.error = message }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeJobs() }
        }
    }

    func saveKeys(_ value: ServiceKeys) throws {
        try Keychain.write(value, key: "providers." + namespace)
        let previous = keys
        keys = value
        matches.browser.retainOnly(Set(matches.api.rules.compactMap(\.site)))
        if !value.adultEnabled {
            model?.state.settings.localLibraryPrivacy = nil
            if model?.state.settings.lastCategory == .restricted { model?.state.settings.lastCategory = nil }
        }
        warmer.cancel()
        Task { await images.configure(value) }
        matches.cancel()
        model?.providerRevision += 1
        if previous.tmdbEnabled != value.tmdbEnabled || previous.tmdb != value.tmdb ||
           previous.adultEnabled != value.adultEnabled || previous.enabledRules != value.enabledRules ||
           previous.metaTube != value.metaTube { rebuildCatalog() }
        publishWidget()
        backup.scheduleIfNeeded()
    }

    func persist() {
        guard let model, !closed else { return }
        let snapshot = model.snapshot()
        if transfers.rateLimit != snapshot.settings.transferLimit { transfers.rateLimit = snapshot.settings.transferLimit }
        if lastSaved?.transferAlerts != snapshot.transferAlerts || lastSaved?.liveTransfers != snapshot.liveTransfers {
            announcements.update(transfers.jobs, scans: transfers.scans, preferences: snapshot)
        }
        if lastSaved?.streamMegabytes != snapshot.streamMegabytes {
            player.preferDirect()
            Task { [streams] in await streams.configure(megabytes: snapshot.streamMegabytes) }
        }
        if lastSaved?.previewLimits != snapshot.previewLimits {
            warmer.cancel()
            Task { await images.setLimits(snapshot.previewLimits) }
        }
        if lastSaved != snapshot {
            let personalChange = lastSaved?.annotations != snapshot.annotations || lastSaved?.settings != snapshot.settings ||
                lastSaved?.library != snapshot.library || lastSaved?.notes != snapshot.notes || lastSaved?.localRules != snapshot.localRules
            lastSaved = snapshot
            Task { [weak self, store] in
                do { try await store.save(snapshot) }
                catch { self?.lastSaved = nil; self?.report(error) }
            }
            follows.prune(roots: Set(snapshot.library.roots.map(\.id)))
            publishWidget()
            if personalChange { backup.scheduleIfNeeded() }
        }
        if lastSyncSettings != model.syncState {
            do {
                try disk.save(model.syncState, name: "sync.json")
                lastSyncSettings = model.syncState
            } catch { report(error) }
        }
    }

    func flush() async throws {
        guard let model, !closed else { throw PikError.ownerChanged }
        try await store.save(model.snapshot())
    }

    func refreshIndexActivity() {
        guard let model, !closed else { return }
        indexAnnouncements.update(processed: model.indexProgress, enabled: model.state.liveIndex != false)
    }

    func foreground() {
        guard !closed, let model else { return }
        startForegroundServices()
        refreshIndexActivity()
        endGracePeriod()
        checkInbox()
        announcements.update(transfers.jobs, scans: transfers.scans, preferences: model.state)
        publishWidget()
        guard lastCheck.timeIntervalSinceNow < -60 else { return }
        lastCheck = .now
        run { services, workspace in
            var info = try await services.client.account()
            if info.name.isEmpty { info.name = services.username }
            workspace.account = info
        }
        if model.state.settings.syncProgress && client.hasSubject {
            run { _, workspace in await workspace.refresh(.recent, silent: true) }
        }
        if model.state.filesDomain != nil || (model.state.settings.autoRefresh && !model.libraryFolders.isEmpty) {
            model.ensureIndex()
        } else { rebuildCatalog() }
        backup.scheduleIfNeeded()
    }

    func background() {
        player.enterBackground()
        persist()
        endGracePeriod()
        guard transfers.activeCount > 0 || player.item != nil || model?.indexProgress != nil else { return }
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "PikPak transfer and position") { [weak self] in
            Task { @MainActor in self?.endGracePeriod() }
        }
    }

    private func endGracePeriod() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    func close() async {
        guard !closed else { return }
        transfers.stop()
        player.stop()
        await streams.close()
        await folderBackup.stop()
        await follows.stop()
        await files.disable()
        persist()
        closed = true
        widgetUpdate?.cancel()
        AppBridge.setScope(nil)
        endGracePeriod()
        reindex?.cancel()
        matches.cancel()
        matches.browser.retainOnly([])
        backup.cancel()
        warmer.cancel()
        subscriptions.removeAll()
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        announcements.close()
        indexObserver?.cancel()
        indexObserver = nil
        indexAnnouncements.close()
        await repo.invalidate()
        await reporter.stop()
        await client.invalidate()
        if let snapshot = lastSaved { try? await store.save(snapshot) }
        model = nil
        accounts = nil
    }

    @discardableResult
    func run(_ title: String? = nil, _ action: @escaping @MainActor (NativeServices, Workspace) async throws -> Void) -> UUID {
        let id = UUID()
        guard !closed, let model else { return id }
        if let title { visibleActions.append((id, title)); model.activity = title }
        tasks[id] = Task { [weak self, weak model] in
            guard let self, let model, !self.closed else { return }
            defer {
                self.tasks[id] = nil
                self.visibleActions.removeAll { $0.0 == id }
                if title != nil { model.activity = self.visibleActions.last?.1 }
            }
            do { try await action(self, model) }
            catch { self.report(error) }
        }
        return id
    }

    func cancelVisible() {
        if let id = visibleActions.last?.0 { tasks[id]?.cancel() }
    }

    func report(_ error: Error) {
        guard !closed, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        if (error as? PikError) == .signedOut {
            model?.loginRequired = true
            return
        }
        if case PikError.verify(let url, let expected) = error, let accounts {
            guard resolvingURL == nil else { return }
            resolvingURL = url
            run { services, workspace in
                defer { services.resolvingURL = nil }
                guard accounts.current?.native === services else { return }
                let answer = try await accounts.resolve(url, expected: expected)
                guard accounts.current?.native === services, !services.closed else { return }
                try await services.client.applyVerification(answer)
                // Ask before retrying any writes. Refreshes are always reads.
                await workspace.refresh(workspace.path.last ?? .folder(.root))
            }
            return
        }
        if model?.error == nil { model?.error = error.localizedDescription }
    }

    func rebuildCatalog() {
        reindex?.cancel()
        guard let model, let index = model.index else { return }
        let prefs = model.snapshot().library
        let api = matches.api
        reindex = Task {
            let worker = Task.detached(priority: .userInitiated) {
                try Catalog.build(index, preferences: api.display(prefs))
            }
            do {
                let catalog = try await withTaskCancellationHandler { try await worker.value }
                    onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard !closed else { return }
                catalogReady = true
                model.catalog = catalog
                if let queuedWidget { self.queuedWidget = nil; handle(queuedWidget) }
                publishWidget()
                if model.state.settings.automaticMatches { matches.automatic() }
            } catch { report(error) }
        }
    }

    func clearStream(_ file: CloudItem) {
        guard let model else { return }
        model.confirmation = Confirmation(title: L("清除播放缓存？"), message: file.name + "\n" + L("云盘文件和离线文件会保留。"),
                                          action: L("清除")) { [weak self] in
            self?.run { services, _ in
                if services.player.item?.id == file.id { services.player.preferDirect() }
                try await services.streams.clear(fileID: file.id)
            }
        }
    }

    func clearCache(directoriesOnly: Bool = false) async throws {
        guard !closed, let model else { throw PikError.ownerChanged }
        matches.cancel()
        reindex?.cancel()
        warmer.cancel()
        if !directoriesOnly {
            player.preferDirect()
            try await streams.clear()
            try await images.clear()
        }
        try await repo.clear(directoriesOnly: directoriesOnly)
        guard !closed else { return }
        model.index = nil
        model.catalog = Catalog()
        model.folders = [:]
        model.starred = []
        model.trash = []
        catalogReady = false
    }

    func updateLibrary() {
        persist()
        if model?.index == nil { model?.ensureIndex() }
        else { rebuildCatalog() }
    }

    func didChangeFiles(also refresh: Set<String> = []) {
        run { services, model in
            await services.repo.invalidate()
            let here = model.path.last ?? .folder(.root)
            if here.listing != nil { await model.refresh(here) }
            else if let parent = model.path.reversed().compactMap(\.folder).first { await model.refresh(.folder(parent)) }
            else { await model.refresh(.folder(.root)) }
            for id in refresh where id != here.folder?.id && model.folders[id] != nil {
                let folder = model.file(id) ?? CloudItem(id: id, name: "", folder: true)
                await model.refresh(.folder(folder), silent: true)
            }
            if model.index != nil || !model.libraryFolders.isEmpty { await model.syncIndex() }
        }
    }

    func perform(_ action: Mutation, files: [CloudItem], retaining: [CloudItem] = []) {
        guard !files.isEmpty else { return }
        run(L("正在更新云盘")) { services, model in
            let ids = files.map(\.id)
            var dirty = Set(files.map(\.parent))
            if let target = action.destination { dirty.insert(target) }
            defer { services.didChangeFiles(also: dirty) }
            switch action {
            case .trash, .restore:
                let record = try DriveRecord(files: files, operation: action == .trash ? .trash : .restore, retaining: retaining)
                try await services.journal.perform(record)
            case .move(let target):
                let record = try DriveRecord(files: files, operation: .move, destination: target)
                try await services.journal.perform(record)
            default:
                try await services.client.mutate(action, ids: ids)
            }
            if let target = action.destination, let folder = model.file(target) {
                model.state.navigation.remember(folder, destination: true)
            }
            if action == .trash || action == .destroy {
                model.forgetFolders(Set(ids))
            }
            if case .star(let on) = action {
                model.starred.removeAll { ids.contains($0.id) }
                if on {
                    model.starred += files.map { item in var copy = item; copy.starred = true; return copy }
                }
            }
            if case .detail(let file) = model.path.last, ids.contains(file.id), action != .star(true), action != .star(false) {
                model.path.removeLast()
            }
        }
    }

    func makeFolder(_ name: String, parent: String) {
        run(L("正在新建文件夹")) { services, _ in
            try await services.client.makeFolder(name, in: parent)
            services.didChangeFiles(also: [parent])
        }
    }

    func download(_ files: [CloudItem]) {
        guard !closed, let model else { return }
        let plan = transfers.estimate(files)
        if plan.insufficient {
            model.error = L("设备储存空间不足，请腾出空间后重试。") + "\n" + plan.description
        } else if plan.needsConfirmation {
            model.confirmation = Confirmation(title: L("下载到离线库？"), message: plan.description,
                                              action: L("下载"), destructive: false) { [weak self] in
                self?.enqueueDownload(files)
            }
        } else { enqueueDownload(files) }
    }

    private func enqueueDownload(_ files: [CloudItem]) {
        run(L("正在添加下载")) { services, workspace in
            workspace.transferMode = 0
            workspace.area = .transfers
            try await services.transfers.downloadTree(files)
        }
    }

    func change(_ job: TransferJob) {
        switch job.stage {
        case .complete:
            if let url = transfers.localURL(job) {
                if job.item.kind.playable { player.start(job.item, local: url) }
                else { preview(job.item, local: url) }
            } else { locate(job.item) }
        case .paused, .failed: transfers.retry(job.id)
        default: transfers.pause(job.id)
        }
    }

    func locate(_ file: CloudItem) {
        run(L("正在打开所在目录")) { services, workspace in
            let path: [CloudItem]
            if let index = workspace.index, index.snapshot.rows[file.id] != nil { path = index.path(file) }
            else if file.parent.isEmpty { path = [] }
            else if let parent = workspace.file(file.parent), let index = workspace.index { path = index.path(parent) + [parent] }
            else if file.parent.isIdentifier {
                let parent = try await services.client.details(file.parent).item
                path = try await services.client.path(to: parent) + [parent]
            } else { path = try await services.client.path(to: file) }
            workspace.presented = nil
            workspace.area = .drive
            workspace.path = path.map(Place.folder)
        }
    }
}

private actor AccountWriter {
    let disk: LocalFiles
    init(disk: LocalFiles) { self.disk = disk }
    func save(_ state: AccountState) throws { try disk.save(state, name: "workspace.json") }
}
#endif
