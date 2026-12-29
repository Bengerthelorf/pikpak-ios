import SwiftUI
#if os(iOS)
import AVKit
#endif

extension View {
    @MainActor
    func libraryPreview(model: Workspace, file: Binding<CloudItem?>, pending: Binding<CloudItem?>) -> some View {
        sheet(item: file, onDismiss: {
            guard let requested = pending.wrappedValue else { return }
            pending.wrappedValue = nil
            guard let work = model.catalog.work(for: requested.id),
                  model.libraryVisibility.offers(work.category),
                  let current = work.parts.first(where: { $0.id == requested.id }) else { return }
            model.play(current.file)
        }) { item in
            LibraryClip(model: model, file: item, dismiss: { file.wrappedValue = nil }, play: {
                pending.wrappedValue = item
                file.wrappedValue = nil
            })
        }
    }
}

/// A review does not start a playback session or write to history. Full
/// playback is requested only once the sheet finishes dismissing.
struct LibraryClip: View {
    @ObservedObject var model: Workspace
    let file: CloudItem
    let dismiss: () -> Void
    let play: () -> Void

    #if os(iOS)
    @Environment(\.scenePhase) private var phase
    @StateObject private var preview = ClipSession()
    #else
    @State private var elapsed = 0
    @State private var run = 0
    #endif

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    media
                    VStack(alignment: .leading, spacing: 7) {
                        Text(model.displayName(file)).font(.title2.bold())
                        Text(file.name).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button(action: play) {
                        Label("播放正片", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }.primaryActionStyle().controlSize(.large)
                    information.font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }
            .navigationTitle("片段预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: dismiss) }
            }
        }
        #if os(iOS)
        .onAppear { preview.start(file, model: model) }
        .onDisappear { preview.stop() }
        .onChange(of: phase) {
            if phase != .active { preview.stop() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder private var media: some View {
        #if os(iOS)
        ZStack {
            Color.black
            ClipVideo(player: preview.player)
            if preview.loading {
                ProgressView().controlSize(.large).tint(.white)
            } else if preview.finished {
                if let reason = preview.failure {
                    Label(reason, systemImage: "film").padding().foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                } else {
                    Button("重新预览", systemImage: "arrow.counterclockwise") {
                        preview.restart(file, model: model)
                    }.primaryActionStyle()
                }
            }
        }
        .aspectRatio(16/9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityLabel("静音片段")
        #else
        Artwork(file: file, example: true, radius: 16, width: 322, height: 192)
            .aspectRatio(1.68, contentMode: .fit)
        HStack(spacing: 12) {
            ProgressView(value: Double(elapsed), total: Double(ClipPolicy.seconds))
            if elapsed == ClipPolicy.seconds {
                Button("重新预览") { elapsed = 0; run += 1 }
            } else {
                Text(String(elapsed) + " / " + String(ClipPolicy.seconds) + " s")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }.task(id: run) {
            for step in 1...ClipPolicy.seconds {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                elapsed = step
            }
        }
        #endif
    }

    @ViewBuilder private var information: some View {
        #if os(iOS)
        if model.example { Text("示例空间使用内置无声视频。预览不影响观看进度。") }
        else { Text("静音预览前 12 秒，最多读取 8 MiB。预览不影响观看进度。") }
        #else
        Text("此处演示 12 秒预览的操作和计时。iOS 应用会播放静音片段。")
        #endif
    }
}

#if os(iOS)
private struct ClipVideo: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let view = AVPlayerViewController()
        view.updatesNowPlayingInfoCenter = false
        view.showsPlaybackControls = false
        view.allowsPictureInPicturePlayback = false
        view.requiresLinearPlayback = true
        view.player = player
        return view
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player = nil
    }
}

@MainActor
private final class ClipSession: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var loading = false
    @Published private(set) var finished = false
    @Published private(set) var failure: String?
    private var loader: StreamLoader?
    private var generation = UUID()
    private var reading: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var itemObserver: NSKeyValueObservation?
    private var ended: NSObjectProtocol?
    private var failed: NSObjectProtocol?

    init() {
        player.isMuted = true
        player.volume = 0
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .pause
    }

    func restart(_ file: CloudItem, model: Workspace) {
        if let item = player.currentItem, item.status == .readyToPlay, failure == nil {
            finished = false
            let token = generation
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
                Task { @MainActor in
                    guard let self, done, self.generation == token else { return }
                    self.player.play()
                    self.limit(token)
                }
            }
        } else { start(file, model: model) }
    }

    func start(_ file: CloudItem, model: Workspace) {
        stop()
        failure = nil
        loading = true
        finished = false
        let token = generation
        limit(token)
        reading = Task { [weak self] in
            guard let self else { return }
            do {
                let current: AVPlayerItem
                if model.example {
                    guard let url = Bundle.main.url(forResource: "Lake", withExtension: "mp4") else {
                        throw PikError.unavailable
                    }
                    current = AVPlayerItem(url: url)
                } else {
                    guard let service = model.native, !service.closed, service.accounts?.locked == false,
                          service.accounts?.current === model else { throw PikError.ownerChanged }
                    if let url = service.transfers.downloaded(file.id) {
                        current = AVPlayerItem(asset: AVURLAsset(url: url, options: [
                            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
                        ]))
                    } else {
                        let info = try await service.client.details(file.id)
                        try Task.checkCancellation()
                        guard token == self.generation, !service.closed, service.accounts?.current === model,
                              service.accounts?.locked == false,
                              let candidate = ClipPolicy.choose(info.sources, for: file) else { throw PikError.unavailable }
                        let stream = try await ClipStream.open(candidate, file: file)
                        guard !Task.isCancelled, token == self.generation, !service.closed,
                              service.accounts?.current === model, service.accounts?.locked == false else {
                            await stream.close()
                            throw CancellationError()
                        }
                        let loader = StreamLoader(clip: stream)
                        self.loader = loader
                        current = loader.makeItem()
                    }
                }
                guard token == self.generation, !Task.isCancelled else { return }
                self.install(current, token: token)
            } catch {
                if token == self.generation && !Task.isCancelled { self.unavailable() }
            }
        }
    }

    private func install(_ item: AVPlayerItem, token: UUID) {
        item.forwardPlaybackEndTime = CMTime(seconds: Double(ClipPolicy.seconds), preferredTimescale: 600)
        item.preferredForwardBufferDuration = 2
        player.replaceCurrentItem(with: item)
        itemObserver = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
            Task { @MainActor in
                guard let self, self.generation == token, let item, self.loading else { return }
                switch item.status {
                case .readyToPlay:
                    self.loading = false
                    self.player.play()
                case .failed: self.unavailable()
                default: break
                }
            }
        }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                        object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.expiry?.cancel()
                self.player.pause()
                self.finished = true
            }
        }
        failed = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                                         object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if self?.generation == token { self?.unavailable() }
            }
        }
    }

    private func limit(_ token: UUID) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(ClipPolicy.deadline)) } catch { return }
            guard let self, self.generation == token, !self.finished else { return }
            if self.player.currentTime().seconds >= 0.1 { self.stop() }
            else { self.unavailable() }
        }
    }

    private func unavailable() {
        stop()
        failure = L("此片源无法预览，可以打开正片。")
    }

    func stop() {
        generation = UUID()
        expiry?.cancel()
        reading?.cancel()
        reading = nil
        itemObserver?.invalidate()
        itemObserver = nil
        if let ended { NotificationCenter.default.removeObserver(ended) }
        if let failed { NotificationCenter.default.removeObserver(failed) }
        ended = nil
        failed = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        loader?.cancel()
        loader = nil
        loading = false
        finished = true
    }
}
#endif
