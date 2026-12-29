#if os(iOS)
import SwiftUI

struct CacheOptions: View {
    @ObservedObject var model: Workspace
    @ObservedObject var warmer: CacheWarmer
    @State private var clearing: Cleanup?
    @State private var busy = false

    enum Cleanup: String, Identifiable {
        case directories, images, history, matches, streams
        var id: Self { self }
        var title: String {
            switch self {
            case .directories: L("清除目录索引")
            case .images: L("清除图片缓存")
            case .streams: L("清除播放缓存")
            case .history: L("清除访问记录")
            case .matches: L("清除未使用的影视资料")
            }
        }
    }

    private var unused: Set<String> {
        let library = model.state.library
        return Set(library.metadata.keys).subtracting(library.corrections.values.compactMap(\.match))
    }

    var body: some View {
        Form {
            if warmer.mode != nil {
                Section {
                    if warmer.count > 0 {
                        ProgressView(value: Double(warmer.progress), total: Double(warmer.count)) {
                            Text(L("正在预载") + " · \(warmer.progress)/\(warmer.count)").monospacedDigit()
                        }
                    } else {
                        HStack { ProgressView(); Text(L("正在更新索引") + " · \(warmer.progress)") }
                    }
                    Button("停止预载", role: .cancel) { warmer.cancel() }
                }
            } else if let summary = warmer.summary {
                Text(summary).foregroundStyle(.secondary)
            }
            Section {
                if let index = model.index {
                    LabeledContent("项目", value: String(index.snapshot.rows.count))
                    LabeledContent("上次更新", value: index.snapshot.lastSync.formatted(date: .abbreviated, time: .shortened))
                }
                Button("预载目录索引") { warmer.start(.directories) }
                Button(Cleanup.directories.title, role: .destructive) { clearing = .directories }
            } header: {
                Text("目录")
            } footer: {
                Text("预载整个云盘的目录结构，方便离线浏览、搜索和查找重复文件。")
            }.disabled(warmer.mode != nil || model.indexProgress != nil)
            Section {
                Toggle("在本机缓存图片", isOn: $model.state.previewLimits.enabled)
                if model.state.previewLimits.enabled {
                    Picker("容量上限", selection: $model.state.previewLimits.megabytes) {
                        ForEach([64, 128, 256, 512, 1024, 2048, 4096], id: \.self) { size in
                            Text(String(size) + " MiB").tag(size)
                        }
                    }
                    Picker("数量上限", selection: $model.state.previewLimits.count) {
                        ForEach([250, 500, 1000, 2500, 5000, 10000, 25000, 50000], id: \.self) { size in
                            Text(String(size)).tag(size)
                        }
                    }
                    Button("预载云盘缩略图") { warmer.start(.thumbnails) }
                    Button("预载海报与剧照") { warmer.start(.posters) }.disabled(model.libraryFolders.isEmpty)
                }
                Button(Cleanup.images.title, role: .destructive) { clearing = .images }
            } header: {
                Text("图片")
            } footer: {
                Text("达到任一上限时会先移除最近较少使用的图片。预载可能消耗较多流量，建议连接无线局域网。")
            }.disabled(warmer.mode != nil)
            Section {
                Picker("容量上限", selection: $model.state.streamMegabytes) {
                    Text("关闭").tag(0)
                    ForEach([32, 128, 256, 512], id: \.self) { size in
                        Text(String(size) + " MiB").tag(size)
                    }
                }
                Button(Cleanup.streams.title, role: .destructive) { clearing = .streams }
            } header: {
                Text("播放缓存")
            } footer: {
                Text("为支持分段读取的音视频保留最近播放的片段。关闭后不再读写已有缓存。要移除已有片段，请清除播放缓存。")
            }
            Section("影视资料") {
                LabeledContent("已保存的资料", value: String(model.state.library.metadata.count))
                if let progress = model.matchStatus {
                    Text(progress)
                    Button("停止配对") { model.native?.matches.cancel(reset: false) }
                } else {
                    Button("重试未配对的作品") { model.native?.matches.automatic(force: true) }
                        .disabled(model.libraryFolders.isEmpty)
                }
                Button(Cleanup.matches.title, role: .destructive) { clearing = .matches }
                    .disabled(unused.isEmpty || model.matchStatus != nil)
            }
            Section {
                Button(Cleanup.history.title, role: .destructive) { clearing = .history }
            } footer: {
                Text("只移除最近访问和最近使用的目标文件夹。置顶文件夹、已存搜索和播放进度会保留。")
            }
        }
        .navigationTitle("管理缓存")
        .disabled(busy)
        .confirmationDialog(clearing?.title ?? "", isPresented: Binding(get: { clearing != nil }, set: {
            if !$0 { clearing = nil }
        }), titleVisibility: .visible, presenting: clearing) { item in
            Button("清除", role: .destructive) { clean(item) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("云盘文件和离线文件会保留。") }
    }

    private func clean(_ item: Cleanup) {
        guard let native = model.native else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                switch item {
                case .directories: try await native.clearCache(directoriesOnly: true)
                case .images: try await native.images.clear()
                case .streams:
                    native.player.preferDirect()
                    try await native.streams.clear()
                case .history: model.state.navigation.clearHistory()
                case .matches:
                    for key in unused { model.state.library.metadata[key] = nil }
                    native.updateLibrary()
                }
                warmer.summary = nil
            } catch { model.error = error.localizedDescription }
        }
    }
}
#endif
