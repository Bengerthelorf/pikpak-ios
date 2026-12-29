#if os(iOS)
import SwiftUI
import AVKit
import MediaPlayer

extension NativeServices {
    func play(_ file: CloudItem, fromStart: Bool = false, present: Bool = true) {
        guard !closed, let model else { return }
        let local = model.state.settings.prefersOffline ? transfers.downloaded(file.id) : nil
        player.start(file, local: local, fromStart: fromStart, present: present)
    }
}

@MainActor
final class PlayerSession: NSObject, ObservableObject {
    weak var services: NativeServices?
    private weak var trialModel: Workspace?
    private var trialFile: LocalTrialFile?
    var onEndTrial: (() -> Void)?
    var model: Workspace? { services?.model ?? trialModel }
    var isTrial: Bool { trialModel != nil && services == nil }
    private var unlocked: Bool {
        if let services { return !services.closed && services.accounts?.locked == false }
        return trialFile != nil && trialModel?.example == true && trialModel?.showingPlayer == true
    }
    let engine = AVPlayer()
    let systemVideo = SystemVideoBridge()
    @Published var temporaryInterface: PlaybackInterface?
    var usesSystemControls: Bool {
        if inPicture { return systemVideo.active }
        return error == nil && videoOptions.usesSystemPlayer(for: item?.kind, override: temporaryInterface)
    }

    let layer: AVPlayerLayer
    let tracks = PlaybackTracks()
    var pip: AVPictureInPictureController?
    var remote: [RemoteAction] = []

    @Published private(set) var item: CloudItem?
    @Published private(set) var sources: [MediaSource] = []
    @Published private(set) var source: MediaSource?
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var bytesPerSecond: Int64 = 0
    @Published private(set) var playing = false
    @Published private(set) var buffering = false
    @Published private(set) var pausedForInterruption = false
    @Published private(set) var local = false
    @Published private(set) var speed: Float = 1
    @Published private(set) var ended = false
    @Published private(set) var inPicture = false
    @Published private(set) var external = false
    weak var videoScene: UIWindowScene?
    @Published var isZoomed = false
    @Published var zoom = 1.0
    @Published var videoCodec: String?
    @Published var videoBitrate: Float?
    @Published var frameSample: FrameRateSamples.Sample?
    @Published var rateBoost = false
    @Published var message: String?
    @Published var error: String?
    @Published var repeating = false
    @Published var effectStatus: String?
    @Published var videoSize: CGSize = .zero
    @Published var frameRate: Float = 0
    @Published var isHDR = false
    @Published var renderVerified = false

    @Published private(set) var sleepMode: SleepMode?
    private var sleepTask: Task<Void, Never>?
    private var selection: Task<Void, Never>?
    private var readTracks: Task<Void, Never>?
    private var mediaObserver: NSKeyValueObservation?
    private var controlObserver: NSKeyValueObservation?
    private var bufferObserver: NSKeyValueObservation?
    private var priorityTask: Task<Void, Never>?
    private var demand = PlaybackDemand.idle
    private var externalObserver: NSKeyValueObservation?
    private var systemTrackObserver: NSObjectProtocol?
    private var systemSeekObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var timeObserver: Any?
    private var endingObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var generation = UUID()
    private var startingPosition = 0.0
    private var willPlay = true
    private var active = false
    private var lastSaved = Date.distantPast
    private var lastReport = Date.distantPast
    private var lastRateCheck = Date.distantPast
    private var lastBytes: Int64 = 0
    private var recovery = PlaybackRecovery()
    private var refreshingLink: Task<Void, Never>?
    @Published var skipping = SkipDecision()
    private var openedLocal: URL?
    private var seekID = UUID()
    private var seeking = false
    private var attachment: AVPlayerItem?
    private var streamLoader: StreamLoader?
    var workKey: String? {
        guard let item else { return nil }
        return model?.catalog.work(for: item.id)?.id ?? item.id
    }
    var settings: AppPreferences { model?.state.settings ?? AppPreferences() }
    var shortEdge: Int? {
        if let value = VideoResolution.edge(Double(min(videoSize.width, videoSize.height))) { return value }
        guard let height = source?.height else { return nil }
        return VideoResolution.edge(Double(min(height, source?.width ?? height)))
    }
    var videoOptions: AppPreferences { settings.videoOptions(for: shortEdge) }
    var currentRate: Float { rateBoost ? Float(settings.longPressSpeed) : speed }
    var nextFile: CloudItem? {
        guard !isTrial, let item else { return nil }
        return model?.following(item)
    }

    @Published private(set) var transition = PlaybackTransition()
    private var prepareTask: Task<Void, Never>?
    private var prepared: (details: FileDetails, time: Date)?
    private var preparingItem: CloudItem?
    private var prepareID = UUID()
    private var canAdvance: Bool {
        transition.canAdvance(autoplay: model?.autoplay == true, repeating: repeating, timer: sleepMode)
    }

    var upcoming: (CloudItem, Int)? {
        guard playing, canAdvance, let seconds = transition.countdown(position: position, duration: duration,
            rate: Double(currentRate)), let next = nextFile else { return nil }
        return (next, seconds)
    }

    func cancelAdvance() {
        transition.cancelled = true
        forgetNext()
    }

    func undoSkip(_ notice: SkippedInterval) {
        guard active, !repeating, unlocked,
              let time = skipping.undo(notice.id) else { return }
        seek(time, user: false)
    }

    /// Prefetch only metadata, never a media body. Signed playback URLs live
    /// in this account's player and are discarded on stop, reorder or timeout.
    private func prepareNext() {
        guard canAdvance, playing, transition.prepare(position: position, duration: duration, rate: Double(currentRate)),
              let services, !services.closed, let next = nextFile,
              !(settings.prefersOffline && services.transfers.downloaded(next.id) != nil) else {
            if preparingItem != nil { forgetNext() }
            return
        }
        guard preparingItem != next else { return }
        forgetNext()
        preparingItem = next
        let key = prepareID
        let api = services.client
        prepareTask = Task { [weak self] in
            guard let info = try? await api.details(next.id), !Task.isCancelled, let self,
                  key == self.prepareID, self.canAdvance, self.nextFile == next else { return }
            self.prepared = (info, .now)
        }
    }

    private func preparedDetails(_ file: CloudItem) -> FileDetails? {
        guard preparingItem == file, let prepared, prepared.details.item.id == file.id,
              (-30...0).contains(prepared.time.timeIntervalSinceNow) else { return nil }
        return prepared.details
    }

    private func forgetNext() {
        prepareID = UUID()
        prepareTask?.cancel()
        prepareTask = nil
        prepared = nil
        preparingItem = nil
    }

    convenience init(services: NativeServices) { self.init(services: services, trialModel: nil) }

    convenience init(trial: Workspace) { self.init(services: nil, trialModel: trial) }

    private init(services: NativeServices?, trialModel: Workspace?) {
        self.services = services
        self.trialModel = trialModel
        layer = AVPlayerLayer(player: engine)
        super.init()
        engine.actionAtItemEnd = .pause
        engine.allowsExternalPlayback = true
        engine.usesExternalPlaybackWhileExternalScreenIsActive = true
        layer.videoGravity = .resizeAspect
        if let services, AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: layer)
            pip?.delegate = self
            pip?.canStartPictureInPictureAutomaticallyFromInline = services.accounts?.requiresUnlock == false
        }
    }

    /// Deliberately separate from the authenticated start path. A trial cannot
    /// request metadata, enqueue a remote progress report, or keep a file grant
    /// after the player closes.
    func startTrial(_ movie: LocalTrialFile) {
        guard let model = trialModel, model.example, services == nil else { return }
        resetPlayback()
        transition = PlaybackTransition()
        trialFile = movie
        item = movie.file
        openedLocal = movie.url
        local = true
        speed = Float(settings.playbackSpeed)
        engine.defaultRate = speed
        willPlay = true
        ended = false
        error = nil
        message = nil
        tracks.reset()
        tracks.setTrial(model)
        skipping = SkipDecision()
        repeating = false
        startingPosition = 0
        sources = [MediaSource(id: "device", label: L("本机视频"), url: movie.url, original: true, height: nil)]
        model.showingPlayer = true
        install(sources[0])
    }

    func start(_ file: CloudItem, local url: URL? = nil, fromStart: Bool = false, present: Bool = true) {
        guard file.kind.playable, let services, !services.closed, let model else { return }
        if item?.id == file.id && !fromStart && active && openedLocal == url {
            if present && !inPicture { model.showingPlayer = true }
            resume()
            return
        }
        let prefetched = preparedDetails(file)
        checkpoint()
        resetPlayback()
        transition = PlaybackTransition()
        applyAudioPolicy()
        let token = UUID()
        generation = token
        item = file
        openedLocal = url
        model.queue.removeAll { $0.id == file.id }
        if file.kind != .video {
            systemVideo.disconnect()
            pip?.stopPictureInPicture()
        }
        if !systemVideo.active { layer.player = engine }
        speed = Float(settings.playbackSpeed)
        engine.defaultRate = speed
        willPlay = true
        ended = false
        buffering = true
        local = url != nil
        message = nil
        error = nil
        tracks.reset()
        skipping = SkipDecision()
        repeating = false
        startingPosition = fromStart ? 0 : model.history.first(where: { $0.id == file.id })?.resume ?? 0
        position = startingPosition
        duration = model.history.first(where: { $0.id == file.id })?.duration ?? 0
        lastSaved = .now
        lastReport = .now
        if present && !inPicture {
            model.presented = nil
            model.showingPlayer = true
        }
        installRemoteControls()
        selection = Task { [weak self] in
            guard let self else { return }
            do {
                if let url {
                    guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { throw PikError.unavailable }
                    self.sources = [MediaSource(id: "local", label: L("离线文件"), url: url, original: true, height: nil)]
                } else {
                    let limit = !fromStart && self.settings.syncProgress && services.client.hasSubject
                        ? self.settings.pagesPerScan : 0
                    async let progress = services.client.resumeEntry(for: file.id, pages: limit)
                    let details: FileDetails
                    if let prefetched { details = prefetched }
                    else { details = try await services.client.details(file.id) }
                    try Task.checkCancellation()
                    guard self.generation == token else { return }
                    self.item = details.item
                    self.sources = details.sources
                    if let duration = details.duration, duration > 0 { self.duration = duration }
                    let remote = await progress
                    try Task.checkCancellation()
                    guard self.generation == token else { return }
                    if self.settings.syncProgress, let remote { model.mergeHistory([remote]) }
                    if !fromStart {
                        self.startingPosition = model.history.first(where: { $0.id == file.id })?.resume ?? 0
                    }
                }
                guard let preferred = MediaSource.preferred(self.sources, height: model.quality) else {
                    self.fail(self.sources.contains(where: \.requiresQuota)
                        ? PlaybackProblem.quota : PlaybackProblem.noLink)
                    return
                }
                self.tracks.attach(self.item ?? file, services: services)
                self.install(preferred)
            } catch {
                if !Task.isCancelled && self.generation == token { self.fail(error) }
            }
        }
    }

    func select(_ source: MediaSource, remember: Bool) {
        guard source.available else { error = PikError.denied.localizedDescription; return }
        if remember { model?.quality = source.original ? 0 : source.height ?? model?.quality ?? 1080 }
        if self.source == source && error == nil && refreshingLink == nil { return }
        refreshingLink?.cancel()
        refreshingLink = nil
        startingPosition = position
        recovery = PlaybackRecovery()
        install(source)
    }

    /// Keep the same rendition and playback position when a server ignores
    /// Range, a media type is unsupported, or a remote playback route takes over.
    func preferDirect() {
        guard streamLoader != nil, let source else { return }
        if active { startingPosition = position }
        install(source, direct: true)
    }

    private func install(_ value: MediaSource, direct: Bool = false) {
        guard let url = value.url, value.available else { fail(PikError.unavailable); return }
        detach()
        recovery.record(url)
        buffering = true
        error = nil
        source = value
        tracks.clearGroups()
        let current: AVPlayerItem
        let airPlay = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
        if !direct, !local, !airPlay, !engine.isExternalPlaybackActive,
           let item, let services, (model?.state.streamMegabytes ?? 0) > 0,
           ProgressiveStream.supports(value, file: item) {
            let loader = StreamLoader(source: value, file: item, cache: services.streams)
            streamLoader = loader
            current = loader.makeItem()
        } else if url.isFileURL {
            let asset = AVURLAsset(url: url, options: [
                AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
            ])
            current = AVPlayerItem(asset: asset)
        } else {
            current = AVPlayerItem(url: url)
        }
        current.audioTimePitchAlgorithm = .timeDomain
        current.preferredForwardBufferDuration = 12
        engine.replaceCurrentItem(with: current)
        attachment = current
        mediaObserver = current.observe(\.status, options: [.initial, .new]) { [weak self, weak current] _, _ in
            Task { @MainActor in
                guard let self, let current, self.attachment === current else { return }
                self.statusChanged()
            }
        }
        controlObserver = engine.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateTransport() }
        }
        bufferObserver = current.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self, weak current] _, _ in
            Task { @MainActor in
                guard let self, let current, self.attachment === current else { return }
                self.updateTransport()
            }
        }
        externalObserver = engine.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                if self.engine.isExternalPlaybackActive { self.preferDirect() }
                self.updateTransport()
            }
        }
        systemTrackObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: current, queue: .main
        ) { [weak self, weak current] _ in
            Task { @MainActor in
                guard let self, let current, self.attachment === current, self.systemVideo.active else { return }
                self.tracks.reflectSystemSelection(current)
            }
        }
        systemSeekObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.timeJumpedNotification, object: current, queue: .main
        ) { [weak self, weak current] _ in
            Task { @MainActor in
                guard let self, let current, self.attachment === current, self.active, !self.seeking,
                      self.systemVideo.active || self.inPicture else { return }
                let time = self.engine.currentTime().seconds
                guard time.isFinite, time >= 0, abs(time - self.position) > 0.5 else { return }
                if let key = self.workKey, let rule = self.model?.state.notes.skip[key] {
                    self.skipping.seek(from: self.position, to: time, rule: rule)
                }
                if self.duration <= 0 || time < self.duration - 0.25 { self.ended = false }
                self.position = time
                self.updateNowPlaying()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
            object: current, queue: .main) { [weak self, weak current] note in
            let failure = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            Task { @MainActor in
                guard let self, let current, self.attachment === current else { return }
                self.sourceFailed(current, failure: failure)
            }
        }
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.pause() }
        }
        endingObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                                 object: current, queue: .main) { [weak self, weak current] _ in
            Task { @MainActor in
                guard let self, let current, self.attachment === current else { return }
                self.finished()
            }
        }
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                                       object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in self?.interruption(raw, options) }
        }
        timeObserver = engine.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        readTracks = Task { [weak self, weak current] in
            guard let self, let current else { return }
            await self.tracks.updateGroups(current)
            guard let track = try? await current.asset.loadTracks(withMediaType: .video).first else { return }
            let nominal = (try? await track.load(.nominalFrameRate)) ?? 0
            let transform = try? await track.load(.preferredTransform)
            let protected = (try? await current.asset.load(.hasProtectedContent)) ?? true
            let hdr = track.hasMediaCharacteristic(.containsHDRVideo)
            guard current === self.attachment, !Task.isCancelled else { return }
            self.frameRate = nominal
            self.isHDR = hdr
            self.renderVerified = !protected && transform?.isIdentity == true
            self.videoSize = current.presentationSize
            let descriptions = try? await track.load(.formatDescriptions)
            let rate = try? await track.load(.estimatedDataRate)
            guard current === self.attachment, !Task.isCancelled else { return }
            self.videoCodec = descriptions?.first.flatMap { VideoTelemetry.codec(CMFormatDescriptionGetMediaSubType($0)) }
            if let rate, rate.isFinite && rate > 0 { self.videoBitrate = rate }
        }
    }

    private func updateBandwidth(_ value: PlaybackDemand) {
        guard demand != value else { return }
        demand = value
        priorityTask?.cancel()
        priorityTask = nil
        guard let transfers = services?.transfers,
              let delay = value.delay(forHeldDownloads: transfers.playbackPriority) else { return }
        guard delay > .zero else { transfers.yieldDownloads(false); return }
        priorityTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, self.demand == value else { return }
            self.services?.transfers.yieldDownloads(value == .buffering)
        }
    }

    private func updateTransport() {
        guard active else { return }
        let isPlaying = engine.timeControlStatus == .playing
        let waiting = engine.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if systemVideo.active || inPicture {
            let intent = TransportIntent(wantsPlayback: willPlay, wasRunning: playing || buffering, ended: ended,
                                         seeking: seeking, interrupted: pausedForInterruption)
            let atEnd = duration > 0 && engine.currentTime().seconds >= duration - 0.25
            switch intent.change(playing: isPlaying, waiting: waiting, atEnd: atEnd) {
            case .resume:
                guard unlocked, !pausedForInterruption,
                      UIApplication.shared.applicationState != .background || canRunInBackground else {
                    engine.pause()
                    return
                }
                ended = false
                willPlay = true
            case .pause:
                willPlay = false
                checkpoint()
            case nil: break
            }
            let rate = engine.defaultRate
            if rate.isFinite && rate > 0 && rate <= 4 && rate != speed && !rateBoost {
                speed = rate
                updateNowPlaying()
            }
        }
        let isBuffering = waiting ||
            (willPlay && isPlaying && attachment?.isPlaybackBufferEmpty == true)
        updateBandwidth(.resolve(active: willPlay && !ended, local: local, buffering: isBuffering, playing: isPlaying))
        if buffering != isBuffering { buffering = isBuffering }
        if external != engine.isExternalPlaybackActive { external = engine.isExternalPlaybackActive }
        if playing != isPlaying {
            playing = isPlaying
            updateNowPlaying()
        }
    }

    private enum PlaybackProblem: LocalizedError {
        case quota, noLink, failed(Int?)

        var errorDescription: String? {
            switch self {
            case .quota: return L("当前片源需要额外的播放额度。")
            case .noLink: return L("未取得可播放的链接，请稍后重试。")
            case .failed(let code):
                let title = L("系统播放器无法打开此片源。")
                return code.map { title + " (" + String($0) + ")" } ?? title
            }
        }
    }

    private func sourceFailed(_ current: AVPlayerItem, failure: NSError? = nil) {
        guard attachment === current, refreshingLink == nil, error == nil else { return }
        if streamLoader != nil { preferDirect(); return }
        let cause = failure ?? (current.error as NSError?)
        let status = current.errorLog()?.events.last?.errorStatusCode
        let http = [status, cause?.code, (cause?.userInfo[NSUnderlyingErrorKey] as? NSError)?.code]
            .compactMap { $0 }.first { (400...599).contains($0) }
        let problem = PlaybackProblem.failed(http ?? cause?.code ?? status)
        if active {
            startingPosition = position
            checkpoint()
        }
        guard !local, let item, let source, let services, !services.closed,
              recovery.shouldRefresh(status: http) else {
            tryNext(after: problem)
            return
        }

        let token = generation
        detach()
        buffering = true
        refreshingLink = Task { [weak self] in
            let details = try? await services.client.details(item.id)
            guard let self, !Task.isCancelled, !services.closed, generation == token else { return }
            refreshingLink = nil
            if let details {
                sources = details.sources
                if let next = recovery.next(in: details.sources, height: model?.quality ?? 1080, matching: source) {
                    install(next, direct: true)
                } else if details.sources.contains(where: \.requiresQuota) && !details.sources.contains(where: \.available) {
                    fail(PlaybackProblem.quota)
                } else { fail(problem) }
            } else { tryNext(after: problem) }
        }
    }

    private func tryNext(after problem: PlaybackProblem) {
        guard let other = recovery.next(in: sources, height: model?.quality ?? 1080) else {
            fail(problem)
            return
        }
        install(other, direct: true)
    }

    private func statusChanged() {
        guard let current = attachment, engine.currentItem === current else { return }
        switch current.status {
        case .failed:
            sourceFailed(current)
        case .readyToPlay:
            guard !active else { return }
            active = true
            let end = current.duration.seconds
            if end.isFinite && end > 0 { duration = end }
            videoSize = current.presentationSize
            if let key = workKey, let rule = model?.state.notes.skip[key], startingPosition < rule.intro, rule.intro < duration {
                startingPosition = rule.intro
            }
            position = min(max(0, startingPosition), duration > 0 ? max(0, duration - 0.5) : Double.greatestFiniteMagnitude)
            seek(position, startAfter: willPlay, user: false)
            buffering = false
        default: break
        }
    }

    private func fail(_ error: Error) {
        self.error = error.localizedDescription
        updateBandwidth(.idle)
        buffering = false
        active = false
        playing = false
        engine.pause()
    }

    func retry() {
        if let trialFile { startTrial(trialFile); return }
        guard let item else { return }
        let local = openedLocal
        checkpoint()
        active = false
        start(item, local: local)
    }

    private func tick() {
        guard active, let current = attachment else { return }
        updateTransport()
        guard !seeking else { return }
        let time = engine.currentTime().seconds
        if time.isFinite, time >= 0 { position = time }
        if current.duration.seconds.isFinite, current.duration.seconds > 0 { duration = current.duration.seconds }
        guard let item, let model else { return }
        if playing, sleepMode != .endOfItem, repeating, let range = model.state.notes.loops[item.id], range.valid, position >= range.end {
            seek(range.start, user: false)
            return
        }
        if playing, !repeating, let key = workKey, let rule = model.state.notes.skip[key] {
            if let target = skipping.jump(at: position, duration: duration, rule: rule) {
                seek(target, user: false)
                return
            }
            if canAdvance, !skipping.cancelled, rule.shouldSkipCredits(position: position, duration: duration), nextFile != nil {
                advance(); return
            }
        }
        prepareNext()
        let now = Date()
        if now.timeIntervalSince(lastRateCheck) >= 1 {
            let count = streamLoader?.transferred ?? current.accessLog()?.events.reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) } ?? 0
            let delta = Double(max(0, count - lastBytes)) / max(1, now.timeIntervalSince(lastRateCheck))
            bytesPerSecond = delta < Double(Int64.max) ? Int64(delta) : 0
            lastRateCheck = now
            lastBytes = count
        }
        if playing, now.timeIntervalSince(lastSaved) >= 4 { checkpoint(final: false) }
    }

    func checkpoint(final: Bool = true) {
        guard active, duration.isFinite, duration > 0, position.isFinite,
              let model, let item, let services, !services.closed else { return }
        let now = Date()
        let entry = HistoryEntry(id: item.id, name: item.name, seconds: min(duration, max(0, position)),
                                 duration: duration, updated: now)
        model.mergeHistory([entry])
        lastSaved = now
        if settings.syncProgress && (final || now.timeIntervalSince(lastReport) >= 8) {
            lastReport = now
            Task { await services.reporter.enqueue(entry) }
        }
        updateNowPlaying()
    }

    func seek(_ value: Double, startAfter: Bool? = nil, user: Bool = true) {
        guard active, value.isFinite else { return }
        let target = min(max(0, value), duration > 0 ? duration : Double.greatestFiniteMagnitude)
        if user, let key = workKey, let rule = model?.state.notes.skip[key] {
            skipping.seek(from: position, to: target, rule: rule)
        }
        seeking = true
        ended = false
        let token = UUID()
        seekID = token
        position = target
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        engine.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] done in
            Task { @MainActor in
                guard let self, token == self.seekID else { return }
                self.seeking = false
                if done && startAfter == true && self.willPlay { self.resume() }
                self.updateNowPlaying()
            }
        }
    }

    func setSpeed(_ rate: Float, remember: Bool = false) {
        guard rate.isFinite, rate > 0, rate <= 4 else { return }
        speed = rate
        engine.defaultRate = rate
        if remember { model?.state.settings.playbackSpeed = Double(rate) }
        if willPlay && active { engine.rate = currentRate }
        updateNowPlaying()
    }
    func boost(_ enabled: Bool) {
        guard enabled != rateBoost else { return }
        rateBoost = enabled
        if willPlay && active { engine.rate = currentRate }
        updateNowPlaying()
    }

    func toggle() {
        if willPlay && !ended { pause() } else { resume() }
    }

    func schedulePause(_ mode: SleepMode?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepMode = mode
        if mode == .endOfItem { forgetNext() }
        guard let seconds = mode?.delay else { return }
        sleepTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled, let self, self.sleepMode == mode else { return }
            self.pauseOnSchedule()
        }
    }

    private func pauseOnSchedule() {
        schedulePause(nil)
        pausedForInterruption = false
        pause()
        message = L("已按时暂停")
    }

    private var canRunInBackground: Bool {
        BackgroundAudio.allowed(enabled: settings.backgroundAudio,
                                requiresUnlock: services?.accounts?.requiresUnlock ?? true,
                                picture: inPicture || pip?.isPictureInPictureActive == true, external: external)
    }

    func applyAudioPolicy() {
        let allow = settings.backgroundAudio && services?.accounts?.requiresUnlock == false
        engine.audiovisualBackgroundPlaybackPolicy = allow ? .continuesIfPossible : .automatic
    }

    func enterBackground() {
        guard item != nil else { return }
        applyAudioPolicy()
        if willPlay && !canRunInBackground { pause() } else { checkpoint() }
    }

    func pause() {
        updateBandwidth(.idle)
        willPlay = false
        playing = false
        engine.pause()
        boost(false)
        checkpoint()
    }

    func resume() {
        guard unlocked,
              UIApplication.shared.applicationState != .background || canRunInBackground
        else { willPlay = false; return }
        willPlay = true
        guard active else { return }
        if ended { seek(0, startAfter: true); return }
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
        } catch { self.error = error.localizedDescription }
        engine.playImmediately(atRate: currentRate)
        playing = true
        updateNowPlaying()
    }

    private func interruption(_ raw: UInt, _ options: UInt) {
        if raw == AVAudioSession.InterruptionType.began.rawValue {
            pausedForInterruption = willPlay
            pause()
        } else if pausedForInterruption {
            pausedForInterruption = false
            if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { resume() }
        }
    }

    func advance() {
        guard let next = nextFile else { return }
        services?.play(next, present: model?.showingPlayer == true && !inPicture)
    }

    private func finished() {
        if sleepMode == .endOfItem {
            position = duration
            ended = true
            pauseOnSchedule()
            return
        }
        if repeating, let id = item?.id, let loop = model?.state.notes.loops[id], loop.valid {
            seek(loop.start, startAfter: true, user: false); return
        }
        position = duration
        ended = true
        pause()
        if canAdvance { advance() }
    }

    func stop() {
        schedulePause(nil)
        checkpoint()
        pip?.stopPictureInPicture()
        systemVideo.disconnect()
        temporaryInterface = nil
        tracks.reset()
        resetPlayback()
        trialFile = nil
        openedLocal = nil
        item = nil
        model?.showingPlayer = false
        if isTrial {
            onEndTrial?()
            onEndTrial = nil
        } else {
            removeRemoteControls()
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func resetPlayback() {
        forgetNext()
        generation = UUID()
        selection?.cancel()
        refreshingLink?.cancel()
        refreshingLink = nil
        detach()
        source = nil
        sources = []
        recovery = PlaybackRecovery()
        effectStatus = nil
        videoSize = .zero
        frameRate = 0
        isHDR = false
        rateBoost = false
        zoom = 1
        isZoomed = false
        buffering = false
        position = 0
        duration = 0
    }

    private func detach() {
        skipping.notice = nil
        updateBandwidth(.idle)
        renderVerified = false
        videoBitrate = nil
        videoCodec = nil
        frameSample = nil
        isHDR = false
        external = false
        frameRate = 0
        videoSize = .zero
        effectStatus = nil
        active = false
        playing = false
        engine.pause()
        seekID = UUID()
        seeking = false
        readTracks?.cancel()
        mediaObserver?.invalidate()
        mediaObserver = nil
        controlObserver?.invalidate()
        bufferObserver?.invalidate()
        bufferObserver = nil
        externalObserver?.invalidate()
        controlObserver = nil
        externalObserver = nil
        if let token = systemTrackObserver { NotificationCenter.default.removeObserver(token) }
        if let token = systemSeekObserver { NotificationCenter.default.removeObserver(token) }
        systemTrackObserver = nil
        systemSeekObserver = nil
        if let token = routeObserver { NotificationCenter.default.removeObserver(token) }
        if let token = failureObserver { NotificationCenter.default.removeObserver(token) }
        routeObserver = nil
        failureObserver = nil
        if let token = timeObserver { engine.removeTimeObserver(token) }
        if let token = endingObserver { NotificationCenter.default.removeObserver(token) }
        if let token = interruptionObserver { NotificationCenter.default.removeObserver(token) }
        timeObserver = nil
        endingObserver = nil
        interruptionObserver = nil
        streamLoader?.cancel()
        streamLoader = nil
        engine.replaceCurrentItem(with: nil)
        attachment = nil
        bytesPerSecond = 0
        lastRateCheck = .now
        lastBytes = 0
    }
}

extension PlayerSession: AVPictureInPictureControllerDelegate {
    func systemPictureChanged(_ visible: Bool) { inPicture = visible }

    func updatePicturePolicy() {
        let allow = services?.accounts?.requiresUnlock == false
        pip?.canStartPictureInPictureAutomaticallyFromInline = allow
        if !allow {
            pip?.stopPictureInPicture()
            if inPicture && systemVideo.active { systemVideo.disconnect() }
        }
        applyAudioPolicy()
    }

    func togglePicture() {
        guard let pip, services?.accounts?.requiresUnlock == false else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() }
        else if pip.isPictureInPicturePossible { pip.startPictureInPicture() }
        else { message = L("此设备或当前片源暂不支持画中画。") }
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        inPicture = true
        model?.showingPlayer = false
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) { inPicture = false }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) { message = error.localizedDescription }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        let visible = services?.accounts?.locked != true && item != nil
        model?.showingPlayer = visible
        completionHandler(visible)
    }
}
#endif
