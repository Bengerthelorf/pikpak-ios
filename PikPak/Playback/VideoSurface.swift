#if os(iOS)
import SwiftUI
import AVFoundation
import Metal
import QuartzCore

struct VideoSurface: UIViewRepresentable {
    @ObservedObject var player: PlayerSession
    @ObservedObject var tracks: PlaybackTracks
    @ObservedObject var model: Workspace
    @Binding var screen: UIScreen?
    @Environment(\.scenePhase) private var phase

    func makeUIView(context: Context) -> VideoHost {
        let host = VideoHost()
        host.screenChanged = { [binding = $screen] value in
            DispatchQueue.main.async { binding.wrappedValue = value }
        }
        return host
    }
    func updateUIView(_ view: VideoHost, context: Context) {
        view.configure(player: player, options: player.videoOptions, active: phase == .active,
                       systemCaptions: tracks.subtitleIndex >= 0)
    }
    static func dismantleUIView(_ view: VideoHost, coordinator: ()) { view.releasePlayer() }
}

@MainActor
final class VideoHost: UIView {
    var screenChanged: ((UIScreen?) -> Void)?
    private weak var player: PlayerSession?
    private weak var item: AVPlayerItem?
    private var displayLink: CADisplayLink?
    private let surface = CAMetalLayer()
    private var output: AVPlayerItemVideoOutput?
    private var graph: MetalGraph?
    private var preparing: Task<Void, Never>?
    private var pendingGraph: Task<MetalGraph, Error>?
    private var previous: VideoFrame?
    private var current: VideoFrame?
    private var lastDraw: Stamp?
    private var options = AppPreferences()
    private var enabled = false
    private var canUseOutput = false
    private var generation = UUID()
    private var failed = false
    private var reduced = false
    private var late = 0
    private var health = RenderHealth()
    private var message: String?
    private var lastFrameReceipt: CFTimeInterval?
    private var checks = 0
    private var meter = FrameRateSamples()
    private struct Stamp: Equatable {
        let time: Double
        let phase: Float
        let target: CGSize
        let plan: VideoPlan
        let fill: Bool
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        surface.pixelFormat = .bgra8Unorm
        surface.framebufferOnly = false
        surface.isOpaque = true
        surface.opacity = 0
        surface.allowsNextDrawableTimeout = true
        surface.maximumDrawableCount = 3
        surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.addSublayer(surface)
    }
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        screenChanged?(window?.screen)
        player?.videoScene = window?.windowScene
        if window == nil { stopEffects() } else { startIfNeeded() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if player?.layer.superlayer === layer { player?.layer.frame = bounds }
        surface.frame = bounds
        surface.contentsScale = scale
        if bounds.width > 0 && bounds.height > 0 {
            surface.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        }
        CATransaction.commit()
    }

    func configure(player: PlayerSession, options: AppPreferences, active: Bool, systemCaptions: Bool) {
        if self.player !== player || player.layer.superlayer !== layer {
            self.player = player
            layer.insertSublayer(player.layer, below: surface)
            setNeedsLayout()
        }
        player.videoScene = window?.windowScene
        player.layer.videoGravity = player.isZoomed ? .resizeAspectFill : .resizeAspect
        let requested = VideoPlan.requested(options)
        let allowed = active && !systemCaptions && player.renderVerified && !player.isHDR &&
                      !player.external && !player.inPicture && player.error == nil
        let changed = item !== player.engine.currentItem || enabled != requested || allowed != canUseOutput ||
                      self.options.filter != options.filter
        if changed {
            stopEffects()
            failed = false
            reduced = false
            item = player.engine.currentItem
        }
        self.options = options
        enabled = requested
        canUseOutput = allowed
        if !requested { status(nil); return }
        guard allowed else {
            status(player.isHDR ? L("HDR 使用系统输出") : L("当前使用系统输出"))
            return
        }
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard enabled, canUseOutput, !failed, graph == nil, preparing == nil,
              window != nil, let item else { return }
        let token = generation
        status(L("正在准备画面处理"))
        let natural = options.filter.usesLookupTables
        let compilation = Task.detached(priority: .userInitiated) { try MetalGraph(loadTables: natural) }
        pendingGraph = compilation
        preparing = Task { [weak self, weak item] in
            do {
                let graph = try await compilation.value
                guard let self, !Task.isCancelled, token == self.generation, let item,
                      self.player?.engine.currentItem === item else { return }
                self.graph = graph
                self.surface.device = graph.device
                self.preparing = nil
                self.pendingGraph = nil
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ])
                // Keep the system layer alive. It handles protected content,
                // system subtitles, background playback, AirPlay and PiP.
                output.suppressesPlayerRendering = false
                item.add(output)
                self.output = output
                let link = CADisplayLink(target: self, selector: #selector(VideoHost.nextFrame(_:)))
                let peak = Float(self.window?.screen.maximumFramesPerSecond ?? 60)
                link.preferredFrameRateRange = CAFrameRateRange(minimum: min(24, peak), maximum: peak, preferred: peak)
                link.add(to: .main, forMode: .common)
                self.displayLink = link
                self.lastFrameReceipt = CACurrentMediaTime()
            } catch {
                if !Task.isCancelled && token == self?.generation { self?.fallback() }
            }
        }
    }

    @objc private func nextFrame(_ link: CADisplayLink) {
        guard let graph, let item, let output, let player, item === player.engine.currentItem,
              let screen = window?.screen, surface.drawableSize.width > 0, surface.drawableSize.height > 0 else { return }
        let process = ProcessInfo.processInfo
        if process.thermalState == .critical { fallback(); return }
        let time = output.itemTime(forHostTime: link.targetTimestamp)
        guard time.isNumeric else { return }
        let clock = time.seconds
        if output.hasNewPixelBuffer(forItemTime: time) {
            var actual = CMTime.invalid
            if let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &actual) {
                guard let new = VideoFrame(pixels, cache: graph.cache, time: actual.isNumeric ? actual.seconds : clock)
                else { fallback(); return }
                if let current, current.size == new.size, current.time < new.time, new.time - current.time < 0.11 {
                    previous = current
                } else {
                    previous = nil
                }
                current = new
                if options.filter == .automatic {
                    health.record(link.timestamp, playing: player.playing) { player.droppedFrames }
                }
                lastFrameReceipt = CACurrentMediaTime()
            }
        }
        if player.playing, let lastFrameReceipt, CACurrentMediaTime() - lastFrameReceipt > 1 {
            fallback(); return
        }
        guard let current else { return }
        if abs(clock - current.time) > 0.25 {
            setVisible(false)
            previous = nil
            lastDraw = nil
            return
        }
        let viewport = VideoSize(width: Int(surface.drawableSize.width), height: Int(surface.drawableSize.height))
        let economy = reduced || process.isLowPowerModeEnabled || process.thermalState == .serious || health.constrained
        guard let plan = VideoPlan(source: current.size, viewport: viewport, hdr: player.isHDR, options: options,
                                   refresh: screen.maximumFramesPerSecond, playbackRate: Double(player.currentRate),
                                   reducedPower: economy, fps: Double(player.frameRate),
                                   codec: player.videoCodec, bitrate: Double(player.videoBitrate ?? 0)) else {
            setVisible(false)
            status(L("当前使用系统输出"))
            return
        }
        let phase = previous.flatMap { old -> Float? in
            player.playing ? plan.phase(previous: old.time, current: current.time, clock: clock) : nil
        } ?? 1
        let stamp = Stamp(time: current.time, phase: phase, target: surface.drawableSize, plan: plan, fill: player.isZoomed)
        guard stamp != lastDraw else { return }
        let token = generation
        do {
            let queued = try graph.draw(current: current, previous: previous, phase: phase, plan: plan,
                                        fill: player.isZoomed, layer: surface) { [weak self] success, elapsed in
                Task { @MainActor in
                    guard let self, token == self.generation else { return }
                    guard success else { self.fallback(); return }
                    self.setVisible(true)
                    let gap = self.previous.map { current.time - $0.time } ?? 0
                    let target = gap > 0 ? gap / (Double(plan.count(gap: gap)) * plan.playbackRate) : 1.0 / 30
                    self.late = elapsed > max(0.016, target * 1.3) ? self.late + 1 : max(0, self.late - 1)
                    if self.late > 10 {
                        if self.reduced { self.fallback(); return }
                        self.reduced = true
                        self.late = 0
                    }
                }
            }
            if queued {
                let changed = lastDraw?.plan != plan
                lastDraw = stamp
                checks += 1
                let count = previous.map { plan.count(gap: current.time - $0.time) } ?? 1
                if let sample = meter.record(time: link.timestamp, interval: link.targetTimestamp - link.timestamp, multiplier: count),
                   player.frameSample != sample { player.frameSample = sample }
                if changed || checks >= 30 {
                    var parts = ["Metal", plan.output.text]
                    if plan.filter != .off { parts.append(plan.filter == .natural ? "MuLUT" : "Anime4K CNN") }
                    if count > 1 { parts.append("\(count)×") }
                    if plan.efficient { parts.append(L("节能")) }
                    status(parts.joined(separator: " · "))
                    checks = 0
                }
            }
        } catch { fallback() }
    }

    private func setVisible(_ on: Bool) {
        let target: Float = on ? 1 : 0
        guard surface.opacity != target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.opacity = target
        CATransaction.commit()
    }

    private func status(_ value: String?) {
        guard message != value || player?.effectStatus != value else { return }
        message = value
        DispatchQueue.main.async { [weak self] in
            guard let self, self.message == value, self.player?.effectStatus != value else { return }
            self.player?.effectStatus = value
        }
    }

    private func fallback() {
        stopEffects()
        failed = true
        status(L("画面处理不可用，已切回系统输出。"))
    }

    private func stopEffects() {
        generation = UUID()
        meter = FrameRateSamples()
        if let player, player.frameSample != nil {
            let token = generation
            DispatchQueue.main.async { [weak self, weak player] in
                guard self?.generation == token else { return }
                player?.frameSample = nil
            }
        }
        pendingGraph?.cancel()
        pendingGraph = nil
        preparing?.cancel()
        preparing = nil
        displayLink?.invalidate()
        displayLink = nil
        setVisible(false)
        if let output, let item, item.outputs.contains(where: { $0 === output }) { item.remove(output) }
        output = nil
        graph = nil
        previous = nil
        current = nil
        lastDraw = nil
        lastFrameReceipt = nil
        late = 0
        health = RenderHealth()
    }

    func releasePlayer() {
        stopEffects()
        if player?.layer.superlayer === layer {
            player?.videoScene = nil
            player?.layer.removeFromSuperlayer()
        }
        player = nil
        item = nil
        screenChanged = nil
    }
}
#endif
