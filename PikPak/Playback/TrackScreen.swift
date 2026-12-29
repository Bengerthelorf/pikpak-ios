#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

struct TrackScreen: View {
    @ObservedObject var model: Workspace
    @ObservedObject var player: PlayerSession
    @ObservedObject var tracks: PlaybackTracks
    @State private var local: TrackSlot?
    @State private var remote: TrackSlot?
    @State private var picking = false
    private var fileID: String { player.item?.id ?? "" }

    var body: some View {
        Form {
            Section("音轨") {
                if tracks.audio.isEmpty { Text("使用默认音轨").foregroundStyle(.secondary) }
                else {
                    ForEach(tracks.audio.indices, id: \.self) { index in
                        selection(tracks.audio[index].displayName, chosen: index == tracks.audioIndex) { tracks.chooseAudio(index) }
                    }
                }
            }
            if player.item?.kind == .video {
                if !tracks.subtitles.isEmpty {
                    Section("内嵌字幕") {
                        selection(L("关闭"), chosen: tracks.subtitleIndex < 0) { tracks.chooseSubtitle(-1) }
                        ForEach(tracks.subtitles.indices, id: \.self) { index in
                            selection(tracks.subtitles[index].displayName, chosen: index == tracks.subtitleIndex) {
                                tracks.chooseSubtitle(index)
                            }
                        }
                    }
                }
                track(.primary, label: tracks.first?.name, key: \.subtitleDelay)
                track(.secondary, label: tracks.second?.name, key: \.secondDelay)
                track(.comments, label: tracks.commentLabel, key: \.commentDelay)
                Section {
                    NavigationLink("字幕与弹幕样式") { CaptionStyle(model: model) }
                    if !player.isTrial { NavigationLink("弹幕服务") { CommentsConfiguration(model: model) } }
                }
            }
        }
        .navigationTitle("音轨、字幕与弹幕")
        .overlay { if tracks.loading { ProgressView().padding().floatingPanel() } }
        .alert(L("无法载入"), isPresented: .error($tracks.message)) { Button("好") {} } message: { Text(tracks.message ?? "") }
        .sheet(item: $remote) { slot in
            NavigationStack {
                DriveChooser(model: model, filter: slot == .comments ? .comments : .subtitle) { file in
                    remote = nil
                    tracks.importCloud(file, slot: slot)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { remote = nil } }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: local == .comments ? [.xml, .plainText] : [.data]) { result in
            guard let slot = local else { return }
            do { tracks.importLocal(try result.get(), slot: slot) }
            catch { tracks.message = error.localizedDescription }
        }
    }

    private func selection(_ text: String, chosen: Bool, apply: @escaping () -> Void) -> some View {
        Button(action: apply) {
            HStack {
                Text(text)
                Spacer()
                if chosen { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func track(_ slot: TrackSlot, label: String?,
                       key: WritableKeyPath<PlaybackNotes, [String: Double]>) -> some View {
        let preferences = model.state.settings.captions
        let defaultValue = slot == .primary ? preferences.delay : slot == .secondary ? preferences.secondDelay : 0
        let delay = Binding<Double>(get: { model.state.notes[keyPath: key][fileID] ?? defaultValue }, set: { value in
            model.state.notes[keyPath: key][fileID] = abs(value - defaultValue) < 0.001 ? nil : value
        })
        return Section {
            if slot == .comments {
                Toggle("显示弹幕", isOn: $model.state.settings.showDanmaku)
                if !player.isTrial {
                    NavigationLink("搜索弹幕") {
                        FindComments(model: model, tracks: tracks, fileID: fileID)
                    }
                }
            }
            if let label {
                LabeledContent("已载入", value: label)
                let time = delay.wrappedValue.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))
                Stepper(L("延迟") + " " + time + " " + L("秒"), value: delay, in: -600...600, step: 0.1)
                    .monospacedDigit()
                HStack {
                    Button("提前 1 秒") { delay.wrappedValue = max(-600, delay.wrappedValue - 1) }
                    Spacer()
                    Button("重置") { delay.wrappedValue = defaultValue }
                    Spacer()
                    Button("推迟 1 秒") { delay.wrappedValue = min(600, delay.wrappedValue + 1) }
                }.buttonStyle(.borderless).font(.callout)
                Button("移除", role: .destructive) { tracks.remove(slot) }
            }
            Menu {
                if !player.isTrial { Button("从云盘选择", systemImage: "icloud") { remote = slot } }
                Button("从文件选择", systemImage: "folder") { local = slot; picking = true }
            } label: {
                Label(slot == .comments ? L("载入 XML 弹幕") : L("载入字幕"), systemImage: "plus")
            }.disabled(tracks.loading)
        } header: { Text(slot.title) } footer: {
            if slot == .primary { Text("支持 SRT、ASS、SSA 和 WebVTT。载入第一字幕会关闭内嵌字幕。") }
        }
    }
}

private struct FindComments: View {
    @ObservedObject var model: Workspace
    @ObservedObject var tracks: PlaybackTracks
    let fileID: String
    @State private var title = ""
    @State private var episode = ""
    @State private var loaded = false
    @State private var busy = false
    @State private var query: UUID?
    @State private var error: String?
    @State private var results = [CommentEpisode]()
    @State private var resultsService: String?
    @Environment(\.dismiss) private var dismiss
    private var service: CommentService? {
        guard let keys = model.native?.keys else { return nil }
        return try? CommentService(keys: keys)
    }

    var body: some View {
        Form {
            if let service {
                Section {
                    TextField("片名", text: $title)
                    TextField("集数（可选）", text: $episode)
                    Button("搜索") { query = UUID() }.disabled(busy || title.trimmed.isEmpty)
                } footer: {
                    Text(L("查询将发送到") + " " + (service.endpoint.host ?? ""))
                }
                if let work = model.catalog.work(for: fileID), work.category.canSearchComments,
                   let part = work.parts.first(where: { $0.id == fileID }), let season = part.season {
                    Section {
                        NavigationLink("按季绑定弹幕") { CommentSeasonScreen(model: model, work: work, season: season) }
                        if let binding = model.state.notes.commentSeason(service: service.identifier, work: work.id, season: season),
                           let saved = binding.episode(for: part) {
                            Button("本集使用整季匹配结果") {
                                let entry = CommentEpisode(id: saved, series: binding.title, name: part.episodeLabel, seriesID: binding.id)
                                tracks.loadEpisode(entry, serviceID: service.identifier, remember: false)
                                model.state.settings.showDanmaku = true
                                dismiss()
                            }.disabled(tracks.loading)
                        }
                    }
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.secondary) }
                if let resultsService, resultsService == service.identifier {
                    ForEach(results) { item in
                        Button(item.title) {
                            tracks.loadEpisode(item, serviceID: resultsService)
                            model.state.settings.showDanmaku = true
                            dismiss()
                        }.disabled(tracks.loading)
                    }
                }
            } else {
                NavigationLink("配置弹幕服务") { CommentsConfiguration(model: model) }
            }
        }
        .navigationTitle("搜索弹幕")
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let work = model.catalog.work(for: fileID), work.category.canSearchComments {
                title = work.title
                episode = work.parts.first(where: { $0.id == fileID })?.episode.map(String.init) ?? ""
            }
        }
        .task(id: query) {
            guard let service, query != nil else { return }
            busy = true
            results = []
            error = nil
            defer { busy = false }
            do {
                let matches = try await service.search(title, episode: episode)
                try Task.checkCancellation()
                resultsService = service.identifier
                results = matches
                if matches.isEmpty { error = L("没有匹配的剧集") }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct CommentsConfiguration: View {
    @ObservedObject var model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var appID = ""
    @State private var secret = ""
    @State private var autoLoad = false
    @State private var error: String?
    @State private var initial = true

    private var valid: Bool {
        if !host.trimmed.isEmpty { return MetadataServices.resource(host) != nil }
        if CommentService.bundled != nil { return true }
        return (!autoLoad && appID.trimmed.isEmpty && secret.trimmed.isEmpty) ||
               (!appID.trimmed.isEmpty && !secret.trimmed.isEmpty)
    }
    var body: some View {
        Form {
            Section {
                if CommentService.bundled != nil {
                    LabeledContent("当前凭据") {
                        if host.trimmed.isEmpty { Text("应用内置") }
                        else { Text("兼容服务") }
                    }
                } else {
                    TextField("App ID", text: $appID)
                    SecureField("App Secret", text: $secret)
                }
                Link("弹弹play 开放平台", destination: URL(string: "https://doc.dandanplay.com/")!)
            } header: { Text("弹弹play") } footer: {
                if CommentService.bundled == nil {
                    Text("请使用自己的应用凭据。凭据存放于钥匙串。")
                }
            }
            Section {
                TextField("HTTPS 地址", text: $host).keyboardType(.URL)
            } header: { Text("兼容服务") } footer: {
                Text("设置兼容服务后只向该地址查询，不会向它发送弹弹play 凭据。")
            }
            Section {
                Toggle("自动加载弹幕", isOn: $autoLoad)
            } footer: {
                Text("只查询已配对的作品。会将片名和集数发送到所选服务，跳过未分类和成人影片。")
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("弹幕服务")
        .onAppear {
            guard initial, let keys = model.native?.keys else { return }
            initial = false
            appID = keys.appID
            secret = keys.appSecret
            host = keys.danmaku
            autoLoad = model.state.settings.loadDanmaku
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard let native = model.native else { return }
                    var keys = native.keys
                    let oldID = try? CommentService(keys: keys).identifier
                    keys.danmaku = host.trimmed
                    keys.appID = appID.trimmed
                    keys.appSecret = secret.trimmed
                    do {
                        try native.saveKeys(keys)
                        if oldID != (try? CommentService(keys: keys).identifier) {
                            model.state.notes.clearLegacyEpisodes()
                        }
                        model.state.settings.loadDanmaku = autoLoad
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.disabled(!valid)
            }
        }
    }
}
#endif
