import Foundation

/// Mirrors the six identity kinds in Droid's screen-bindings. Identification
/// changes grouping in this app only. No rename, move, or network match occurs.
enum PartKind: String, Sendable, Hashable, CaseIterable, Identifiable {
    case film = "Film", episode = "Episode", special = "Special", ova = "Ova", oad = "Oad", collection = "Collection"
    var id: Self { self }
    var title: String {
        switch self {
        case .film: L("电影")
        case .episode: L("单集")
        case .special: L("特别篇")
        case .ova: "OVA"
        case .oad: "OAD"
        case .collection: L("合辑")
        }
    }

    var acceptsSeason: Bool { self == .episode || self == .collection }
    var acceptsEpisode: Bool { self != .film }
}

struct VersionIdentity: Equatable, Sendable {
    var title: String
    var year: Int?
    var kind: PartKind
    var season: Int?
    var episode: Int?
    var last: Int?
    var partition: String

    var normalized: String { title.lowercased().filter { $0.isLetter || $0.isNumber } }

    var valid: Bool {
        guard title.utf8.count <= 1024, !normalized.isEmpty,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let colon = partition.firstIndex(of: ":") else { return false }
        let type = String(partition[..<colon])
        let id = String(partition[partition.index(after: colon)...])
        guard ["file", "local", "directory"].contains(type), id.isIdentifier || (id.isEmpty && type == "directory")
        else { return false }
        if let year, !(1800...2200).contains(year) { return false }
        if let season, !kind.acceptsSeason || !(1...999).contains(season) { return false }
        if let episode, !kind.acceptsEpisode || !(0...999).contains(episode) { return false }
        if kind == .episode && episode == nil { return false }
        if let last, kind != .collection || episode == nil || last <= (episode ?? 0) || last > 999 { return false }
        return true
    }

    var displaySeason: Int? {
        switch kind {
        case .film: nil
        case .episode: season ?? 1
        case .collection: season ?? 0
        case .special, .ova, .oad: 0
        }
    }

    var label: String {
        let number = episode.map { String($0) + (last.map { "–" + String($0) } ?? "") }
        return [year.map(String.init), kind.title, season.map { L("第 %@ 季").replacingOccurrences(of: "%@", with: String($0)) },
                number.map { L("第 %@ 集").replacingOccurrences(of: "%@", with: $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var scope: String { kind == .film ? "film" : "series" }

    func key(restricted: Bool) -> String {
        (restricted ? "private/" : "library/") + "manual/" + scope + "/" + partition + "/" + normalized + "/" + (year.map(String.init) ?? "")
    }

    func separated(fileID: String) -> Self {
        var copy = self
        copy.partition = "file:" + fileID
        return copy
    }

    init(title: String, year: Int? = nil, kind: PartKind, season: Int? = nil, episode: Int? = nil,
         last: Int? = nil, partition: String) {
        self.title = title.trimmed
        self.year = year
        self.kind = kind
        self.season = season
        self.episode = episode
        self.last = last
        self.partition = partition
    }

    init(_ part: MediaPart, in work: Work) {
        let kind = part.partKind ?? (part.through != nil ? .collection :
            part.season == 0 ? .special : part.episode == nil ? .film : .episode)
        self.init(title: work.title, year: work.year, kind: kind,
                  season: kind.acceptsSeason && (part.season ?? 0) > 0 ? part.season : nil, episode: part.episode,
                  last: part.through, partition: "directory:" + part.file.parent)
    }
}

struct VersionDraft: Equatable, Sendable {
    var title = ""
    var kind = PartKind.film
    var year = ""
    var season = ""
    var episode = ""
    var last = ""
    var partition = ""

    init() {}
    init(_ value: VersionIdentity) {
        title = value.title
        kind = value.kind
        year = value.year.map(String.init) ?? ""
        season = value.season.map(String.init) ?? ""
        episode = value.episode.map(String.init) ?? ""
        last = value.last.map(String.init) ?? ""
        partition = value.partition
    }

    var identity: VersionIdentity? {
        func number(_ text: String) -> Int? { text.trimmed.isEmpty ? nil : Int(text.trimmed) ?? -1 }
        let value = VersionIdentity(title: title, year: number(year), kind: kind,
                                    season: kind.acceptsSeason ? number(season) : nil,
                                    episode: kind.acceptsEpisode ? number(episode) : nil,
                                    last: kind == .collection ? number(last) : nil, partition: partition)
        return value.valid ? value : nil
    }
}

extension Catalog {
    func identity(for item: CloudItem, bindings: [String: LibraryBinding]) -> VersionIdentity {
        if let manual = bindings[item.id]?.identity, manual.valid { return manual }
        if let work = work(for: item.id), let part = work.parts.first(where: { $0.id == item.id }) {
            return VersionIdentity(part, in: work)
        }
        #if !arch(wasm32)
        let parsed = ScreenTitle.parse(item)
        let kind: PartKind = parsed.through != nil ? .collection :
            parsed.special ? .special : parsed.episode == nil ? .film : .episode
        return VersionIdentity(title: parsed.title, year: parsed.year, kind: kind,
                               season: kind.acceptsSeason ? parsed.season : nil,
                               episode: parsed.episode, last: parsed.through, partition: "directory:" + item.parent)
        #else
        return VersionIdentity(title: item.stem, kind: .film, partition: "directory:" + item.parent)
        #endif
    }

    /// Build on the unedited catalog, so restoring filename recognition never
    /// has to undo a chain of incremental merges. Restricted and normal
    /// entries cannot become versions of one another, even for imported IDs.
    func applyingVersions(_ bindings: [String: LibraryBinding]) -> Self {
        let manual = bindings.compactMapValues { binding -> VersionIdentity? in
            guard let value = binding.identity, value.valid else { return nil }
            return value
        }
        guard !manual.isEmpty else { return self }

        var anchors = [String: Int]()
        for (i, work) in works.enumerated() {
            for part in work.parts where manual[part.id] == nil {
                let key = VersionIdentity(part, in: work).key(restricted: work.category == .restricted)
                if anchors[key] == nil { anchors[key] = i }
            }
        }
        var result = works
        for i in result.indices { result[i].parts.removeAll(keepingCapacity: true) }
        for (i, work) in works.enumerated() {
            for var part in work.parts {
                guard let value = manual[part.id] else { result[i].parts.append(part); continue }
                let key = value.key(restricted: work.category == .restricted)
                if anchors[key] == nil {
                    let sameTitle = VersionIdentity(part, in: work).normalized == value.normalized && work.year == value.year
                    let infer: Shelf = value.kind == .film ? .film : .series
                    let category: Shelf = work.category == .restricted ? .restricted :
                        bindings[part.id]?.category ?? (sameTitle && work.episodic == (value.kind != .film) ? work.category : infer)
                    anchors[key] = result.count
                    result.append(Work(id: key, title: value.title, year: value.year, category: category, parts: [],
                                       root: work.root, metadata: sameTitle ? work.metadata : nil,
                                       poster: sameTitle ? work.poster : nil, backdrop: sameTitle ? work.backdrop : nil,
                                       confident: true, skipped: work.skipped))
                }
                guard let target = anchors[key] else { continue }
                if part.episode != value.episode || part.season != value.displaySeason || target != i { part.subtitle = nil }
                part.season = value.displaySeason
                part.episode = value.episode
                part.through = value.last
                part.partKind = value.kind
                result[target].parts.append(part)
            }
        }
        return Self(result.filter { !$0.parts.isEmpty }.map { work in
            var output = work
            output.parts.sort(by: MediaPart.precedes)
            return output
        })
    }
}

extension CatalogPreferences {
    mutating func setIdentity(_ identity: VersionIdentity?, for file: CloudItem, expected: VersionIdentity?) throws {
        guard file.id.isIdentifier, file.kind == .video, identity?.valid != false else { throw PikError.invalidInput }
        var current = corrections[file.id] ?? LibraryBinding()
        guard current.identity == expected else { throw PikError.stale }
        if var personal = current.personal {
            if let identity, identity.partition == current.identity?.partition || identity.partition == "file:" + file.id {
                personal.title = identity.title
                personal.year = identity.year
                guard personal.valid else { throw PikError.invalidInput }
                current.personal = personal
            } else { current.personal = nil }
        }
        current.identity = identity
        corrections[file.id] = current == LibraryBinding() ? nil : current
    }
}

#if !arch(wasm32)
extension VersionIdentity: Codable {}
extension PartKind: Codable {}
#endif
