import SwiftUI
import Foundation

enum Place: Hashable {
    case folder(CloudItem), starred, recent, shares, trash, detail(CloudItem)
    var title: String {
        switch self {
        case .folder(let f), .detail(let f): f.name
        case .starred: L("收藏")
        case .recent: L("最近打开")
        case .shares: L("分享")
        case .trash: L("回收站")
        }
    }
    var folder: CloudItem? { if case .folder(let f) = self { return f }; return nil }
    var listing: Listing? {
        switch self {
        case .folder(let f): .folder(f.id)
        case .starred: .starred
        case .trash: .trash
        default: nil
        }
    }
}

@MainActor
final class Workspace: ObservableObject {
    @Published var area = Area.drive
    #if os(iOS) && DEBUG
    var isolatedExample = false
    @Published var openExampleTitle = false
    #endif
    @Published var path: [Place] = [] {
        didSet {
            if oldValue.compactMap(\.folder).last?.id != path.compactMap(\.folder).last?.id {
                currentFilter = nil
                firstVisible = nil
            }
        }
    }
    @Published var driveTabs = DriveTabs()
    @Published var showingTabs = false
    var currentFilter: DirectoryFilter?
    var firstVisible: String?
    let dragSession = UUID()
    private(set) var rowsRevision = 0
    @Published var folders: [String: [CloudItem]] = [:] { didSet { rowsRevision &+= 1 } }
    @Published var trash: [CloudItem] = [] { didSet { rowsRevision &+= 1 } }
    @Published var starred: [CloudItem] = [] { didSet { rowsRevision &+= 1 } }
    @Published var history: [HistoryEntry] = [] { didSet { rowsRevision &+= 1 } }
    @Published var account: AccountInfo?
    @Published var error: String?
    @Published var grid = true
    @Published var order: FileOrder = .name
    @Published var descending = false
    @Published var grouping: FileGrouping = .none
    @Published var quality = 1080
    @Published var autoplay = true
    @Published var queue: [CloudItem] = []
    @Published var sampleCloud = SampleCloud()
    @Published var sampleRequest: SampleRequest?
    @Published var samplePlaying: CloudItem?
    @Published var libraryFolders: [CloudItem] = []
    @Published var catalog = Catalog() { didSet { rowsRevision &+= 1 } }
    @Published var choices = [String: String]()
    @Published var favoriteIDs = Set<String>()
    @Published var selectedSeasons = [String: Int]()
    @Published var transferMode = 0
    @Published var jobs: [TransferJob] = []
    @Published var playbackPriority = false
    @Published var index: DriveIndex? { didSet { rowsRevision &+= 1 } }
    @Published var loading = false
    let example: Bool
    @Published var state = AccountState() {
        didSet {
            if oldValue.annotations != state.annotations { rowsRevision &+= 1 }
        }
    }
    @Published var syncState = SyncConfiguration()
    @Published var sampleBackup = SampleBackup()
    var removedHistory = [String: Date]()
    #if os(iOS)
    let native: NativeServices?
    @Published var presented: Presentation?
    @Published var confirmation: Confirmation?
    @Published var linkCopied = false
    @Published var activity: String?
    @Published var folderScans = [DownloadWalk]()
    @Published var historyCursor = ""
    @Published var readingHistory = false
    var historyPages = Set<String>()
    @Published var indexProgress: Int?
    @Published var loginRequired = false
    @Published var matchStatus: String?
    @Published var cloudRevision = 0
    @Published var inboxCount = 0
    @Published var providerRevision = 0
    @Published var showingPlayer = false
    @Published var pendingTrial: UUID?
    var trialPlayer: PlayerSession?
    var localMovieWorkspace: Workspace?
    @Published var picker: SystemPicker?
    @Published var importing = false
    @Published var pickingPhotos = false
    var photoDestination = ""
    var pendingLoads = Set<UUID>()
    var suppressedErrors = false
    #endif

    init() {
        example = true
        #if os(iOS)
        native = nil
        #endif
        state.settings.browseOrder = .standard
        sampleCloud.prepare()
        syncState.selected = Set(SampleBackup.supported)
        let data = SampleSpace.entries()
        folders = Dictionary(grouping: data, by: \.parent)
        starred = data.filter(\.starred)
        libraryFolders = data.filter { ["movies", "shows"].contains($0.id) }
        history = SampleSpace.recent(data)
        account = SampleSpace.account
        trash = [CloudItem(id: "old", name: L("行程初稿.pdf"), bytes: 351_251)]
        if let video = data.first(where: { $0.id == "pine" }), let size = video.bytes {
            jobs = [TransferJob(direction: .download, item: video, folderPath: [L("电影")], stage: .complete, bytes: size, total: size)]
        }
        rebuildExample()
    }

    #if os(iOS)
    /// Local playback inherits a copy of the appearance and player options.
    /// No account, sample catalog, watch history or sync targets are loaded.
    init(localPlayback settings: AppPreferences) {
        example = true
        native = nil
        state.settings = settings
        autoplay = false
    }

    init(services: NativeServices) {
        example = false
        native = services
        restoreLocalState()
    }
    #endif

    func rebuildExample() {
        guard example else { return }
        let all = folders.values.flatMap { $0 }.unique(by: \.id)
        let snapshot = IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) }),
                                     cursor: nil, fullSync: .now, lastSync: .now)
        index = try? DriveIndex(snapshot)
        starred = all.filter { $0.starred && index?.snapshot.rows[$0.id] != nil }
        if let index {
            catalog = SampleSpace.catalog(index, roots: libraryFolders).applying(state.library.corrections)
            var quota = SampleSpace.account
            // Include the contents of any trashed folder only once.
            quota.trash = all.filter { !$0.folder && index.snapshot.rows[$0.id] == nil }.reduce(0) { $0 + ($1.bytes ?? 0) }
            quota.trash += trash.filter { !$0.folder }.reduce(0) { $0 + ($1.bytes ?? 0) }
            quota.used = (index.totals[""]?.bytes ?? 0) + quota.trash
            account = quota
        }
    }

    func file(_ id: String) -> CloudItem? {
        if let local = folders.values.lazy.compactMap({ $0.first(where: { $0.id == id }) }).first { return local }
        return index?.snapshot.rows[id]
    }

    func recentFile(_ item: CloudItem) -> CloudItem {
        folders[item.parent]?.first(where: { $0.id == item.id }) ?? index?.snapshot.rows[item.id] ?? item
    }

    func rows(_ place: Place) -> [CloudItem] {
        switch place {
        case .folder(let parent): folders[parent.id] ?? index?.children[parent.id] ?? []
        case .recent: recentRows.map { recentFile($0.item) }
        case .starred: starred
        case .trash: trash
        default: []
        }
    }

    func jump(_ shortcut: FolderShortcut) {
        let item = file(shortcut.id) ?? shortcut.item
        if let index, let indexed = index.snapshot.rows[item.id] {
            path = (index.path(indexed) + [indexed]).map(Place.folder)
            return
        }
        #if os(iOS)
        if let native {
            native.run(L("正在打开文件夹")) { services, model in
                let current = try await services.client.details(item.id).item
                guard current.folder else { throw PikError.unavailable }
                let parents = try await services.client.path(to: current)
                model.path = (parents + [current]).map(Place.folder)
            }
            return
        }
        #endif
        path = [.folder(item)]
    }

    func load(_ place: Place) {
        if example, let folder = place.folder, !folder.id.isEmpty { state.navigation.remember(folder) }
        #if os(iOS)
        if !example { Task { await refresh(place) } }
        #endif
    }

    func open(_ item: CloudItem) {
        if item.folder { path.append(.folder(item)) }
        else if item.kind.playable { play(item) }
        else {
            #if os(iOS)
            if let native { native.preview(item); return }
            #endif
            path.append(.detail(item))
        }
    }

    func following(_ item: CloudItem) -> CloudItem? {
        PlaybackSequence.next(after: item, queue: queue, work: catalog.work(for: item.id),
                              choices: choices, siblings: folders[item.parent] ?? [], history: history)
    }

    func play(_ item: CloudItem, fromStart: Bool = false) {
        #if os(iOS)
        if let native { native.play(item, fromStart: fromStart); return }
        #endif
        if fromStart { history.removeAll { $0.id == item.id } }
        queue.removeAll { $0.id == item.id }
        samplePlaying = item
    }

    func toggleStar(_ item: CloudItem) {
        #if os(iOS)
        if let native { native.perform(.star(!item.starred), files: [item]); return }
        #endif
        if let i = folders[item.parent]?.firstIndex(where: { $0.id == item.id }) {
            folders[item.parent]?[i].starred.toggle()
            rebuildExample()
        }
    }

    func newFolder(_ name: String, in parent: String) {
        guard name.trimmed.isSafeName else { error = PikError.invalidInput.localizedDescription; return }
        #if os(iOS)
        if let native { native.makeFolder(name.trimmed, parent: parent); return }
        #endif
        if folders[parent]?.contains(where: { $0.name == name.trimmed }) == true { error = PikError.duplicate.localizedDescription; return }
        let id = "sample-" + UUID().uuidString
        folders[parent, default: []].append(CloudItem(id: id, name: name.trimmed, parent: parent, folder: true))
        rebuildExample()
    }

    func download(_ items: [CloudItem]) {
        #if os(iOS)
        if let native { native.download(items); return }
        #endif
        for file in items {
            let files = file.folder ? (index?.descendants(of: file.id) ?? []).filter { !$0.folder } : [file]
            for item in files where !jobs.contains(where: { $0.item.id == item.id }) {
                let route = index?.path(item) ?? []
                let path = file.folder ? route.drop(while: { $0.id != file.id }).map(\.name) : []
                jobs.insert(TransferJob(direction: .download, item: item, folderPath: path, stage: .queued, total: item.bytes ?? 0), at: 0)
            }
        }
        transferMode = 0
        area = .transfers
    }

    func simulateTransfers() async {
        while example, !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(780)) } catch { return }
            guard let i = jobs.lastIndex(where: { $0.stage == .downloading }) ??
                  jobs.lastIndex(where: { $0.stage == .queued }) else { return }
            var job = jobs[i]
            let delta = SampleCloud.downloadStep(total: job.total, bytesPerSecond: state.settings.transferLimit)
            job.bytes = min(job.total, job.bytes + delta)
            job.stage = job.bytes == job.total ? .complete : .downloading
            job.speed = job.stage == .complete ? 0 : Double(delta) / 0.78
            jobs[i] = job
        }
    }

    func removeLibrary(_ folder: CloudItem) {
        #if os(iOS)
        native?.matches.cancel()
        #endif
        libraryFolders.removeAll { $0.id == folder.id }
        state.library.policies[folder.id] = nil
        refreshLibraryFolders()
    }

    func addLibrary(_ folder: CloudItem, open: Bool = true) {
        if !libraryFolders.contains(where: { $0.id == folder.id }) {
            #if os(iOS)
            native?.matches.cancel()
            #endif
            libraryFolders.append(folder)
        }
        refreshLibraryFolders()
        if open { area = .library }
    }

    private func refreshLibraryFolders() {
        #if os(iOS)
        native?.updateLibrary()
        #endif
        if example, let index { catalog = SampleSpace.catalog(index, roots: libraryFolders).applying(state.library.corrections) }
    }
}
