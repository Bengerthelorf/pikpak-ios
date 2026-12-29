import SwiftUI

struct PlaybackProgress: View {
    let position: Double
    let duration: Double
    var editingChanged: (Bool) -> Void = { _ in }
    var seek: (Double) -> Void
    @State private var target: Double?
    private var value: Double { target ?? position }
    #if os(iOS)
    @State private var precision = 1
    #else
    private var binding: Binding<Double> {
        Binding(get: { min(value, max(1, duration)) }, set: { target = $0 })
    }

    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            PrecisionSlider(position: position, duration: duration, preview: { scrub in
                target = scrub?.position
                precision = scrub?.divisor ?? 1
            }, editing: editingChanged, seek: seek)
            .frame(height: 44)
            #else
            Slider(value: binding, in: 0...max(1, duration)) { editing in
                editingChanged(editing)
                if !editing, let target { seek(target); self.target = nil }
            }
            .accessibilityLabel("播放进度")
            #endif
            HStack {
                Text(Display.duration(value))
                Spacer()
                #if os(iOS)
                if let target {
                    let delta = target - position
                    Text((delta < 0 ? "−" : "+") + Display.duration(abs(delta)) +
                         (precision > 1 ? "  ·  1/" + String(precision) + "×" : ""))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                #endif
                Text("−" + Display.duration(max(0, duration - value)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

struct SamplePlayback: View {
    @ObservedObject var model: Workspace
    let file: CloudItem
    var sharedQuality: Int?
    @State private var seconds: Double = 0
    @State private var playing = false
    @State private var repeating = false
    @State private var sleepMode: SleepMode?
    @State private var skipping = SkipDecision()
    @State private var transition = PlaybackTransition()
    private var workKey: String { model.catalog.work(for: file.id)?.id ?? file.id }
    private var jump: Int { model.state.settings.seekSeconds }
    @State private var speed = 1.0
    @State private var quality = 1080
    @State private var initialized = false
    @Environment(\.dismiss) private var dismiss

    private var duration: Double { model.history.first(where: { $0.id == file.id })?.duration ?? 2880 }

    private var mayAdvance: Bool {
        sharedQuality == nil && transition.canAdvance(autoplay: model.autoplay, repeating: repeating, timer: sleepMode)
    }
    private var upcoming: (CloudItem, Int)? {
        guard playing, mayAdvance, let left = transition.countdown(position: seconds, duration: duration, rate: speed),
              let next = model.following(file) else { return nil }
        return (next, left)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Artwork(file: file, example: true, radius: 18, width: 322, height: 192)
                        .aspectRatio(1.65, contentMode: .fit)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.displayName(file)).font(.title.bold())
                        Text(file.name).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    PlaybackProgress(position: seconds, duration: duration) { seek($0) }
                    if !repeating && (skipping.notice != nil || upcoming != nil) {
                        PlaybackNotice(notice: skipping.notice, upcoming: upcoming, undo: { value in
                            if let origin = skipping.undo(value.id) { seconds = origin }
                        }, expire: { id in
                            if skipping.notice?.id == id { skipping.notice = nil }
                        }, cancel: { transition.cancelled = true })
                    }
                    HStack(spacing: 24) {
                        Button { seek(seconds - Double(jump)) } label: { seekGlyph(reverse: true) }
                            .accessibilityLabel(L("后退") + " " + String(jump) + " " + L("秒"))
                        Button { if seconds >= duration { seek(0) }; playing.toggle() } label: {
                            Image(systemName: playing ? "pause.fill" : "play.fill").font(.title)
                                .frame(width: 40, height: 48)
                        }.accessibilityLabel(playing ? L("暂停") : L("播放"))
                        Button { seek(seconds + Double(jump)) } label: { seekGlyph(reverse: false) }
                            .accessibilityLabel(L("前进") + " " + String(jump) + " " + L("秒"))
                    }
                    .transportButtonStyle()
                    .foregroundStyle(.primary)
                    HStack {
                        Picker("播放速度", selection: $speed) {
                            ForEach(PlayerSettings.speeds, id: \.self) { rate in
                                Text(PlayerSettings.speedText(rate)).tag(rate)
                            }
                        }
                        Spacer()
                        Picker("画质", selection: $quality) {
                            ForEach(MediaSource.resolutions, id: \.self) { height in
                                Text(height == 0 ? L("原画") : "\(height)p").tag(height)
                            }
                        }
                    }.pickerStyle(.menu)
                    HStack(spacing: 20) {
                        SleepMenu(selected: sleepMode) { sleepMode = $0 }
                        if sharedQuality == nil {
                            NavigationLink("播放队列") { QueueScreen(model: model) }
                        }
                    }
                    NavigationLink("书签与跳过") {
                        MarksEditor(model: model, fileID: file.id, workKey: workKey, position: seconds,
                                    duration: duration, repeating: $repeating, cancelled: $skipping.cancelled) { seek($0) }
                    }
                    NavigationLink("本机画面处理") {
                        Form {
                            CurrentVideoRoute(options: $model.state.settings, input: quality == 0 ? (file.name.contains("4K") ? 2160 : 1080) : quality)
                            VideoPreferences(options: $model.state.settings)
                        }.navigationTitle("本机画面处理")
                    }
                    Text("示例模式可试用播放控件，不会连接云盘。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20).frame(maxWidth: 680)
            }
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { save(); dismiss() } }
            }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                seconds = model.history.first(where: { $0.id == file.id })?.resume ?? 0
                quality = sharedQuality ?? model.quality
                speed = model.state.settings.playbackSpeed
            }
            .onDisappear { save() }
            .task(id: sleepMode) {
                guard let seconds = sleepMode?.delay else { return }
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                if !Task.isCancelled { playing = false; sleepMode = nil }
            }
            .task(id: playing) {
                while playing && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    seconds = min(seconds + speed, duration)
                    if sleepMode != .endOfItem, repeating, let loop = model.state.notes.loops[file.id], loop.valid, seconds >= loop.end {
                        seconds = loop.start
                    } else if !repeating, let rule = model.state.notes.skip[workKey],
                              let target = skipping.jump(at: seconds, duration: duration, rule: rule) {
                        seconds = target
                    }
                    if seconds == duration {
                        playing = false
                        if mayAdvance, let next = model.following(file) { model.play(next) }
                        sleepMode = nil
                    }
                }
            }
        }
    }

    @ViewBuilder private func seekGlyph(reverse: Bool) -> some View {
        #if os(iOS)
        Image(systemName: (reverse ? "gobackward." : "goforward.") + String(jump)).font(.title)
            .frame(width: 34, height: 34)
        #else
        Text((reverse ? "−" : "+") + String(jump)).font(.title3.bold()).monospacedDigit()
            .frame(minWidth: 36, minHeight: 36)
        #endif
    }

    private func seek(_ value: Double) {
        let destination = min(duration, max(0, value))
        skipping.seek(from: seconds, to: destination, rule: model.state.notes.skip[workKey] ?? SkipRule())
        seconds = destination
    }

    private func save() {
        guard sharedQuality == nil else { return }
        let value = HistoryEntry(id: file.id, name: file.name, seconds: seconds, duration: duration)
        model.history.removeAll { $0.id == file.id }
        model.history.insert(value, at: 0)
    }
}
