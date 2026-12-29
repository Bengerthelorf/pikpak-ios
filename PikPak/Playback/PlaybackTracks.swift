#if os(iOS)
import SwiftUI
import AVFoundation

enum TrackSlot: String, Identifiable, CaseIterable {
    case primary, secondary, comments
    var id: Self { self }
    var title: String {
        switch self {
        case .primary: L("第一字幕")
        case .secondary: L("第二字幕")
        case .comments: L("弹幕")
        }
    }
}

@MainActor
final class PlaybackTracks: ObservableObject {
    @Published var audio = [AVMediaSelectionOption]()
    @Published var subtitles = [AVMediaSelectionOption]()
    @Published var audioIndex = -1
    @Published var subtitleIndex = -1
    @Published var first: SubtitleTrack?
    @Published var second: SubtitleTrack?
    @Published var comments: CommentTrack?
    @Published var commentRevision = UUID()
    @Published var message: String?
    @Published var loading = false
    @Published var commentLabel: String?
    private var audible: AVMediaSelectionGroup?
    private var legible: AVMediaSelectionGroup?
    private weak var item: AVPlayerItem?
    private weak var services: NativeServices?
    private weak var trial: Workspace?
    func setTrial(_ model: Workspace) { trial = model }
    private var settings: AppPreferences? { (services?.model ?? trial)?.state.settings }
    private var file: CloudItem?
    private var token = UUID()
    private var autoSubtitle: Task<Void, Never>?
    private struct TextSource: Sendable {
        var name: String
        var data: Data
        var id = UUID()
        func decode(as encoding: CaptionEncoding) throws -> SubtitleTrack {
            try SubtitleTrack(data, name: name, encoding: encoding)
        }
    }
    private var primaryData: TextSource?
    private var secondaryData: TextSource?
    private var decoding: Task<Void, Never>?
    private var manualAudio: String?
    private var manualCaption: String?
    private var importedManually = false
    private var autoComments: Task<Void, Never>?
    private var task: Task<Void, Never>?

    func reset() {
        token = UUID()
        autoSubtitle?.cancel()
        decoding?.cancel()
        primaryData = nil
        secondaryData = nil
        manualCaption = nil
        manualAudio = nil
        importedManually = false
        autoComments?.cancel()
        task?.cancel()
        clearGroups()
        services = nil
        trial = nil
        file = nil
        first = nil
        second = nil
        comments = nil
        commentLabel = nil
        commentRevision = UUID()
        message = nil
        loading = false
    }

    func attach(_ file: CloudItem, services: NativeServices) {
        self.services = services
        self.file = file
        guard let model = services.model, file.kind == .video else { return }
        let current = token
        if model.state.settings.loadSubtitles, !file.parent.isEmpty || model.index?.snapshot.rows[file.id] != nil || model.folders[""] != nil {
            let options = model.state.settings.captions
            autoSubtitle = Task {
                do {
                    let candidates: [CloudItem]
                    if let listed = model.folders[file.parent] ?? model.index?.children[file.parent] { candidates = listed }
                    else { candidates = try await services.client.files(.folder(file.parent)) }
                    guard let match = SubtitleTrack.matches(file, in: candidates, preferring: options.language).first else { return }
                    let data: Data
                    if let local = services.transfers.downloaded(match.id) {
                        data = try await Task.detached { try TextEncoding.local(local) }.value
                    } else { data = try await services.client.read(match, limit: 8 << 20) }
                    let source = TextSource(name: match.name, data: data)
                    let encoding = model.state.settings.captions.encoding
                    let track = try await Task.detached { try source.decode(as: encoding) }.value
                    try Task.checkCancellation()
                    guard token == current, first == nil, manualCaption == nil, !importedManually else { return }
                    if subtitles.indices.contains(subtitleIndex) {
                        let suffix = String(match.stem.dropFirst(file.stem.count))
                        let score = options.language.score(suffix)
                        if score <= options.language.score(trackName(subtitles[subtitleIndex])) { return }
                    }
                    if let legible { item?.select(nil, in: legible) }
                    subtitleIndex = -1
                    primaryData = source
                    first = track
                } catch { /* Adjacent subtitles are optional. A manual import reports the error. */ }
            }
        }
        if model.state.settings.loadDanmaku,
           let work = model.catalog.work(for: file.id), work.category.canSearchComments, work.metadata != nil,
           let service = try? CommentService(keys: services.keys) {
            autoComments = Task {
                do {
                    guard let part = work.parts.first(where: { $0.id == file.id }) else { return }
                    let id: String
                    if let saved = model.state.notes.commentEpisode(service: service.identifier, work: work.id, part: part) {
                        id = saved
                    } else {
                        guard work.metadata?.provider != .personal else { return }
                        let query = part.episode.map(String.init) ?? ""
                        let found = try await service.search(work.title, episode: query)
                        let exact = found.filter { ScreenTitle.normalize($0.series) == ScreenTitle.normalize(work.title) }
                        guard exact.count == 1, let only = exact.first else { return }
                        id = only.id
                    }
                    let track = try await self.receive(service: service, episode: id, disk: services.disk)
                    try Task.checkCancellation()
                    if current == token, model.state.settings.loadDanmaku,
                       (try? CommentService(keys: services.keys).identifier) == service.identifier {
                        self.use(track, label: work.title)
                    }
                } catch { /* Do not interrupt playback for an optional lookup. */ }
            }
        }
    }

    func clearGroups() {
        audible = nil
        legible = nil
        audio = []
        subtitles = []
        audioIndex = -1
        subtitleIndex = -1
        item = nil
    }

    func updateGroups(_ item: AVPlayerItem) async {
        self.item = item
        let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        let subtitles = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        guard self.item === item && !Task.isCancelled else { return }
        audible = audio
        legible = subtitles
        self.audio = audio?.options ?? []
        self.subtitles = subtitles?.options ?? []
        if let audio {
            if let manualAudio, let index = audio.options.firstIndex(where: { trackName($0) == manualAudio }) {
                item.select(audio.options[index], in: audio)
                audioIndex = index
            } else if let option = item.currentMediaSelection.selectedMediaOption(in: audio) {
                audioIndex = audio.options.firstIndex(of: option) ?? -1
            }
        }
        if let subtitles {
            if first != nil || manualCaption == "" {
                item.select(nil, in: subtitles)
            } else if let manualCaption, let index = subtitles.options.firstIndex(where: { trackName($0) == manualCaption }) {
                item.select(subtitles.options[index], in: subtitles)
                subtitleIndex = index
            } else if let index = preferredOption() {
                item.select(subtitles.options[index], in: subtitles)
                subtitleIndex = index
            } else if let option = item.currentMediaSelection.selectedMediaOption(in: subtitles) {
                subtitleIndex = subtitles.options.firstIndex(of: option) ?? -1
            }
        }
    }

    /// Reflect AVKit's own track menu without calling select() recursively.
    /// Picking a built-in caption replaces only the primary imported track.
    func reflectSystemSelection(_ changed: AVPlayerItem) {
        guard changed === item else { return }
        if let audible {
            let selection = changed.currentMediaSelection.selectedMediaOption(in: audible)
            let index = selection.flatMap { audio.firstIndex(of: $0) } ?? -1
            if index != audioIndex {
                audioIndex = index
                manualAudio = selection.map(trackName)
            }
        }
        if let legible {
            let selection = changed.currentMediaSelection.selectedMediaOption(in: legible)
            let index = selection.flatMap { subtitles.firstIndex(of: $0) } ?? -1
            if index != subtitleIndex {
                autoSubtitle?.cancel()
                manualCaption = selection.map(trackName) ?? ""
                subtitleIndex = index
                if index >= 0 {
                    first = nil
                    primaryData = nil
                    importedManually = false
                }
            }
        }
    }

    private func trackName(_ option: AVMediaSelectionOption) -> String {
        let language = option.extendedLanguageTag ?? option.locale?.identifier ?? ""
        return language + " " + option.displayName
    }

    private func preferredOption() -> Int? {
        guard let settings, settings.loadSubtitles,
              settings.captions.language != .device else { return nil }
        let language = settings.captions.language
        for rank in [3, 2] {
            if let index = subtitles.firstIndex(where: { language.score(trackName($0)) == rank }) { return index }
        }
        return nil
    }

    /// The two original payloads stay in memory only for this playback
    /// session. Selecting another encoding never reopens a private URL.
    func updateEncoding(_ encoding: CaptionEncoding) {
        decoding?.cancel()
        let primary = primaryData
        let secondary = secondaryData
        let session = token
        guard primary != nil || secondary != nil else { return }
        decoding = Task {
            do {
                let values = try await Task.detached {
                    try (primary?.decode(as: encoding), secondary?.decode(as: encoding))
                }.value
                try Task.checkCancellation()
                guard session == token else { return }
                if let primary, primary.id == primaryData?.id { first = values.0 }
                if let secondary, secondary.id == secondaryData?.id { second = values.1 }
            } catch { if session == token && !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    func chooseAudio(_ index: Int) {
        guard let audible, audio.indices.contains(index) else { return }
        manualAudio = trackName(audio[index])
        item?.select(audio[index], in: audible)
        audioIndex = index
    }

    func chooseSubtitle(_ index: Int) {
        autoSubtitle?.cancel()
        first = nil
        primaryData = nil
        importedManually = false
        manualCaption = subtitles.indices.contains(index) ? trackName(subtitles[index]) : ""
        subtitleIndex = subtitles.indices.contains(index) ? index : -1
        if let legible { item?.select(subtitleIndex >= 0 ? subtitles[subtitleIndex] : nil, in: legible) }
    }

    func remove(_ slot: TrackSlot) {
        switch slot {
        case .primary: chooseSubtitle(-1)
        case .secondary: second = nil; secondaryData = nil
        case .comments:
            autoComments?.cancel()
            comments = nil
            commentRevision = UUID()
            commentLabel = nil
            if let file, let services, let api = try? CommentService(keys: services.keys) {
                services.model?.state.notes.setCommentEpisode(nil, fileID: file.id, service: api.identifier)
            }
        }
    }

    func importLocal(_ url: URL, slot: TrackSlot) {
        load(slot, name: url.lastPathComponent) {
            try await Task.detached { try TextEncoding.local(url) }.value
        }
    }

    func importCloud(_ file: CloudItem, slot: TrackSlot) {
        guard let client = services?.client else { return }
        load(slot, name: file.name) { try await client.read(file, limit: 8 << 20) }
    }

    private func load(_ slot: TrackSlot, name: String, grab: @escaping () async throws -> Data) {
        guard !loading else { return }
        let current = token
        loading = true
        message = nil
        if slot == .primary { autoSubtitle?.cancel() }
        if slot == .comments { autoComments?.cancel() }
        task = Task {
            defer { if current == token { loading = false } }
            do {
                let data = try await grab()
                if slot == .comments {
                    let track = try await Task.detached { try CommentTrack(xml: data) }.value
                    try Task.checkCancellation()
                    guard token == current else { return }
                    use(track, label: name)
                } else {
                    let source = TextSource(name: name, data: data)
                    let encoding = settings?.captions.encoding ?? .auto
                    let track = try await Task.detached { try source.decode(as: encoding) }.value
                    try Task.checkCancellation()
                    guard token == current else { return }
                    if slot == .primary {
                        chooseSubtitle(-1)
                        importedManually = true
                        primaryData = source
                        first = track
                    } else {
                        secondaryData = source
                        second = track
                    }
                }
            } catch { if token == current && !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    func loadEpisode(_ selected: CommentEpisode, serviceID: String, remember: Bool = true) {
        guard let services, let file, !loading else { return }
        let current = token
        autoComments?.cancel()
        loading = true
        message = nil
        task = Task {
            defer { if token == current { loading = false } }
            do {
                let api = try CommentService(keys: services.keys)
                guard api.identifier == serviceID else { throw PikError.stale }
                let track = try await receive(service: api, episode: selected.id, disk: services.disk)
                try Task.checkCancellation()
                guard token == current, (try? CommentService(keys: services.keys).identifier) == serviceID else { return }
                services.model?.state.notes.setCommentEpisode(remember ? selected.id : nil, fileID: file.id, service: serviceID)
                use(track, label: selected.title)
            } catch { if token == current && !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    private func use(_ track: CommentTrack, label: String) {
        comments = track
        commentRevision = UUID()
        commentLabel = label
    }

    private nonisolated func receive(service: CommentService, episode: String, disk: LocalFiles) async throws -> CommentTrack {
        guard let ep = Int(episode), ep > 0 else { throw PikError.invalidInput }
        let key = "comments-" + service.identifier + "-\(ep).json"
        let cache = try? disk.read(CommentCache.self, name: key, cached: true)
        if let cache, cache.saved.timeIntervalSinceNow > -86400 { return try CommentTrack(comments: cache.list) }
        do {
            let track = try await service.comments(episode)
            try Task.checkCancellation()
            try? disk.save(CommentCache(saved: .now, list: track.list), name: key, cached: true)
            return track
        } catch {
            if let cache { return try CommentTrack(comments: cache.list) }
            throw error
        }
    }

    private struct CommentCache: Codable { let saved: Date; let list: [TimedComment] }
}
#endif
