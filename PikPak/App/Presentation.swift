#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import QuickLook

struct Presentation: Identifiable {
    enum Page {
        case detail(CloudItem)
        case rename([CloudItem])
        case folders(FolderAction)
        case tree(CloudItem)
        case space
        case operations
        case updates
        case share([CloudItem])
        case incoming(String)
        case cloudTask(parent: String?, text: String)
        case task(CloudTask)
        case archive(CloudItem)
        case zip(URL)
        case torrent(Torrent)
        case preview(URL, CloudItem)
        case imports(PendingImport)
        case sources
        case metadata(Work)
        case versions(CloudItem)
        case queue
    }
    let id = UUID()
    let page: Page
    init(_ page: Page) { self.page = page }
}

struct Confirmation: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var action: String
    var destructive = true
    var accept: @MainActor () -> Void
}

enum FolderAction {
    case pickSource
    case move([CloudItem])
    case copy([CloudItem])

    var title: String {
        switch self {
        case .pickSource: L("添加目录")
        case .move: L("移到这里")
        case .copy: L("拷贝到这里")
        }
    }

    var blocked: Set<String> {
        switch self {
        case .move(let files), .copy(let files): Set(files.filter(\.folder).map(\.id))
        case .pickSource: []
        }
    }
}

enum SystemPicker {
    case upload(parent: String, folder: Bool)
    case local, trial
    var types: [UTType] {
        switch self {
        case .upload(_, let folder): folder ? [.folder] : [.item]
        case .trial: [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v") ?? .movie]
        case .local: [.zip, UTType(filenameExtension: "torrent") ?? .data]
        }
    }
    var multiple: Bool { if case .upload = self { return true }; return false }
}

extension Workspace {
    func present(_ page: Presentation.Page) {
        guard native != nil else { error = PikError.demo.localizedDescription; return }
        presented = Presentation(page)
    }

    func showTree(_ folder: CloudItem) { present(.tree(folder)) }

    func importFiles(parent: String, folder: Bool) {
        guard !example else { error = PikError.demo.localizedDescription; return }
        picker = .upload(parent: parent, folder: folder)
        importing = true
    }

    func picked(_ result: Result<[URL], Error>) {
        guard let picker else { return }
        self.picker = nil
        do {
            let urls = try result.get()
            guard !urls.isEmpty else { return }
            switch picker {
            case .upload(let parent, _):
                native?.run(L("正在准备上传")) { service, model in
                    model.area = .transfers
                    model.transferMode = 0
                    try await service.transfers.importURLs(urls, parent: parent)
                }
            case .local: native?.openDocument(urls[0])
            case .trial: openTrial(urls[0])
            }
        } catch {
            if example { self.error = error.localizedDescription }
            else { native?.report(error) }
        }
    }

    func confirmEmptyTrash() {
        confirmation = Confirmation(title: L("清空回收站？"), message: L("回收站中的所有文件都将永久删除，无法撤销。"),
                                    action: L("清空回收站")) { [weak self] in
            self?.native?.run(L("正在清空回收站")) { services, _ in
                try await services.client.emptyTrash()
                services.didChangeFiles()
            }
        }
    }

    func confirmDelete(_ files: [CloudItem], permanently: Bool, retaining: [CloudItem] = []) {
        let button = permanently ? L("永久删除") : L("移到回收站")
        let name = files.count == 1 ? files.first?.name ?? "" : String(files.count) + " " + L("项")
        let detail = permanently ? L("删除后无法恢复。") : L("可以在回收站中恢复。")
        confirmation = Confirmation(title: button + "？", message: name + "\n" + detail, action: button) { [weak self] in
            self?.native?.perform(permanently ? .destroy : .trash, files: files, retaining: retaining)
        }
    }
}

extension View {
    func nativeWorkspace(_ model: Workspace) -> some View { modifier(WorkspacePresentation(model: model)) }

    /// Restrict the glass material to controls above scrolling content.
    @ViewBuilder func floatingPanel() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self.background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.1), radius: 6, y: 3)
        }
        #else
        self.background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.1), radius: 6, y: 3)
        #endif
    }
}

private struct WorkspacePresentation: ViewModifier {
    @ObservedObject var model: Workspace
    @EnvironmentObject private var accounts: Accounts
    func body(content: Content) -> some View {
        content
            .modifier(PlayerAccessory(model: model))
            .modifier(PhotoUploadPicker(model: model))
            .overlay(alignment: .top) {
                if let activity = model.activity, model.presented == nil {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(activity).font(.subheadline)
                        Button("取消") { model.native?.cancelVisible() }
                    }
                    .padding(.horizontal, 18).frame(minHeight: 46).floatingPanel().padding(.top, 4)
                }
            }
            .environment(\.imageStorage, model.native?.images)
            .fileImporter(isPresented: $model.importing, allowedContentTypes: model.picker?.types ?? [.data],
                          allowsMultipleSelection: model.picker?.multiple ?? false, onCompletion: model.picked)
            .sheet(item: $model.presented, onDismiss: { model.native?.checkInbox() }) { sheet in
                SheetHost(model: model, page: sheet.page)
                    .environment(\.imageStorage, model.native?.images)
                    .environmentObject(accounts)
            }
            .fullScreenCover(isPresented: $model.showingPlayer, onDismiss: {
                model.endTrial()
                model.native?.checkInbox()
            }) {
                if let player = model.trialPlayer, let isolated = model.localMovieWorkspace {
                    PlaybackScreen(model: isolated, player: player)
                } else if let services = model.native {
                    PlaybackScreen(model: model, player: services.player)
                        .environment(\.imageStorage, services.images)
                }
            }
            .onChange(of: accounts.loginPresented) { if !accounts.loginPresented { model.native?.checkInbox() } }
            .modifier(WorkspaceAlerts(model: model, onSheet: false))
    }
}

private struct WorkspaceAlerts: ViewModifier {
    @ObservedObject var model: Workspace
    let onSheet: Bool
    @EnvironmentObject private var accounts: Accounts
    private var active: Bool { (model.presented != nil) == onSheet && !model.showingPlayer }
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if active && model.linkCopied {
                    Label("链接已拷贝", systemImage: "checkmark.circle.fill")
                        .padding(.horizontal, 16).frame(minHeight: 44).floatingPanel()
                        .padding(.top, 6).allowsHitTesting(false)
                        .task {
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            model.linkCopied = false
                        }
                }
            }
            .alert("登录已过期，请重新登录。", isPresented: Binding(get: {
                active && model.loginRequired && !accounts.loginPresented && !accounts.locked
            }, set: { if !$0 { model.loginRequired = false } })) {
                Button("重试登录") {
                    if !accounts.hasSavedPassword { model.presented = nil }
                    Task { await accounts.retryLogin() }
                }
                Button("取消", role: .cancel) {}
            }
            .alert(L("无法完成操作"), isPresented: Binding(get: { active && !model.loginRequired && model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("好") {}
            } message: { Text(model.error ?? "") }
            .confirmationDialog(model.confirmation?.title ?? "",
                isPresented: Binding(get: { active && model.confirmation != nil },
                                      set: { if !$0 { model.confirmation = nil } }),
                titleVisibility: .visible, presenting: model.confirmation) { request in
                    Button(request.action, role: request.destructive ? .destructive : nil) { request.accept() }
                    Button("取消", role: .cancel) {}
                } message: { request in Text(request.message) }
    }
}

private struct SheetHost: View {
    @ObservedObject var model: Workspace
    let page: Presentation.Page
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            screen
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                }
                .overlay(alignment: .bottom) {
                    if let title = model.activity {
                        HStack { ProgressView(); Text(title).font(.subheadline) }
                            .padding().floatingPanel().padding(.bottom, 6)
                    }
                }
        }
        .modifier(WorkspaceAlerts(model: model, onSheet: true))
    }

    @ViewBuilder var screen: some View {
        switch page {
        case .detail(let file): ItemDetails(model: model, file: file)
        case .rename(let files): RenameScreen(model: model, files: files)
        case .folders(let action): DestinationScreen(model: model, action: action)
        case .tree(let item): DirectoryTree(model: model, base: item)
        case .space: SpaceAnalysis(model: model)
        case .updates: if let service = model.native { FollowSettings(model: model, controller: service.follows) }
        case .operations: DriveOperations(model: model)
        case .share(let items): ShareComposer(model: model, items: items)
        case .incoming(let link): ReceiveShare(model: model, link: link)
        case .cloudTask(let parent, let text): TaskComposer(model: model, parent: parent, initial: text)
        case .task(let task): CloudTaskDetails(model: model, task: task)
        case .archive(let item): CloudArchiveScreen(model: model, item: item)
        case .zip(let url): LocalArchiveScreen(model: model, url: url)
        case .torrent(let torrent): TorrentScreen(model: model, torrent: torrent)
        case .preview(let url, let file): FilePreview(model: model, file: file, url: url)
        case .imports(let pending): InboxScreen(model: model, pending: pending)
        case .sources: SourceSettings(model: model)
        case .metadata(let work): EditWork(model: model, work: work)
        case .queue: QueueScreen(model: model)
        case .versions(let file): VersionEditor(model: model, file: file)
        }
    }
}
#endif
