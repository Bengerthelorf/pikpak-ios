import SwiftUI
#if os(iOS)
import AVFoundation
#endif

struct PlayerSettings: View {
    @ObservedObject var model: Workspace
    static let speeds = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static func speedText(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) + "×" : String(value) + "×"
    }
    var body: some View {
        Form {
            Section("播放") {
                Toggle("优先播放离线文件", isOn: $model.state.settings.prefersOffline)
                Toggle("自动连播", isOn: $model.autoplay)
                Picker("默认画质", selection: $model.quality) {
                    ForEach(MediaSource.resolutions, id: \.self) { height in
                        Text(height == 0 ? L("原画") : "\(height)p").tag(height)
                    }
                }
                Picker("播放速度", selection: $model.state.settings.playbackSpeed) {
                    ForEach(Self.speeds, id: \.self) { speed in
                        Text(PlayerSettings.speedText(speed)).tag(speed)
                    }
                }
                Picker("播放网速", selection: $model.state.settings.speedDisplay) {
                    ForEach(SpeedDisplay.allCases) { mode in Text(mode.title).tag(mode) }
                }
                #if os(iOS)
                if !model.example {
                    Toggle("允许后台播放", isOn: $model.state.settings.backgroundAudio)
                        .disabled(model.native?.accounts?.requiresUnlock == true)
                        .onChange(of: model.state.settings.backgroundAudio) { model.native?.player.applyAudioPolicy() }
                    if model.native?.accounts?.requiresUnlock == true {
                        Text("已开启应用锁，进入后台时会暂停播放。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("同步 PikPak 播放进度", isOn: $model.state.settings.syncProgress)
                        .disabled(model.native?.client.hasSubject != true)
                    if model.state.settings.syncProgress && model.native?.client.hasSubject == true {
                        Stepper(value: $model.state.settings.pagesPerScan, in: 1...20) {
                            LabeledContent("续播查询上限", value: String(model.state.settings.pagesPerScan * 100) + " " + L("条记录"))
                        }
                    }
                }
                #endif
            }
            Section {
                Picker("视频控制", selection: $model.state.settings.playbackInterface) {
                    ForEach(PlaybackInterface.allCases) { style in Text(style.title).tag(style) }
                }
                #if os(iOS)
                if model.example && !model.showingPlayer {
                    if model.pendingTrial != nil {
                        HStack {
                            ProgressView()
                            Spacer()
                            Button("取消") { model.pendingTrial = nil }
                        }
                    } else {
                        Button("播放测试片段", systemImage: "film") { model.playExampleClip() }
                            .accessibilityIdentifier("trial-lake")
                        Button("用本机视频试播", systemImage: "play.rectangle") {
                            model.picker = .trial
                            model.importing = true
                        }
                    }
                }
                #endif
            } footer: {
                Text(model.state.settings.playbackInterface.summary)
                #if os(iOS)
                if model.example && !model.showingPlayer {
                    Text("内置片段是 30 秒的无声视频，可用来对比两种控制方式。")
                    Text("可选择 MP4、MOV 或 M4V 视频。试播不会上传文件，也不会记录观看历史。")
                }
                #endif
            }
            GesturePreferences(model: model)
            VideoPreferences(options: $model.state.settings)
            Section("字幕与弹幕") {
                Toggle("自动加载同名字幕", isOn: $model.state.settings.loadSubtitles)
                NavigationLink("字幕与弹幕样式") { CaptionStyle(model: model) }
                #if os(iOS)
                if !model.example {
                    NavigationLink("弹幕服务") { CommentsConfiguration(model: model) }
                }
                #endif
            }
        }.navigationTitle("播放器")
    }
}

struct GesturePreferences: View {
    @ObservedObject var model: Workspace
    var body: some View {
        Section("扩展控制手势") {
            Picker("双击跳转", selection: $model.state.settings.seekSeconds) {
                ForEach([5,10,15,30,45,60,90], id: \.self) { seconds in
                    Text(String(seconds) + " " + L("秒")).tag(seconds)
                }
            }
            Picker("长按加速", selection: $model.state.settings.longPressSpeed) {
                ForEach([1.5,2,2.5,3,4], id: \.self) { speed in Text(PlayerSettings.speedText(speed)).tag(speed) }
            }
            Text("双击左右两侧跳转，长按加速。左侧上下滑动调亮度，右侧调音量。从中间下滑可收起播放器。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct VideoPreferences: View {
    @Binding var options: AppPreferences
    var body: some View {
        Section("本机画面处理") {
            VideoOutputPicker(height: $options.outputHeight)
            NavigationLink("按片源分辨率设置") { VideoRoutes(options: $options) }
            Picker("画面增强", selection: $options.filter) {
                ForEach(VideoFilter.allCases) { method in Text(method.title).tag(method) }
            }
            if options.filter == .automatic {
                Text("根据编码、码率、播放速度和画面尺寸分配处理能力。持续丢帧时暂停补帧，稳定后恢复。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if options.filter != .off {
                Parameter(label: options.filter == .animation ? "Anime4K CNN" : "MuLUT", value: $options.strength)
            }
            Parameter(label: L("锐化"), value: $options.sharpening)
            Picker("运动补帧", selection: $options.interpolation) {
                Text("关闭").tag(1)
                Text("2×").tag(2)
                Text("3×").tag(3)
                Text("4×").tag(4)
            }
            .accessibilityIdentifier("settings-interpolation")
            Text("本机处理不改变网络片源。补帧适用于 1080p 及以下的 SDR 视频，受屏幕刷新率和设备性能限制。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct CaptionStyle: View {
    @ObservedObject var model: Workspace
    var body: some View {
        Form {
            CaptionExample(settings: model.state.settings)
                #if os(iOS)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                #endif
            Section("字幕") {
                Parameter(label: L("字号"), value: $model.state.settings.subtitlesSize, range: 11...50, step: 1)
                Picker("位置", selection: $model.state.settings.captions.placement) {
                    ForEach(CaptionPosition.allCases) { value in Text(value.title).tag(value) }
                }.pickerStyle(.segmented)
                Picker("字幕样式", selection: $model.state.settings.captions.style) {
                    ForEach(CaptionTreatment.allCases) { value in Text(value.title).tag(value) }
                }.pickerStyle(.segmented)
                let position = model.state.settings.captions.placement
                if position != .raised {
                    Parameter(label: position == .top ? L("顶部距离") : L("底部距离"),
                              value: $model.state.settings.subtitlesMargin, range: 0...80, step: 1, unit: "%")
                }
            }
            Section {
                Picker("首选语言", selection: $model.state.settings.captions.language) {
                    ForEach(CaptionLanguage.allCases) { value in Text(value.title).tag(value) }
                }
                Picker("外挂字幕编码", selection: $model.state.settings.captions.encoding) {
                    ForEach(CaptionEncoding.allCases) { value in Text(value.title).tag(value) }
                }
                #if os(iOS)
                offsetSetting(L("第一字幕延迟"), value: $model.state.settings.captions.delay)
                offsetSetting(L("第二字幕延迟"), value: $model.state.settings.captions.secondDelay)
                #endif
            } footer: {
                Text("首选语言用于自动选择字幕。编码和样式适用于外挂字幕，内嵌字幕使用系统样式。")
            }
            Section("弹幕") {
                Toggle("显示弹幕", isOn: $model.state.settings.showDanmaku)
                Parameter(label: L("字号"), value: $model.state.settings.danmakuSize, range: 12...42, step: 1)
                Parameter(label: L("不透明度"), value: $model.state.settings.danmakuOpacity, range: 0.15...1)
                Parameter(label: L("显示区域"), value: $model.state.settings.danmakuCoverage, range: 0.1...1)
                Parameter(label: L("横穿屏幕时间"), value: $model.state.settings.danmakuSeconds, range: 3...24, step: 1, unit: L("秒"))
                #if os(iOS)
                NavigationLink("屏蔽词") { MutedWords(model: model) }
                #endif
            }
            Section("弹幕类型") {
                Toggle("滚动弹幕", isOn: $model.state.settings.visibility.scrolling)
                Toggle("顶部弹幕", isOn: $model.state.settings.visibility.top)
                Toggle("底部弹幕", isOn: $model.state.settings.visibility.bottom)
            }.disabled(!model.state.settings.showDanmaku)
        }.navigationTitle("字幕与弹幕样式")
    }

    #if os(iOS)
    private func offsetSetting(_ label: String, value: Binding<Double>) -> some View {
        let formatted = value.wrappedValue.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))
        return Stepper(label + " " + formatted + " " + L("秒"), value: value, in: -600...600, step: 0.1)
            .monospacedDigit()
    }
    #endif
}

private struct Parameter: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step = 0.05
    var unit = ""
    private var title: String {
        range.upperBound <= 1 ? String(Int((100 * value).rounded())) + "%" : String(Int(value.rounded())) + unit
    }
    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(label)
                Spacer()
                Text(title).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(label).accessibilityValue(title)
        }
    }
}

#if os(iOS)
private struct MutedWords: View {
    @ObservedObject var model: Workspace
    @State private var pending = ""
    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("屏蔽词", text: $pending).onSubmit(add)
                    Button("添加", action: add)
                        .disabled(pending.trimmed.isEmpty || model.state.settings.mutedWords.contains(pending.trimmed))
                }
            } footer: { Text("含有任一屏蔽词的弹幕将不再显示。") }
            ForEach(model.state.settings.mutedWords, id: \.self) { Text(verbatim: $0) }
                .onDelete { model.state.settings.mutedWords.remove(atOffsets: $0) }
        }.navigationTitle("屏蔽词")
    }
    private func add() {
        let word = String(pending.trimmed.prefix(100))
        guard !word.isEmpty, !model.state.settings.mutedWords.contains(word) else { return }
        model.state.settings.mutedWords.append(word)
        pending = ""
    }
}

struct QualityScreen: View {
    @ObservedObject var model: Workspace
    @ObservedObject var player: PlayerSession
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: String?
    @State private var remember = false

    var body: some View {
        Form {
            if !player.local {
                Section("片源画质") {
                    ForEach(player.sources) { source in
                        Button {
                            chosen = source.id
                        } label: {
                            HStack {
                                Text(source.title)
                                if !source.available {
                                    Text(source.requiresQuota ? L("需要流量额度") : L("暂不可用")).font(.caption)
                                }
                                Spacer()
                                if (chosen ?? player.source?.id) == source.id {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!source.available)
                    }
                    Toggle("设为默认播放画质", isOn: $remember)
                }
            }
            if let edge = player.shortEdge {
                CurrentVideoRoute(options: $model.state.settings, input: edge)
            }
            VideoPreferences(options: $model.state.settings)
            if player.usesSystemControls && player.videoOptions.needsVideoProcessing {
                Section {
                    Button("使用扩展控制") { player.temporaryInterface = .extended }
                } footer: {
                    Text("当前使用系统输出。切换到扩展控制即可应用本机画面处理。")
                }
            } else if !player.usesSystemControls, let message = player.effectStatus {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("画质")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    if !player.local, let source = player.sources.first(where: { $0.id == (chosen ?? player.source?.id) }) {
                        player.select(source, remember: remember)
                    }
                    dismiss()
                }
            }
        }
    }
}

struct PlayerInformation: View {
    @AppStorage(VideoDiagnostics.showSource) private var source = false
    @AppStorage(VideoDiagnostics.showCounters) private var statistics = false
    @ObservedObject var player: PlayerSession
    var body: some View {
        Form {
            Section("正在播放") {
                Text(player.item?.name ?? "")
                LabeledContent("片源画质", value: player.source?.title ?? "—")
                if player.videoSize != .zero {
                    LabeledContent("视频尺寸", value: "\(Int(player.videoSize.width)) × \(Int(player.videoSize.height))")
                    LabeledContent("动态范围", value: player.isHDR ? "HDR" : "SDR")
                }
                if player.frameRate > 0 {
                    LabeledContent("帧率", value: player.frameRate.formatted(.number.precision(.fractionLength(0...2))) + " fps")
                }
                if let codec = player.videoCodec { LabeledContent("视频编码", value: codec) }
                if let rate = player.bitrateDescription { LabeledContent("码率", value: rate) }
                if player.item?.kind == .video {
                    LabeledContent("显示与插帧", value: player.surfaceDescription)
                    if let drops = player.droppedFrames { LabeledContent("丢帧", value: String(drops)) }
                }
                if !player.usesSystemControls, let message = player.effectStatus { LabeledContent("本机画面处理", value: message) }
            }
            if !player.local {
                Section("网络") {
                    LabeledContent("下载速度", value: Display.bytes(player.bytesPerSecond) + "/s")
                    if let log = player.engine.currentItem?.accessLog()?.events.last {
                        LabeledContent("已传输", value: Display.bytes(log.numberOfBytesTransferred))
                    }
                    if let duration = player.bufferDescription { LabeledContent("缓冲", value: duration) }
                }
            }
            if player.item?.kind == .video {
                Section {
                    Toggle("显示片源信息", isOn: $source)
                    Toggle("显示播放统计", isOn: $statistics)
                } header: {
                    Text("画面叠加")
                } footer: {
                    Text("启用 Metal 画面处理时显示实际提交帧率与显示回调频率。系统输出仅显示屏幕上限。")
                }
            }
        }.navigationTitle("播放信息")
    }
}
#endif
