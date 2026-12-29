import SwiftUI

struct SettingsPage: View {
    @ObservedObject var model: Workspace
    @State private var query = ""
    #if arch(wasm32)
    @State private var searching = false
    #endif

    var body: some View {
        Form {
            #if arch(wasm32)
            if searching { TextField("搜索设置", text: $query) }
            #endif
            if query.trimmed.isEmpty { categories }
            else { SettingsResults(model: model, query: query) }
        }
        .navigationTitle("设置")
        #if os(iOS)
        .searchable(text: $query, prompt: "搜索设置")
        #elseif arch(wasm32)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if searching {
                    Button("取消") { query = ""; searching = false }
                } else {
                    Button("搜索设置", systemImage: "magnifyingglass") { searching = true }
                }
            }
        }
        #endif
    }

    @ViewBuilder private var categories: some View {
        Section {
            if let info = model.account {
                HStack(spacing: 14) {
                    #if os(iOS)
                    Image(systemName: "person.crop.circle.fill").font(.largeTitle).foregroundStyle(.blue)
                    #else
                    ZStack {
                        Circle().fill(LinearGradient(colors: [Color(rgb: 0x64c3ff), Color(rgb: 0x1679ea)],
                                                       startPoint: .top, endPoint: .bottom))
                        Text("P").font(.title2.bold()).foregroundStyle(.white)
                    }.frame(width: 44, height: 44)
                    #endif
                    VStack(alignment: .leading, spacing: 6) {
                        Text(info.name).font(.headline)
                        QuotaSummary(info: info, preferences: model.state.settings.browsing)
                    }
                }
                .padding(.vertical, 8)
                #if arch(wasm32)
                .padding(.horizontal, 16)
                #endif
            }
            if model.example { Button("分析云盘空间") { model.showSpace() } }
            #if os(iOS) && DEBUG
            if !model.isolatedExample { AccountLink(model: model) }
            #elseif os(iOS)
            AccountLink(model: model)
            #endif
        }
        Section {
            NavigationLink {
                BrowseSettings(model: model)
            } label: { Label("首页与浏览", systemImage: "folder") }
            NavigationLink {
                SourceSettings(model: model)
            } label: { Label("影视库目录", systemImage: "film") }
            NavigationLink {
                PlayerSettings(model: model)
            } label: { Label("播放器", systemImage: "play.fill") }
            NavigationLink {
                DeviceTools(model: model)
            } label: {
                #if os(iOS)
                Label("本机工具", systemImage: "wrench.and.screwdriver")
                #else
                Label("本机工具", systemImage: "doc")
                #endif
            }
            if model.example {
                NavigationLink {
                    SampleStorage(model: model)
                } label: { Label("下载与储存空间", systemImage: "internaldrive") }
            }
            #if os(iOS)
            if let services = model.native {
                NavigationLink {
                    LocalSettings(model: model, services: services)
                } label: { Label("下载与储存空间", systemImage: "internaldrive") }
                NavigationLink {
                    FolderBackupSettings(model: model, controller: services.folderBackup)
                } label: { Label("文件夹备份", systemImage: "folder.badge.plus") }
                NavigationLink {
                    FollowSettings(model: model, controller: services.follows)
                } label: { Label("追更提醒", systemImage: "bell.badge") }
            }
            #endif
        }
        if model.example {
            Section {
                NavigationLink {
                    SampleSync(model: model)
                } label: { Label("同步", systemImage: "arrow.triangle.2.circlepath") }
                NavigationLink {
                    SampleFollows(model: model)
                } label: { Label("追更提醒", systemImage: "bell") }
            }
        }
        #if os(iOS)
        NativeSettings(model: model)
        #else
        Section("外观") {
            AppearanceChoice(model: model)
        }
        SampleAbout()
        #endif
    }
}

struct BrowseSettings: View {
    @ObservedObject var model: Workspace
    var body: some View {
        Form {
            Section {
                Picker("启动页", selection: $model.state.settings.startTab) {
                    ForEach(Area.allCases, id: \.self) { area in
                        Text(area.title).tag(area.rawValue)
                    }
                }
                if model.example {
                    Button("打开启动页") {
                        model.area = Area(rawValue: model.state.settings.startTab) ?? .drive
                    }
                }
            }
            Section("浏览") {
                Toggle("显示缩略图", isOn: $model.covers)
                Toggle("图标视图", isOn: $model.grid)
                Toggle("文件夹排在最前", isOn: $model.state.settings.foldersFirst)
                Toggle("显示文件夹统计", isOn: $model.state.settings.browsing.folderStats)
                    #if os(iOS)
                    .onChange(of: model.state.settings.browsing.folderStats) { _, enabled in
                        if enabled && !model.example && model.index == nil && model.indexProgress == nil { model.ensureIndex() }
                    }
                    #endif
                NavigationLink("容量与流量") { QuotaSettings(model: model) }
            }
            Section("排列") {
                Picker("排序方式", selection: $model.order) {
                    ForEach(FileOrder.allCases) { value in Text(value.title).tag(value) }
                }
                Toggle("降序排列", isOn: $model.descending)
                Picker("分组方式", selection: $model.grouping) {
                    ForEach(FileGrouping.allCases) { value in Text(value.title).tag(value) }
                }
            }
        }.navigationTitle("首页与浏览")
    }
}

struct AppearanceChoice: View {
    @ObservedObject var model: Workspace
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var textSize
    #endif

    var body: some View {
        #if os(iOS)
        if textSize.isAccessibilitySize { choice.pickerStyle(.inline) }
        else { choice.pickerStyle(.segmented) }
        #else
        choice.pickerStyle(.segmented)
        #endif
    }

    private var choice: some View {
        Picker("外观", selection: $model.state.settings.appearance) {
            ForEach(DisplayMode.allCases) { mode in Text(mode.title).tag(mode) }
        }
    }
}

#if os(iOS)
struct AppearanceSettings: View {
    @ObservedObject var model: Workspace
    @Environment(\.openURL) private var openURL
    var body: some View {
        Form {
            Section { AppearanceChoice(model: model) }
            Section {
                if let language = Bundle.main.preferredLocalizations.first {
                    LabeledContent("应用语言", value: Locale.current.localizedString(forIdentifier: language) ?? language)
                }
                Button("在系统设置中更改语言") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } footer: {
                Text("使用系统的单独应用语言设置。若未显示语言选项，请先在系统中添加另一种偏好语言。")
            }
        }
        .navigationTitle("外观与语言")
    }
}
#endif

struct TransferRatePicker: View {
    @ObservedObject var model: Workspace
    var body: some View {
        Picker("下载速度上限", selection: $model.state.settings.transferLimit) {
            Text("不限速").tag(0)
            ForEach([1,2,5,10,20,50,100], id: \.self) { speed in
                Text(String(speed) + " MiB/s").tag(speed << 20)
            }
        }
    }
}

#if arch(wasm32)
struct SampleAbout: View {
    var body: some View {
        Section("关于") {
            LabeledContent("PikPak", value: "0.1.2")
            Text("云端预览仅使用示例文件，所有修改会在重新加载后重置。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
#endif
