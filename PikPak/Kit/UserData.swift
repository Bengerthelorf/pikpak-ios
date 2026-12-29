import Foundation

enum DisplayMode: String, Identifiable, CaseIterable, Sendable {
    case system, light, dark
    var id: Self { self }
    var title: String {
        switch self {
        case .system: L("跟随系统")
        case .light: L("浅色")
        case .dark: L("深色")
        }
    }
}

enum SpeedDisplay: String, CaseIterable, Identifiable, Sendable {
    case automatic, always, never
    var id: Self { self }
    var title: String {
        switch self {
        case .automatic: L("显示控制栏或缓冲时")
        case .always: L("始终显示")
        case .never: L("关闭")
        }
    }
}

enum VideoFilter: String, CaseIterable, Identifiable, Sendable {
    case off, automatic, economy, natural, animation
    var id: Self { self }
    var title: String {
        switch self {
        case .off: L("关闭")
        case .automatic: L("自动调节")
        case .economy: L("轻量增强")
        case .natural: L("实拍增强")
        case .animation: L("动画增强")
        }
    }
}

struct CommentVisibility: Sendable, Equatable {
    var scrolling = true
    var top = true
    var bottom = true

    func shows(_ mode: Int) -> Bool {
        switch mode {
        case 1: scrolling
        case 4: bottom
        case 5: top
        default: false
        }
    }
}

struct AppPreferences: Sendable, Equatable {
    var startTab = 0
    var grid = true
    var covers = true
    var order: FileOrder = .name
    var descending = false
    var grouping: FileGrouping = .none
    var foldersFirst = true
    var browseOptions: BrowsePreferences?
    var browsing: BrowsePreferences {
        get { browseOptions ?? BrowsePreferences() }
        set { browseOptions = newValue }
    }
    var appearance: DisplayMode = .system
    var privacyCover = true
    var localLibraryPrivacy: LocalLibraryPrivacy?
    var libraryPrivacy: LocalLibraryPrivacy {
        get { localLibraryPrivacy ?? LocalLibraryPrivacy() }
        set { localLibraryPrivacy = newValue }
    }
    var autoRefresh = true
    var transferLimit = 0
    var quality = 1080
    var autoplay = true
    var localBackgroundAudio: Bool?
    var backgroundAudio: Bool {
        get { localBackgroundAudio ?? false }
        set { localBackgroundAudio = newValue }
    }
    var preferredInterface: PlaybackInterface?
    var playbackSpeed = 1.0
    var speedDisplay: SpeedDisplay = .automatic
    var longPressSpeed = 2.0
    var seekSeconds = 15
    var subtitlesSize = 21.0
    var subtitlesMargin = 10.0
    var loadSubtitles = true
    var captionOptions: CaptionPreferences?
    var captions: CaptionPreferences {
        get { captionOptions ?? CaptionPreferences() }
        set { captionOptions = newValue }
    }
    var loadDanmaku = false
    var showDanmaku = true
    var commentTypes: CommentVisibility?
    var visibility: CommentVisibility {
        get { commentTypes ?? CommentVisibility() }
        set { commentTypes = newValue }
    }
    var danmakuSize = 19.0
    var danmakuOpacity = 0.9
    var danmakuSeconds = 8.0
    var danmakuCoverage = 0.65
    var mutedWords: [String] = []
    var filter: VideoFilter = .off
    var outputHeight = 0
    var videoOutputs: [String: Int]?
    var interpolation = 1
    var sharpening = 0.0
    var strength = 1.0
    var prefersOffline = true
    var syncProgress = true
    var librarySort = "title"
    var lastCategory: Shelf?
    var lastCollection: String?
    var libraryLanguage = "zh-CN"
    var automaticMatches = false
    var pagesPerScan = 3

    mutating func validate() {
        browseOptions?.normalize()
        startTab = min(max(startTab, 0), 3)
        if !MediaSource.resolutions.contains(quality) { quality = 1080 }
        if !(-1...VideoResolution.maximum).contains(outputHeight) { outputHeight = 0 }
        normalizeVideoRoutes()
        interpolation = min(4, max(1, interpolation))
        sharpening = min(1, max(0, sharpening))
        strength = min(1, max(0, strength))
        seekSeconds = min(120, max(1, seekSeconds))
        transferLimit = min(max(transferLimit, 0), 128 << 20)
        playbackSpeed = min(3, max(0.25, playbackSpeed))
        longPressSpeed = min(4, max(1, longPressSpeed))
        subtitlesSize = min(50, max(11, subtitlesSize))
        subtitlesMargin = min(80, max(0, subtitlesMargin))
        if var options = captionOptions {
            options.delay = min(600, max(-600, options.delay))
            options.secondDelay = min(600, max(-600, options.secondDelay))
            captionOptions = options
        }
        danmakuSize = min(42, max(12, danmakuSize))
        danmakuOpacity = min(1, max(0.15, danmakuOpacity))
        danmakuCoverage = min(1, max(0.1, danmakuCoverage))
        danmakuSeconds = min(24, max(3, danmakuSeconds))
        pagesPerScan = min(20, max(1, pagesPerScan))
    }
}

struct Annotation: Equatable, Sendable {
    // Preserve cover selections for round trips with existing backups.
    static let maximumCoverIDs = 3
    enum Mark: String, CaseIterable, Identifiable, Sendable {
        case red, orange, yellow, green, blue, purple, gray
        var id: Self { self }
        var title: String {
            switch self {
            case .red: L("红色")
            case .orange: L("橙色")
            case .yellow: L("黄色")
            case .green: L("绿色")
            case .blue: L("蓝色")
            case .purple: L("紫色")
            case .gray: L("灰色")
            }
        }
    }
    var note = ""
    var color: Mark?
    var coverID: String?
    var additionalCovers: [String]?
    var coverIDs: [String] {
        get { [coverID].compactMap { $0 } + (additionalCovers ?? []) }
        set {
            let ids = newValue.filter { $0.isIdentifier }.unique { $0 }.prefix(3)
            coverID = ids.first
            additionalCovers = ids.count > 1 ? Array(ids.dropFirst()) : nil
        }
    }
    var tags: [String] = []
    var modified = Date()
    var empty: Bool { note.isEmpty && color == nil && coverID == nil && tags.isEmpty }
}

struct Bookmark: Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var seconds: Double
}

struct SkipRule: Equatable, Sendable {
    var intro: Double = 0
    var credits: Double = 0
    var opening: RepeatRange?
    var ending: RepeatRange?

    func shouldSkipCredits(position: Double, duration: Double) -> Bool {
        credits > 0 && duration > credits + max(10, intro) && position > 0 && duration - position <= credits
    }
}

struct PlaybackNotes: Equatable, Sendable {
    var bookmarks: [String: [Bookmark]] = [:]
    var loops: [String: RepeatRange] = [:]
    var skip: [String: SkipRule] = [:]
    var commentDelay: [String: Double] = [:]
    var subtitleDelay: [String: Double] = [:]
    var secondDelay: [String: Double] = [:]
    var commentEpisodes: [String: String] = [:]
    var commentSeasons: [String: CommentSeason]?
}

/// Includes local tombstones. A remote play event later than a local deletion
/// brings a film back, but rereading the same event does not.
struct WatchJournal: Equatable, Sendable {
    var entries: [HistoryEntry] = []
    var removed: [String: Date] = [:]

    mutating func merge(_ remote: [HistoryEntry]) {
        var map = [String: HistoryEntry]()
        for item in entries + remote {
            guard item.id.isIdentifier, item.duration.isFinite, item.seconds.isFinite,
                  item.duration >= 0, item.seconds >= 0 else { continue }
            if let tombstone = removed[item.id], item.updated <= tombstone { continue }
            if let previous = map[item.id], previous.updated >= item.updated { continue }
            var latest = item
            if item.name.isEmpty || item.name == item.id, let previous = map[item.id] { latest.name = previous.name }
            map[item.id] = latest
            removed.removeValue(forKey: item.id)
        }
        entries = Array(map.values.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }.prefix(1000))
    }

    mutating func remove(_ ids: Set<String>, now: Date = .now) {
        for id in ids { removed[id] = now }
        entries.removeAll { ids.contains($0.id) }
    }
}

struct AccountState: Equatable, Sendable {
    var settings = AppPreferences()
    var annotations: [String: Annotation] = [:]
    var library = CatalogPreferences()
    var notes = PlaybackNotes()
    var history = WatchJournal()
    var queue: [CloudItem] = []
    var localRules: [String] = []
    var localNavigation: NavigationMemory?
    #if !arch(wasm32)
    var localHomeFolders: HomeFolders?
    #endif
    var localTabs: DriveTabs?
    var localPreviews: PreviewLimits?
    var localStreamLimit: Int?
    var filesDomain: UUID?
    var liveTransfers: Bool?
    var liveIndex: Bool?
    var transferAlerts: Bool?

    mutating func normalize() {
        settings.validate()
        library.roots = library.roots.filter { $0.folder && ($0.id.isEmpty || $0.id.isIdentifier) }.unique(by: \.id)
        for (id, policy) in library.policies {
            library.policies[id]?.providers = policy.providers.unique { $0 }
        }
        queue = queue.filter { $0.id.isIdentifier && $0.kind.playable }.unique(by: \.id)
        history.merge([])
    }
}

/// Kept out of the account's file and widget snapshots. Enabling external
/// services or automatic queries is a per-device decision.
struct ServiceKeys: Equatable, Sendable {
    var tmdb = ""
    // Per-device preference. Existing keychain entries have no such field.
    var tmdbEnabled: Bool?
    var metaTube = ""
    var metaTubeToken = ""
    var pornDBToken = ""
    var danmaku = ""
    var appID = ""
    var appSecret = ""
    var adultEnabled = false
    var parallelSites: Bool?
    var lookupLimit: Int?
    var enabledRules: Set<String> = []
    var allowWidget = false
}

// The example workspace is memory-only. Synthesize storage codecs in the
// Apple targets and SwiftPM tests without linking them into the Wasm preview.

#if !arch(wasm32)
extension CommentVisibility: Codable {}
extension AppPreferences: Codable {}
extension Annotation: Codable {}
extension Bookmark: Codable {}
extension SkipRule: Codable {}
extension PlaybackNotes: Codable {}
extension WatchJournal: Codable {}
extension AccountState: Codable {}
extension ServiceKeys: Codable {}
extension DisplayMode: Codable {}
extension SpeedDisplay: Codable {}
extension VideoFilter: Codable {}
extension Annotation.Mark: Codable {}
#endif
