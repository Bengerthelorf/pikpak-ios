#if os(iOS)
import SwiftUI

struct AccountLink: View {
    @ObservedObject var model: Workspace
    @EnvironmentObject private var accounts: Accounts

    var body: some View {
        if model.example {
            Button("登录 PikPak") { accounts.presentLogin() }
            Button("退出示例") { Task { await accounts.closeWorkspace() } }
        } else {
            NavigationLink("管理账号") { AccountScreen(model: model) }
        }
    }
}

struct AccountScreen: View {
    @ObservedObject var model: Workspace
    @EnvironmentObject private var accounts: Accounts
    @State private var removing: KnownAccount?
    private var active: KnownAccount? { accounts.known.first { $0.id == model.native?.namespace } }

    var body: some View {
        List {
            Section("本机账号") {
                ForEach(accounts.known) { account in
                    Button {
                        guard account != active else { return }
                        Task {
                            do { try await accounts.choose(account.id) }
                            catch { accounts.error = error.localizedDescription }
                        }
                    } label: {
                        HStack {
                            Text(account.username).foregroundStyle(.primary).lineLimit(2)
                            Spacer()
                            if account == active { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityAddTraits(account == active ? .isSelected : [])
                    .swipeActions(allowsFullSwipe: false) {
                        Button("退出登录", role: .destructive) { removing = account }
                    }
                }
                Button("添加账号", systemImage: "person.badge.plus") { accounts.presentLogin() }
            }
            if let info = model.account {
                Section("当前账号") {
                    if let plan = info.plan { LabeledContent("会员类型", value: plan) }
                    if let expiry = info.expiry { LabeledContent("到期时间", value: expiry) }
                    ForEach(QuotaKind.allCases) { kind in
                        if let band = info.quota(kind) {
                            LabeledContent(kind.title, value: band.summary)
                        }
                    }
                    if let left = info.quota(.download)?.remaining {
                        LabeledContent("剩余下载流量", value: Display.bytes(left))
                    }
                    if let expiry = info.transferExpiry { LabeledContent("流量到期时间", value: expiry) }
                    LabeledContent("回收站", value: Display.bytes(info.trash))
                    NavigationLink("容量与流量") { QuotaSettings(model: model) }
                    Button("分析云盘空间") { model.present(.space) }
                }
            }
            if let active {
                Section {
                    Button {
                        Task { await accounts.retryLogin() }
                    } label: {
                        HStack {
                            Label("重试登录", systemImage: "arrow.clockwise")
                            if accounts.retryingLogin { Spacer(); ProgressView() }
                        }
                    }
                    if accounts.hasSavedPassword {
                        Button("忘记已保存的密码", role: .destructive) {
                            do { try accounts.forgetPassword() }
                            catch { accounts.error = error.localizedDescription }
                        }
                    } else {
                        Button("记住密码", systemImage: "key") {
                            accounts.presentLogin(for: active, remember: true)
                        }
                    }
                } header: {
                    Text("登录")
                } footer: {
                    Text("密码只保存在本机钥匙串。忘记密码将保留当前会话，退出登录会清除密码。")
                }
                .disabled(accounts.retryingLogin)
                Section {
                    Button("退出登录", role: .destructive) { removing = active }
                } footer: {
                    Text("切换账号后，离线文件、传输记录和播放设置会随账号切换。")
                }
            }
        }
        .navigationTitle("管理账号")
        .disabled(accounts.transitioning)
        .alert("退出登录？", isPresented: Binding(get: { removing != nil },
            set: { if !$0 { removing = nil } }), presenting: removing) { account in
            Button("取消", role: .cancel) {}
            Button("退出并保留本机文件") { remove(account, files: false) }
            Button("退出并删除本机数据", role: .destructive) { remove(account, files: true) }
        } message: { account in
            Text(account.username + "\n" + L("将清除凭据及待接收的分享。删除本机数据会同时移除该账号的离线文件和未同步的设置，云盘文件将保留。"))
        }
    }

    private func remove(_ account: KnownAccount, files: Bool) {
        Task {
            do { try await accounts.remove(account.id, includingFiles: files) }
            catch { accounts.error = error.localizedDescription }
        }
    }
}

struct NativeSettings: View {
    @ObservedObject var model: Workspace
    var body: some View {
        if let service = model.native {
            Section {
                NavigationLink {
                    SyncSettings(model: model, manager: service.backup)
                } label: { Label("同步", systemImage: "arrow.triangle.2.circlepath.icloud") }
                NavigationLink {
                    PrivacySettings(model: model, service: service)
                } label: { Label("隐私与小组件", systemImage: "hand.raised") }
                NavigationLink {
                    FilesSettings(model: model, publisher: service.files)
                } label: { Label("系统文件访问", systemImage: "folder.badge.gearshape") }
                if model.inboxCount > 0 {
                    Button { service.checkInbox(manual: true) } label: {
                        Label("待接收的分享", systemImage: "tray.and.arrow.down")
                    }.badge(model.inboxCount)
                }
            }
        }
        Section {
            NavigationLink {
                AppearanceSettings(model: model)
            } label: { Label("外观与语言", systemImage: "circle.lefthalf.filled") }
            NavigationLink {
                AboutScreen()
            } label: { Label("关于 PikPak", systemImage: "info.circle") }
        }
    }
}

struct PrivacySettings: View {
    @ObservedObject var model: Workspace
    let service: NativeServices
    @EnvironmentObject private var accounts: Accounts
    @State private var allow = false

    var body: some View {
        Form {
            Section {
                Toggle("隐藏应用切换器预览", isOn: $model.state.settings.privacyCover)
                    .disabled(accounts.requiresUnlock)
                Toggle("返回应用时验证身份", isOn: Binding(get: { accounts.requiresUnlock }, set: { value in
                    Task { await accounts.setLock(value) }
                }))
            } footer: {
                Text("开启后，返回应用需要面容 ID、触控 ID 或设备密码。后台播放会暂停，小组件将隐藏内容。")
            }
            Section {
                if AppGroup.container != nil {
                    Toggle("在小组件中显示继续观看", isOn: Binding(get: {
                        !accounts.requiresUnlock && service.keys.allowWidget
                    }, set: { enabled in
                        if enabled { allow = true }
                        else { save(false) }
                    })).disabled(accounts.requiresUnlock)
                } else {
                    Label("此版本未配置 App Groups", systemImage: "info.circle").foregroundStyle(.secondary)
                }
            } header: { Text("小组件与分享扩展") } footer: {
                Text("主应用与扩展通过 App Groups 传递待接收的文件和小组件内容。登录凭据仅供主应用使用。")
            }
            if AppGroup.container != nil {
                Section {
                    if model.state.homeFolders.entries.isEmpty {
                        Text("按住云盘文件夹，选择“添加到小组件”。").foregroundStyle(.secondary)
                    }
                    ForEach(model.state.homeFolders.entries) { entry in
                        HStack {
                            Label(entry.folder.name, systemImage: "folder").lineLimit(2)
                            Spacer()
                            Button("移除", role: .destructive) { service.updateHomeFolder(entry.folder.item) }
                                .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("常用文件夹")
                } footer: {
                    Text("小号小组件显示第一个文件夹，中号最多显示四个。开启应用锁后隐藏。")
                }
            }
        }
        .navigationTitle("隐私与小组件")
        .confirmationDialog("显示观看记录？", isPresented: $allow, titleVisibility: .visible) {
            Button("允许显示") { save(true) }
        } message: {
            Text("在主屏幕上可能会看到最近观看的作品名、海报和进度。")
        }
    }

    private func save(_ enabled: Bool) {
        var copy = service.keys
        copy.allowWidget = enabled
        do { try service.saveKeys(copy) }
        catch { model.error = error.localizedDescription }
    }
}

struct LocalSettings: View {
    @ObservedObject var model: Workspace
    let services: NativeServices
    @State private var used: Int64?
    @State private var empty = false
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                TransferRatePicker(model: model)
            } footer: {
                Text("对新开始的下载生效。限速时使用前台分段下载，不限速时可由系统在后台传输。")
            }
            TransferAlertSettings(model: model)
            Section {
                NavigationLink("管理缓存") {
                    CacheOptions(model: model, warmer: services.warmer)
                }
                LabeledContent("缓存", value: used.map { Display.bytes($0) } ?? "…")
                Button("清除缓存", role: .destructive) { empty = true }
                    .disabled(busy || used == 0 || model.indexProgress != nil)
                if busy { ProgressView() }
            } footer: {
                Text("清除缩略图、播放缓存、目录列表和云盘索引。会保留离线文件、传输任务和播放进度。")
            }
        }
        .navigationTitle("下载与储存空间")
        .task { await measure() }
        .alert("清除当前账号的缓存？", isPresented: $empty) {
            Button("取消", role: .cancel) {}
            Button("清除缓存", role: .destructive) {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        try await services.clearCache()
                        await measure()
                    } catch { model.error = error.localizedDescription }
                }
            }
        }
    }

    private func measure() async {
        let disk = services.disk
        used = await Task.detached(priority: .utility) { disk.cacheUsage() }.value
    }
}

struct AboutScreen: View {
    private var notices: [(String, String)] {
        var items = [
            (L("致谢"), "Attribution"),
            ("PikPak Droid · pikpaktui", "Apache-2.0"),
            ("SwiftSoup", "SwiftSoup-LICENSE"),
            ("Anime4K", "anime4k_dog"),
            ("MuLUT", "mulut")
        ]
        #if canImport(CMetaTube)
        items.append(("MetaTube SDK Go", "metadata-go"))
        #endif
        return items
    }
    var body: some View {
        List {
            Section {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
                LabeledContent("PikPak", value: version + " (" + build + ")")
                Text("独立开发的第三方客户端。账号、文件和云下载由 PikPak 服务提供。")
                    .foregroundStyle(.secondary)
            }
            Section("开源许可") {
                ForEach(notices, id: \.1) { title, file in
                    NavigationLink(title) {
                        ScrollView {
                            Text(verbatim: notice(file))
                                .textSelection(.enabled)
                                .font(.footnote)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                        .navigationTitle(title)
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
            }
        }.navigationTitle("关于 PikPak")
    }

    private func notice(_ name: String) -> String {
        guard let location = Bundle.main.url(forResource: name, withExtension: "txt") else { return L("找不到文件") }
        return (try? String(contentsOf: location, encoding: .utf8)) ?? L("无法读取文件")
    }
}
#endif
