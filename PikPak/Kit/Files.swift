import Foundation

enum FileKind: String, CaseIterable, Identifiable, Sendable {
    case folder, video, image, audio, subtitle, archive, torrent, document, other

    init(name: String, folder: Bool = false) {
        if folder { self = .folder; return }
        switch (name as NSString).pathExtension.lowercased() {
        case "mp4", "mkv", "mov", "avi", "webm", "ts", "m2ts", "m4v", "wmv", "flv", "rmvb", "m3u8", "mpg", "mpeg": self = .video
        case "png", "jpg", "jpeg", "heic", "heif", "avif", "tiff", "gif", "bmp", "webp", "dng": self = .image
        case "mp3", "wav", "aac", "ogg", "flac", "m4a", "opus", "alac", "aiff", "m4b": self = .audio
        case "srt", "vtt", "ass", "ssa": self = .subtitle
        case "zip", "7z", "rar", "tar", "gz", "bz2": self = .archive
        case "torrent": self = .torrent
        case "md", "txt", "json", "csv", "pdf", "xml", "log", "ini", "docx", "doc", "ppt", "pptx", "xlsx", "xls",
             "yaml", "yml", "toml", "pages", "numbers", "key", "rtf", "epub": self = .document
        default: self = .other
        }
    }
    var id: Self { self }
    var title: String {
        switch self {
        case .folder: L("文件夹")
        case .video: L("视频")
        case .image: L("图片")
        case .audio: L("音频")
        case .subtitle: L("字幕")
        case .archive: L("压缩包")
        case .torrent: L("种子文件")
        case .document: L("文稿")
        case .other: L("其他")
        }
    }
    var symbol: String {
        switch self {
        case .folder: "folder.fill"
        case .video: "film.fill"
        case .image: "photo.fill"
        case .audio: "music.note"
        case .subtitle: "captions.bubble.fill"
        case .archive: "doc.zipper"
        case .torrent: "arrow.down.doc.fill"
        case .document: "doc.text.fill"
        case .other: "doc.fill"
        }
    }
    var playable: Bool { self == .video || self == .audio }
}

struct CloudItem: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var parent: String
    var folder: Bool
    var bytes: Int64?
    var modified: Date?
    var created: Date?
    var starred: Bool
    var thumbnail: URL?
    var hash: String?

    var kind: FileKind { FileKind(name: name, folder: folder) }
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    var stem: String { (name as NSString).deletingPathExtension }
    static var root: CloudItem { CloudItem(id: "", name: L("云盘"), folder: true) }

    init(id: String, name: String, parent: String = "", folder: Bool = false, bytes: Int64? = nil,
         modified: Date? = nil, created: Date? = nil, starred: Bool = false, thumbnail: URL? = nil, hash: String? = nil) {
        self.id = id
        self.name = name
        self.parent = parent
        self.folder = folder
        self.bytes = bytes
        self.modified = modified
        self.created = created
        self.starred = starred
        self.thumbnail = thumbnail
        self.hash = hash
    }

    #if !arch(wasm32)
    init(_ data: JSON, parent fallback: String = "") throws {
        let id = try data["id"].required().validID()
        let parent = data["parent_id"].text.nonempty ?? (data["parent_id"] == .null ? fallback : "")
        guard parent != id, parent.isEmpty || parent.isIdentifier else { throw PikError.malformed }
        self.init(id: id, name: try data["name"].required(), parent: parent,
                  folder: data["kind"].text.lowercased().hasSuffix("folder"), bytes: data["size"].size,
                  modified: data["modified_time"].date, created: data["created_time"].date,
                  starred: data["starred"].flag == true || data["tags"].list.contains { $0["name"].text == "STAR" },
                  thumbnail: data["thumbnail_link"].url, hash: data["hash"].text.nonempty?.uppercased())
    }
    #endif
}

enum Listing: Hashable, Sendable {
    case folder(String), starred, trash
    var parent: String {
        if case .folder(let id) = self { return id }
        return "*"
    }
    #if !arch(wasm32)
    var filters: JSON {
        var filters: JSON = ["phase": ["eq": "PHASE_TYPE_COMPLETE"], "trashed": ["eq": .bool(self == .trash)]]
        if self == .starred { filters["system_tag"] = ["in": "STAR"] }
        return filters
    }
    #endif
}

struct MediaSource: Identifiable, Sendable, Hashable {
    let id: String
    let label: String
    let url: URL?
    let original: Bool
    let height: Int?
    var requiresQuota = false
    var width: Int?
    var codec: String?
    var available: Bool { url != nil && !requiresQuota }
    var title: String {
        if original, let height { return L("原画") + " · \(height)p" }
        return original ? L("原画") : label
    }

    static let resolutions = [0, 2160, 1440, 1080, 720, 480, 360]

    static func preferred(_ items: [Self], height: Int) -> Self? {
        let enabled = items.filter(\.available)
        let original = enabled.first(where: \.original)
        if height <= 0 { return original ?? enabled.max { ($0.height ?? 0) < ($1.height ?? 0) } }
        let transcodes = enabled.filter { !$0.original && $0.height != nil }
        let lower = transcodes.filter { ($0.height ?? 0) <= height }.max { ($0.height ?? 0) < ($1.height ?? 0) }
        let higher = transcodes.filter { ($0.height ?? 0) > height }.min { ($0.height ?? 0) < ($1.height ?? 0) }
        return lower ?? higher ?? original ?? enabled.first
    }
}

struct FileDetails: Sendable {
    let item: CloudItem
    let sources: [MediaSource]
    let download: URL?
    let mime: String
    let duration: Double?
    let archiveID: String?

    var originalDescription: String? {
        guard let source = sources.first(where: \.original) else { return nil }
        let size = source.height.map { height in
            source.width.map { "\($0) × \(height)" } ?? "\(height)p"
        }
        return [size, source.codec].compactMap { $0 }.joined(separator: " · ").nonempty
    }

    #if !arch(wasm32)
    init(_ data: JSON) throws {
        item = try CloudItem(data)
        let media = data["medias"].list
        var options: [MediaSource] = []
        for (i, variant) in media.enumerated() where variant["is_visible"].flag != false {
            let name = variant["media_name"].text.trimmed
            let quality = name.lowercased()
            let hint = quality == "4k" ? 2160 : (quality.hasSuffix("p") ? Int(quality.dropLast()) : nil)
            let height = variant["video"]["height"].integer.flatMap { $0 > 0 ? $0 : nil } ?? hint
            let label = name.nonempty ?? height.map { "\($0)p" } ?? L("视频")
            options.append(MediaSource(id: variant["media_id"].text.nonempty ?? String(i), label: label,
                                       url: variant["link"]["url"].url, original: variant["is_origin"].flag == true,
                                       height: height.flatMap { $0 > 0 ? $0 : nil },
                                       requiresQuota: variant["need_more_quota"].flag == true,
                                       width: variant["video"]["width"].integer.flatMap { $0 > 0 ? $0 : nil },
                                       codec: variant["video"]["video_codec"].text.nonempty.map { String($0.prefix(60)) }))
        }
        let original = options.first { $0.original && $0.available }
        download = original?.url ?? data["web_content_link"].url ?? data["links"]["application/octet-stream"]["url"].url
        // A download URL must never override a hidden or quota-limited media rendition.
        if media.isEmpty, let download {
            options = [MediaSource(id: "file", label: L("原画"), url: download, original: true, height: nil)]
        }
        // An unavailable duplicate must not shadow a working link with the same media ID.
        let usable = Set(options.filter(\.available).map(\.id))
        sources = options.filter { $0.available || !usable.contains($0.id) }.unique(by: \.id)
        mime = data["mime_type"].text
        duration = media.lazy.filter { $0["is_visible"].flag != false }
            .compactMap { $0["video"]["duration"].number }.first { $0.isFinite && $0 > 0 }
        let archive = data["apps"].list.first { $0["id"].text == "decompress" && $0["is_default"].flag == true }
        archiveID = archive.flatMap { URLComponents(string: $0["link"].text) }?.queryItems?.first { $0.name == "gcid" }?.value
    }
    #endif
}

struct HistoryEntry: Identifiable, Sendable, Equatable {
    var id: String
    var name: String
    var seconds: Double
    var duration: Double
    var updated: Date
    var markedWatched: Bool = false
    var fraction: Double {
        guard duration.isFinite, duration > 0, seconds.isFinite else { return 0 }
        return min(1, max(0, seconds / duration))
    }

    // Keep Android's separate completion and restart thresholds. Five percent
    // of a long movie can still contain an entire scene.
    var finished: Bool {
        if markedWatched { return true }
        guard duration.isFinite, duration > 0, seconds.isFinite else { return false }
        return duration - seconds <= min(5, duration / 20)
    }

    var resume: Double {
        guard !finished, seconds.isFinite, seconds > 3, duration.isFinite, duration >= 0 else { return 0 }
        return duration > 0 && duration - seconds <= 10 ? 0 : seconds
    }
    var item: CloudItem { CloudItem(id: id, name: name) }

    init(id: String, name: String, seconds: Double, duration: Double, updated: Date = .now, markedWatched: Bool = false) {
        self.id = id
        self.name = name
        self.seconds = seconds
        self.duration = duration
        self.updated = updated
        self.markedWatched = markedWatched
    }
    #if !arch(wasm32)
    init?(event: JSON) {
        guard ["TYPE_PLAY", ""].contains(event["type"].text),
              let id = event["file_id"].text.nonempty ?? event["reference_resource"]["id"].text.nonempty,
              id.isIdentifier else { return nil }
        let name = event["reference_resource"]["name"].text.nonempty ?? event["file_name"].text
        self.init(id: id, name: name.nonempty ?? id, seconds: max(0, event["params"]["play_seconds"].number ?? 0),
                  duration: max(0, event["params"]["play_duration"].number ?? 0),
                  updated: event["updated_time"].date ?? event["created_time"].date ?? .distantPast)
    }
    #endif
}

#if !arch(wasm32)
extension FileKind: Codable {}
extension CloudItem: Codable {}
extension HistoryEntry: Codable {}
#endif
