import Foundation

enum Shelf: String, CaseIterable, Identifiable, Sendable {
    case film, series, anime, variety, concert, documentary, unknown, restricted
    var id: Self { self }
    var title: String {
        switch self {
        case .film: L("电影")
        case .series: L("电视剧")
        case .anime: L("动漫")
        case .variety: L("综艺")
        case .concert: L("演唱会")
        case .documentary: L("纪录片")
        case .unknown: L("未分类")
        case .restricted: L("成人影片")
        }
    }
    var canSearchComments: Bool { self != .unknown && self != .restricted }

    static func classify(_ ids: Set<Int>, title: String, series: Bool) -> Shelf {
        if title.captures(#"演唱[会會]|巡[回迴]演出|コンサート|콘서트|\b(?:concert film|in concert|concert tour|tour live)\b"#) != nil ||
            (ids.contains(10402) && title.captures(#"\b(?:concerts?|live (?:at|in|from)|world tour)\b"#) != nil) { return .concert }
        if ids.contains(99) { return .documentary }
        if ids.contains(16) { return .anime }
        if !ids.isDisjoint(with: [10764, 10767]) { return .variety }
        return series ? .series : .film
    }
}

enum MetadataProvider: String, CaseIterable, Identifiable, Sendable {
    case tmdb, metaTube, rules, pornDB, embedded, personal
    var id: Self { self }
    var title: String {
        switch self {
        case .personal: L("本地资料")
        case .tmdb: "TMDB"
        case .metaTube: "MetaTube"
        case .embedded: L("本机 MetaTube")
        case .rules: L("本机 JSON 来源")
        case .pornDB: "ThePornDB"
        }
    }
}

struct FolderPolicy: Equatable, Sendable {
    var providers: [MetadataProvider] = [.tmdb]
    var excluded = Set<String>()
    var category: Shelf?
    var automatic = true
}

struct Person: Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var role: String?
    var portrait: URL?
    var biography: String?
    var birthday: String?
    var origin: String?
    var credits: [ScreenFacts.Credit]?
    var profession: String?
    var deathday: String?
    var highlights: [String]?
}

struct Metadata: Identifiable, Sendable, Equatable {
    var provider: MetadataProvider
    var key: String
    var title: String
    var original: String?
    var year: Int?
    var summary: String?
    var category: Shelf
    var series = false
    var rating: Double?
    var minutes: Int?
    var genres: [String] = []
    var cast: [Person] = []
    var directors: [String] = []
    var posters: [URL] = []
    var stills: [URL] = []
    var code: String?
    var facts: ScreenFacts?
    var id: String { provider.rawValue + "/" + key }
}

struct LibraryBinding: Equatable, Sendable {
    var match: String?
    var title: String?
    var season: Int?
    var episode: Int?
    var category: Shelf?
    var poster: URL?
    var backdrop: URL?
    var skipped = false
    var identity: VersionIdentity?
    var personal: PersonalDescription?
}

struct CatalogPreferences: Equatable, Sendable {
    var roots: [CloudItem] = []
    var policies: [String: FolderPolicy] = [:]
    var corrections: [String: LibraryBinding] = [:]
    var metadata: [String: Metadata] = [:]
    var favoriteIDs = Set<String>()
    var selectedSeasons: [String: Int] = [:]
    var selectedSource: [String: String] = [:]
    var collections: [ShelfRule]?
}

struct MediaPart: Hashable, Sendable, Identifiable {
    let file: CloudItem
    var season: Int?
    var episode: Int?
    var through: Int?
    var subtitle: String?
    var height: Int?
    var codec: String?
    var partKind: PartKind?
    var id: String { file.id }
    var episodeLabel: String {
        guard let episode else { return file.stem }
        let range = through.map { "–\($0)" } ?? ""
        return L("第 %@ 集").replacingOccurrences(of: "%@", with: String(episode) + range) + (subtitle.map { "  " + $0 } ?? "")
    }
    var quality: String {
        [height.map { "\($0)p" }, codec, file.bytes.map(Display.bytes)].compactMap { $0 }.joined(separator: " · ")
    }
    var slot: String {
        let slot = "\(season ?? -1).\(episode ?? -1)"
        if let through { return slot + "–" + String(through) }
        if let partKind, [.ova, .oad, .collection].contains(partKind) { return slot + "." + partKind.rawValue }
        return slot
    }
    static func precedes(_ a: Self, _ b: Self) -> Bool {
        let left = (a.season ?? -1, a.episode ?? -1, a.slot, -(a.height ?? 0), a.id)
        let right = (b.season ?? -1, b.episode ?? -1, b.slot, -(b.height ?? 0), b.id)
        return left < right
    }
}

struct Work: Sendable, Identifiable {
    var id: String
    var title: String
    var year: Int?
    var category: Shelf
    var parts: [MediaPart]
    var root: String
    var metadata: Metadata?
    var poster: URL?
    var backdrop: URL?
    var confident = false
    var skipped = false
    var seasons: [Int] { Set(parts.compactMap(\.season)).sorted() }
    var added: Date { parts.compactMap { $0.file.created ?? $0.file.modified }.max() ?? .distantPast }
    var posterURL: URL? { poster ?? metadata?.posters.first ?? parts.first?.file.thumbnail }
    var backdropURL: URL? { category == .restricted ? posterURL : backdrop ?? metadata?.stills.first ?? posterURL }
    var genres: [String] { metadata?.genres ?? [] }
    var episodic: Bool { !seasons.isEmpty }
    var label: String { [year.map(String.init), category.title].compactMap { $0 }.joined(separator: " · ") }

    func order(choices: [String: String], history: [HistoryEntry] = []) -> [MediaPart] {
        playback(history: history, choices: choices).ordered
    }

    /// A season selected on a detail page limits both resume and advance.
    /// Continuing from the library or player can still cross a season boundary.
    func next(history: [HistoryEntry], choices: [String: String], inSeason season: Int? = nil) -> MediaPart? {
        playback(history: history, choices: choices, inSeason: season).next
    }

    /// Resolve every episode once. A valid explicit selection takes precedence
    /// over recent playback of another edition. A disappeared or reassigned
    /// file must never point the button at a different episode.
    func playback(history: [HistoryEntry], choices: [String: String], inSeason season: Int? = nil)
        -> (ordered: [MediaPart], next: MediaPart?) {
        let scope = season.map { number in parts.filter { $0.season == number } } ?? parts
        guard scope.count > 1 else { return (scope, scope.first) }
        var files = [String: MediaPart]()
        for part in scope { files[part.id] = part }

        var watched = [String: HistoryEntry]()
        var latest: (slot: String, time: Date)?
        for entry in history {
            guard let part = files[entry.id], entry.finished || entry.resume > 0 else { continue }
            let slot = part.slot
            if let previous = watched[slot], previous.updated >= entry.updated { continue }
            watched[slot] = entry
            if let latest, latest.time >= entry.updated { continue }
            latest = (slot, entry.updated)
        }

        let ordered = scope.unique(by: \.slot).map { first in
            let slot = first.slot
            if let picked = choices[id + ":" + slot], let match = files[picked], match.slot == slot { return match }
            if let entry = watched[slot], let match = files[entry.id] { return match }
            return first
        }
        guard let slot = latest?.slot, let index = ordered.firstIndex(where: { $0.slot == slot }) else {
            return (ordered, ordered.first)
        }
        if watched[slot]?.finished == true, ordered.indices.contains(index + 1) {
            return (ordered, ordered[index + 1])
        }
        return (ordered, ordered[index])
    }
}

struct Catalog: Sendable {
    let works: [Work]
    let byFile: [String: Int]

    init(_ items: [Work] = []) {
        works = items
        var lookup = [String: Int]()
        for (i, work) in items.enumerated() {
            for part in work.parts { lookup[part.id] = i }
        }
        byFile = lookup
    }

    func work(for file: String) -> Work? { byFile[file].map { works[$0] } }

    #if !arch(wasm32)
    static func build(_ index: DriveIndex, preferences: CatalogPreferences) throws -> Self {
        // A more specific root owns its subtree. It must never inherit a less
        // restrictive parent policy merely because the parent was scanned first.
        var groups = [String: Work]()
        let roots = Set(preferences.roots.map(\.id))
        for root in preferences.roots.unique(by: \.id) {
            let policy = preferences.policies[root.id] ?? FolderPolicy()
            let omit = policy.excluded.union(roots.subtracting([root.id]))
            let descendants = index.descendants(of: root.id, excluding: omit)
            for file in descendants where file.kind == .video {
                try Task.checkCancellation()
                let parsed = ScreenTitle.parse(file, parents: index.path(file))
                let override = preferences.corrections[file.id] ?? LibraryBinding()
                let match = override.skipped ? nil : override.match.flatMap { preferences.metadata[$0] }
                let season = override.season ?? parsed.season
                let episode = override.episode ?? parsed.episode
                let name = override.title?.trimmed.nonempty ?? match?.title ?? parsed.title
                let titleKey = ScreenTitle.normalize(name).nonempty ?? file.id
                let year = match?.year ?? parsed.year
                let series = episode != nil || season != nil
                let fallback: Shelf = series ? .series : parsed.confident ? .film : .unknown
                let category = policy.category == .restricted ? Shelf.restricted :
                    override.category ?? match?.category ?? policy.category ?? fallback
                let base: String
                if let match { base = match.id }
                else if series { base = "series/" + titleKey + "/" + (year.map(String.init) ?? "") }
                else if let year { base = "movie/" + titleKey + "/\(year)" }
                else { base = "single/" + file.id }
                let key = (category == .restricted ? "private/" : "library/") + base + (override.skipped ? "/skip" : "")
                let part = MediaPart(file: file, season: season, episode: episode, through: parsed.through, subtitle: parsed.subtitle,
                                     height: parsed.height, codec: parsed.codec)
                if groups[key] == nil {
                    groups[key] = Work(id: key, title: name, year: year, category: category, parts: [], root: root.id,
                                       metadata: match, poster: override.poster, backdrop: override.backdrop,
                                       confident: parsed.confident, skipped: override.skipped)
                }
                groups[key]?.parts.append(part)
                if let url = override.poster { groups[key]?.poster = url }
                if let url = override.backdrop { groups[key]?.backdrop = url }
            }
        }
        let ordered = groups.values.map { group in
            var result = group
            result.parts.sort(by: MediaPart.precedes)
            return result
        }.sorted {
            let comparison = $0.title.localizedStandardCompare($1.title)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
        return Self(ordered).applying(preferences.corrections)
    }
    #endif
}

#if !arch(wasm32)
extension FolderPolicy: Codable {}
extension Person: Codable {}
extension Metadata: Codable {}
extension LibraryBinding: Codable {}
extension CatalogPreferences: Codable {}
extension Shelf: Codable {}
extension MetadataProvider: Codable {}
#endif
