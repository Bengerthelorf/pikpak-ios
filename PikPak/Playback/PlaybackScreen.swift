#if os(iOS)
import AVKit
import SwiftUI

private enum PlayerPanel: String, Identifiable {
    case tracks, quality, queue, marks, preferences, information, export, externalPlayer
    var id: Self { self }
}

struct PlaybackScreen: View {
    @ObservedObject var model: Workspace
    @ObservedObject var player: PlayerSession
    @State private var controls = true
    @State private var locked = false
    @State private var editing = false
    @State private var panel: PlayerPanel?
    @State private var feedback: String?
    @State private var hideControls: Task<Void, Never>?
    @State private var hideFeedback: Task<Void, Never>?
    @GestureState private var holding = false
    @GestureState private var magnification: CGFloat = 1
    private var scale: Double { VideoTelemetry.zoom(player.zoom, by: Double(magnification)) }
    @State private var drag: DragMode?
    @State private var dragPosition: Double?
    @State private var originalBrightness: CGFloat?
    @State private var screen: UIScreen?
    @State private var oldIdleSetting = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.verticalSizeClass) private var vertical

    private enum DragMode {
        case volume(Float), brightness(CGFloat), time(Double), collapse
    }

    private var video: Bool { player.item?.kind == .video }
    private var visible: Bool { controls || voiceOver || !video || player.error != nil }
    private var showSpeed: Bool {
        guard !player.local else { return false }
        switch player.settings.speedDisplay {
        case .automatic: return visible || player.buffering
        case .always: return true
        case .never: return false
        }
    }

    private var system: Bool { player.usesSystemControls }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if system { systemView } else { extendedView }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden((!system && !visible) || vertical == .compact)
        .persistentSystemOverlays(system || visible ? .automatic : .hidden)
        .interactiveDismissDisabled()
        .sheet(item: $panel, onDismiss: { reveal() }) { page in
            NavigationStack {
                presented(page)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { panel = nil }
                        }
                    }
            }
            .environment(\.imageStorage, model.native?.images)
            .foregroundStyle(.primary)
            .tint(Color.accentColor)
            .buttonStyle(.automatic)
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .onAppear {
            oldIdleSetting = UIApplication.shared.isIdleTimerDisabled
            updateIdleTimer()
            reveal()
        }
        .onChange(of: model.state.settings.playbackInterface) { player.temporaryInterface = nil }
        .onChange(of: model.state.settings.captions.encoding) { _, encoding in player.tracks.updateEncoding(encoding) }
        .onChange(of: system) {
            locked = false
            editing = false
            drag = nil
            dragPosition = nil
            resetBrightness()
            player.boost(false)
            reveal()
        }
        .onChange(of: player.playing) { updateIdleTimer(); reveal() }
        .onChange(of: player.item?.id) { panel = nil; reveal() }
        .onChange(of: player.message) {
            if let message = player.message { flash(message); player.message = nil }
        }
        .onChange(of: phase) {
            if phase != .active { resetBrightness(); player.boost(false); drag = nil; dragPosition = nil }
            if phase == .background && player.isTrial { player.pause() }
            updateIdleTimer()
        }
        .onDisappear {
            resetBrightness()
            hideFeedback?.cancel()
            hideControls?.cancel()
            player.boost(false)
            UIApplication.shared.isIdleTimerDisabled = oldIdleSetting
        }
    }

    private var systemView: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SystemVideo(player: player, model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if noticesVisible {
                    notice.padding(.horizontal, 18).padding(.vertical, 8)
                } else if let feedback {
                    Text(feedback).font(.callout).padding(8)
                }
            }
            .background(Color.black)
            .navigationTitle(player.item.map { model.displayName($0) } ?? L("正在播放"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(player.isTrial ? L("完成") : L("收起播放器"),
                           systemImage: player.isTrial ? "xmark" : "chevron.down") { collapse() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { panel = .quality } label: {
                        VStack(spacing: 0) {
                            Text(player.source?.title ?? L("画质")).lineLimit(1)
                            if showSpeed { speedView }
                        }
                    }.accessibilityLabel("画质")
                    Menu("更多播放选项", systemImage: "ellipsis") {
                        switchControls
                        Button("音轨、字幕与弹幕", systemImage: "captions.bubble") { panel = .tracks }
                        Button("书签与跳过", systemImage: "bookmark") { panel = .marks }
                        if !player.isTrial { Button("播放队列", systemImage: "list.bullet") { panel = .queue } }
                        if player.nextFile != nil { Button("下一项", systemImage: "forward.end") { player.advance() } }
                        Button("设为默认播放速度") { player.setSpeed(player.speed, remember: true) }
                        if player.local && !player.isTrial { Button("导出截图或片段", systemImage: "scissors") { panel = .export } }
                        commonOptions
                    }
                    .accessibilityIdentifier("avkit-options")
                }
            }
        }
        .tint(.white)
    }

    private var switchControls: some View {
        Button(system ? L("使用扩展控制") : L("使用系统控制"), systemImage: "play.rectangle") {
            player.temporaryInterface = system ? .extended : .system
        }
        .accessibilityIdentifier("switch-playback-interface")
        .disabled(player.inPicture || player.error != nil)
    }

    private var noticesVisible: Bool {
        !locked && panel == nil && !player.repeating && (player.skipping.notice != nil || player.upcoming != nil)
    }

    private var notice: some View {
        PlaybackNotice(notice: player.skipping.notice, upcoming: player.upcoming,
            undo: { player.undoSkip($0) },
            expire: { id in if player.skipping.notice?.id == id { player.skipping.notice = nil } },
            cancel: { player.cancelAdvance() })
    }

    private var extendedView: some View {
        ZStack {
            background
            if video && !player.external && !player.inPicture {
                TimelineOverlay(player: player, tracks: player.tracks, model: model, controls: visible && !locked)
            }
            if visible && !locked && video {
                LinearGradient(colors: [.black.opacity(0.68), .clear, .clear, .black.opacity(0.72)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea().allowsHitTesting(false)
            }
            gestures
            if video && !player.external && !player.inPicture && panel == nil && !locked {
                VideoDiagnostics(player: player)
                    .padding(.leading, 16).padding(.top, visible ? 68 : 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            }
            if visible && !locked {
                controlsView
            } else if visible {
                Button { locked = false; reveal() } label: {
                    Image(systemName: "lock.fill").frame(width: 34, height: 34)
                }
                .transportButtonStyle()
                .accessibilityLabel("解锁控制栏")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding()
            }
            if !visible && player.buffering { ProgressView().controlSize(.large) }
            if !visible && showSpeed {
                speedView.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding()
            }
            if noticesVisible {
                notice
                    .frame(maxWidth: 440).floatingPanel()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.horizontal, 20).padding(.top, visible ? 64 : 12)
            } else if let text = magnification != 1 ? zoomText : (feedback ?? (player.rateBoost ? rate(player.currentRate) : nil)) {
                Text(text).font(.callout.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 18).frame(minHeight: 44).floatingPanel()
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 60)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .tint(.white)
    }

    @ViewBuilder private func presented(_ page: PlayerPanel) -> some View {
        switch page {
        case .queue: QueueScreen(model: model)
        case .tracks: TrackScreen(model: model, player: player, tracks: player.tracks)
        case .quality: QualityScreen(model: model, player: player)
        case .marks: PlaybackMarks(model: model, player: player)
        case .preferences: PlayerSettings(model: model)
        case .information: PlayerInformation(player: player)
        case .export: LocalVideoExport(player: player)
        case .externalPlayer: PlaybackHandoff(model: model, player: player)
        }
    }

    @ViewBuilder private var background: some View {
        if video {
            VideoSurface(player: player, tracks: player.tracks, model: model, screen: $screen)
                .scaleEffect(CGFloat(scale)).clipped()
                .ignoresSafeArea().allowsHitTesting(false)
            if player.external || player.inPicture {
                Label(player.external ? "AirPlay" : L("画中画"), systemImage: player.external ? "airplayvideo" : "pip")
                    .font(.title3).offset(y: -62)
            }
        } else if let file = player.item {
            ZStack {
                Color(white: 0.08).ignoresSafeArea()
                Artwork(file: file, url: model.artwork(file), example: false, radius: 22)
                    .aspectRatio(1, contentMode: .fit).frame(maxWidth: 360, maxHeight: 360)
                    .shadow(color: .black.opacity(0.4), radius: 32)
            }.padding(32).allowsHitTesting(false)
        }
    }

    private var gestures: some View {
        GeometryReader { geo in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { point in
                    guard !locked else { reveal(); return }
                    if point.x < geo.size.width * 0.36 { skip(-1) }
                    else if point.x > geo.size.width * 0.64 { skip(1) }
                    else { player.toggle() }
                }
                .onTapGesture {
                    if visible { controls = false } else { reveal() }
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.38, maximumDistance: 14)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .updating($holding) { value, state, _ in
                            if case .second(true, _) = value { state = true }
                        }
                )
                .onChange(of: holding) {
                    if !holding { player.boost(false) }
                    else if !locked && drag == nil && player.playing {
                        player.boost(true)
                        controls = false
                    }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 18)
                    .onChanged { value in adjust(value, size: geo.size) }
                    .onEnded { value in
                        if let dragPosition, magnification == 1 { player.seek(dragPosition) }
                        if case .collapse = drag, value.translation.height > 72 { collapse() }
                        drag = nil
                        dragPosition = nil
                    })
                .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in
                    if !locked && video { state = value.magnification }
                }.onEnded { value in
                    guard !locked && video else { return }
                    player.zoom = VideoTelemetry.zoom(player.zoom, by: Double(value.magnification))
                    flash(L("缩放") + " " + String(Int((player.zoom * 100).rounded())) + "%")
                })
                .onChange(of: magnification != 1) {
                    if magnification != 1 { drag = nil; dragPosition = nil; player.boost(false) }
                }
                .accessibilityHidden(true)
        }
    }

    private func adjust(_ input: DragGesture.Value, size: CGSize) {
        guard !locked, !holding, magnification == 1, !player.rateBoost, size.width > 0, size.height > 0 else { return }
        let change = input.translation
        if drag == nil {
            if abs(change.width) > abs(change.height) { drag = .time(player.position) }
            else if input.startLocation.x > size.width * 0.68 { drag = .volume(player.engine.volume) }
            else if input.startLocation.x < size.width * 0.32, let screen {
                originalBrightness = originalBrightness ?? screen.brightness
                drag = .brightness(screen.brightness)
            } else { drag = .collapse }
        }
        let offset = change.height * 1.45 / size.height
        switch drag {
        case .time(let time):
            let target = min(player.duration, max(0, time + Double(change.width / size.width) * min(180, player.duration)))
            dragPosition = target
            flash(Display.duration(target))
        case .brightness(let saved):
            let value = min(max(saved - offset, 0.03), 1)
            screen?.brightness = value
            flash(L("亮度") + " \(Int(value * 100))%")
        case .volume(let saved):
            let value = min(max(saved - Float(offset), 0), 1)
            player.engine.volume = value
            flash(L("音量") + " \(Int(value * 100))%")
        default: break
        }
    }

    private var controlsView: some View {
        VStack(spacing: vertical == .compact ? 0 : 10) {
            header
            Spacer(minLength: 0)
            if let error = player.error {
                VStack(spacing: 12) {
                    Text(error).multilineTextAlignment(.center).font(.callout).lineLimit(3)
                    Button("重试") { player.retry() }.buttonStyle(.bordered)
                }.padding(.horizontal)
            } else {
                transport
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                PlaybackProgress(position: dragPosition ?? player.position, duration: player.duration,
                                 editingChanged: { newValue in editing = newValue; reveal() }) { player.seek($0) }
                    .disabled(player.duration <= 0)
                bottomBar
            }.frame(maxWidth: 860)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, vertical == .compact ? 6 : 12)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { collapse() } label: {
                Image(systemName: player.isTrial ? "xmark" : "chevron.down").frame(width: 32, height: 32)
            }
                .transportButtonStyle()
                .accessibilityLabel(player.isTrial ? L("完成") : L("收起播放器"))
            VStack(alignment: .leading, spacing: 2) {
                if let file = player.item {
                    Text(model.displayName(file)).font(.headline).lineLimit(1)
                    if let work = model.catalog.work(for: file.id), work.title != model.displayName(file) {
                        Text(work.title).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 1) {
                if video {
                    Button {
                        panel = .quality
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "slider.horizontal.3")
                            Text(player.source?.title ?? L("画质")).lineLimit(1)
                        }.font(.subheadline.weight(.medium))
                    }
                }
                if showSpeed { speedView }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            Menu {
                if let _ = player.nextFile {
                    Button("下一项", systemImage: "forward.end") { player.advance() }
                }
                if video {
                    switchControls
                    Button(player.isZoomed ? L("适应屏幕") : L("填充屏幕"), systemImage: "arrow.up.left.and.arrow.down.right") {
                        player.isZoomed.toggle()
                        player.zoom = 1
                    }
                    if player.zoom > 1 {
                        Button("重置缩放", systemImage: "arrow.counterclockwise") { player.zoom = 1 }
                    }
                    Menu("屏幕方向", systemImage: "rotate.right") {
                        Button("横屏", systemImage: "rectangle") { rotate(.landscape) }
                        Button("竖屏", systemImage: "rectangle.portrait") { rotate(.portrait) }
                    }
                    if player.pip != nil && player.services?.accounts?.requiresUnlock == false { Button("画中画", systemImage: "pip.enter") { player.togglePicture() } }
                    if player.local && !player.isTrial { Button("导出截图或片段", systemImage: "scissors") { panel = .export } }
                    Button("锁定控制栏", systemImage: "lock") { locked = true; controls = false }
                }
                commonOptions
            } label: { Image(systemName: "ellipsis").frame(width: 32, height: 32) }
            .transportButtonStyle()
            .accessibilityLabel("更多播放选项")
            .accessibilityIdentifier("extended-options")
        }
    }

    @ViewBuilder private var commonOptions: some View {
        if !player.local && player.source?.available == true {
            Button("使用外部播放器", systemImage: "arrow.up.forward.app") { panel = .externalPlayer }
        }
        SleepMenu(selected: player.sleepMode, choose: player.schedulePause)
        Button("播放信息", systemImage: "info.circle") { panel = .information }
        Button("播放设置", systemImage: "gearshape") { panel = .preferences }
        Button("停止播放", systemImage: "stop", role: .destructive) { player.stop() }
    }

    private var speedView: some View {
        Text(Display.bytes(player.bytesPerSecond) + "/s").monospacedDigit().font(.caption2)
            .foregroundStyle(.secondary).shadow(radius: 1)
    }

    @ViewBuilder private var transport: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 12) { transportControls }
        } else { transportControls }
        #else
        transportControls
        #endif
    }

    private var transportControls: some View {
        HStack(spacing: 20) {
            Button { skip(-1) } label: { stepIcon(back: true) }.accessibilityLabel("后退")
            Button { player.toggle(); reveal() } label: {
                ZStack {
                    if player.buffering { ProgressView().controlSize(.large) }
                    else {
                        Image(systemName: player.ended ? "gobackward" : (player.playing ? "pause.fill" : "play.fill"))
                            .font(.title)
                    }
                }.frame(width: 44, height: 52)
            }.accessibilityLabel(player.playing ? L("暂停") : L("播放"))
            Button { skip(1) } label: { stepIcon(back: false) }.accessibilityLabel("前进")
        }
        .transportButtonStyle()
    }

    private func stepIcon(back: Bool) -> some View {
        let duration = player.settings.seekSeconds
        let suffix = [5,10,15,30,45,60,75,90].contains(duration) ? ".\(duration)" : ""
        return Image(systemName: (back ? "gobackward" : "goforward") + suffix)
            .font(.title2).frame(width: 32, height: 38)
    }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(PlayerSettings.speeds, id: \.self) { speed in
                    Button {
                        player.setSpeed(Float(speed)); reveal()
                    } label: {
                        if player.speed == Float(speed) { Label(rate(player.speed), systemImage: "checkmark") }
                        else { Text(rate(Float(speed))) }
                    }
                }
                Button("设为默认播放速度") { player.setSpeed(player.speed, remember: true) }
            } label: { Text(rate(player.speed)).font(.subheadline.weight(.semibold)).frame(minWidth: 48, minHeight: 44) }
            .accessibilityLabel("播放速度")
            Spacer(minLength: 2)
            Button { panel = .marks } label: { icon(player.repeating ? "repeat.1" : "bookmark") }
                .accessibilityLabel("书签与跳过")
            Spacer(minLength: 2)
            Button { panel = .tracks } label: { icon("captions.bubble") }.accessibilityLabel("音轨、字幕与弹幕")
            Spacer(minLength: 2)
            AirPlayPicker().frame(width: 44, height: 44)
            if !player.isTrial {
                Spacer(minLength: 2)
                Button { panel = .queue } label: { icon("list.bullet") }.accessibilityLabel("播放队列")
            }
        }.padding(.horizontal, 12).frame(minHeight: 48).floatingPanel()
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    private func rate(_ value: Float) -> String { value.formatted(.number.precision(.fractionLength(0...2))) + "×" }

    private var zoomText: String { L("缩放") + " " + String(Int((scale * 100).rounded())) + "%" }

    private func rotate(_ mask: UIInterfaceOrientationMask) {
        guard let scene = player.videoScene else { return }
        scene.requestGeometryUpdate(UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)) { _ in
            Task { @MainActor in flash(L("当前窗口暂时无法旋转。")) }
        }
        reveal()
    }

    private func flash(_ text: String) {
        hideFeedback?.cancel()
        feedback = text
        hideFeedback = Task {
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            feedback = nil
        }
    }
    private func skip(_ multiplier: Int) {
        let seconds = player.settings.seekSeconds * multiplier
        player.seek(player.position + Double(seconds))
        flash((seconds > 0 ? "+" : "") + String(seconds) + " " + L("秒"))
    }
    private func reveal() {
        controls = true
        hideControls?.cancel()
        guard !system, player.playing, !editing, video, panel == nil else { return }
        hideControls = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            if !editing && player.playing && panel == nil { controls = false }
        }
    }
    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = oldIdleSetting || (video && player.playing && phase == .active)
    }
    private func resetBrightness() {
        if let originalBrightness { screen?.brightness = originalBrightness; self.originalBrightness = nil }
    }
    private func collapse() {
        if player.isTrial { player.stop(); return }
        player.checkpoint()
        model.showingPlayer = false
    }
}
#endif
