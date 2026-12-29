import Foundation

/// A service can return multiple seasons under one search term. Only explicit,
/// unambiguous labels are mapped. Never infer episode order from array offsets.
struct CommentSeason: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let episodes: [String: String]

    var valid: Bool {
        guard (Int(id) ?? 0) > 0, !title.trimmed.isEmpty, title.utf8.count <= 1024,
              !episodes.isEmpty, episodes.count <= 4096 else { return false }
        return episodes.allSatisfy { slot, value in
            guard (Int(value) ?? 0) > 0 else { return false }
            let pair = slot.split(separator: ":", omittingEmptySubsequences: false)
            guard pair.count == 2, let kind = PartKind(rawValue: String(pair[0])),
                  let n = Int(pair[1]) else { return false }
            return Self.slot(kind: kind, episode: n) == slot
        }
    }

    static func storageKey(service: String, work: String, season: Int) -> String {
        // The service key is an endpoint fingerprint, never a URL or token.
        service + "." + String(season) + "." + Data(work.utf8).urlBase64
    }

    static func slot(kind: PartKind, episode: Int) -> String? {
        guard [.episode, .special, .ova, .oad].contains(kind), (0...9999).contains(episode) else { return nil }
        return kind.rawValue + ":" + String(episode)
    }

    static func slot(_ part: MediaPart) -> String? {
        guard let number = part.episode, part.through == nil else { return nil }
        return slot(kind: part.partKind ?? (part.season == 0 ? .special : .episode), episode: number)
    }

    func episode(for part: MediaPart) -> String? {
        Self.slot(part).flatMap { episodes[$0] }
    }

    static func sample(_ parts: [MediaPart], title: String) -> CommentSeason? {
        let keys = parts.compactMap(slot).unique(by: { $0 })
        guard !keys.isEmpty else { return nil }
        return CommentSeason(id: "1", title: title,
            episodes: Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, String($0.offset + 1001)) }))
    }

    #if !arch(wasm32)

    private static func remoteSlot(_ name: String, for season: Int) -> String? {
        let text = String(name.prefix(320)).trimmed
        guard !text.isEmpty else { return nil }
        // A range or compilation would make one ID ambiguous for multiple files.
        if text.captures(#"\bs\d{1,3}e\d+\s*(?:[-–~]\s*e?|e)\s*\d"#) != nil { return nil }
        if text.captures(#"\d\s*[-–~]\s*e?\d"#) != nil { return nil }
        if let explicit = text.captures(#"(?:^|[^a-z0-9])(?:s(?:eason)?\s*(\d{1,3})\s*[- ]*e(?:p(?:isode)?)?\s*|(\d{1,3})x)(\d{1,4})(?![0-9e])"#) {
            guard Int(explicit[1].isEmpty ? explicit[2] : explicit[1]) == season, let value = Int(explicit[3]) else { return nil }
            return slot(kind: .episode, episode: value)
        }
        if let special = text.captures(#"(?:^|[\s【\[])(sp(?:ecial)?|ova|oad|特别篇|特別篇|番外篇?)\s*(\d{1,4})(?![0-9])"#) {
            guard let n = Int(special[2]) else { return nil }
            let kind: PartKind = special[1].lowercased() == "ova" ? .ova : special[1].lowercased() == "oad" ? .oad : .special
            return slot(kind: kind, episode: n)
        }
        if let label = text.captures(#"(?:第\s*([0-9零〇一二两兩三四五六七八九十百]{1,4})\s*季\s*)?第\s*([0-9零〇一二两兩三四五六七八九十百]{1,4})\s*(?:集|话|話|回)"#) {
            func number(_ input: String) -> Int? {
                ScreenTitle.number(input)
            }
            guard label[1].isEmpty || number(label[1]) == season, let n = number(label[2]) else { return nil }
            return slot(kind: .episode, episode: n)
        }
        if let raw = text.captures(#"^(?:ep(?:isode)?\s*|e)?(\d{1,3})(?=\s|[:：.、-]|$)"#),
           let n = Int(raw[1]) {
            return slot(kind: .episode, episode: n)
        }
        return nil
    }

    static func matches(_ rows: [CommentEpisode], season: Int) -> [CommentSeason] {
        var grouped = [String: [String: Set<String>]]()
        var titles = [String: String]()
        var order = [String]()
        for row in rows {
            if Task.isCancelled { return [] }
            guard (Int(row.id) ?? 0) > 0, (Int(row.seriesID) ?? 0) > 0,
                  let slot = remoteSlot(row.name, for: season) else { continue }
            let id = row.seriesID
            if titles[id] == nil { order.append(id); titles[id] = row.series }
            grouped[id, default: [:]][slot, default: []].insert(row.id)
        }
        return order.compactMap { id in
            guard let title = titles[id], let slots = grouped[id] else { return nil }
            let episodes = slots.compactMapValues { $0.count == 1 ? $0.first : nil }
            let result = CommentSeason(id: id, title: title, episodes: episodes)
            return result.valid ? result : nil
        }
    }

    #endif
}

extension PlaybackNotes {
    func commentSeason(service: String, work: String, season: Int) -> CommentSeason? {
        commentSeasons?[CommentSeason.storageKey(service: service, work: work, season: season)]
    }

    mutating func bindComments(_ value: CommentSeason?, service: String, work: String, season: Int) {
        guard value?.valid != false else { return }
        let key = CommentSeason.storageKey(service: service, work: work, season: season)
        var seasons = commentSeasons ?? [:]
        seasons[key] = value
        commentSeasons = seasons.isEmpty ? nil : seasons
    }

    // A manually chosen single episode wins over the season. Older iOS
    // archives stored unscoped file IDs, which are discarded on a service
    // change. A new manual selection is scoped to the active service.
    func commentEpisode(service: String, work: String, part: MediaPart) -> String? {
        if let direct = commentEpisodes[service + ":" + part.id] ?? commentEpisodes[part.id] { return direct }
        guard let season = part.season else { return nil }
        return commentSeason(service: service, work: work, season: season)?.episode(for: part)
    }

    mutating func setCommentEpisode(_ episode: String?, fileID: String, service: String) {
        commentEpisodes[fileID] = nil
        commentEpisodes[service + ":" + fileID] = episode
    }

    mutating func clearLegacyEpisodes() {
        commentEpisodes = commentEpisodes.filter { entry in
            guard let separator = entry.key.firstIndex(of: ":") else { return false }
            let prefix = entry.key[..<separator]
            return prefix.count == 64 && prefix.allSatisfy(\.isHexDigit)
        }
    }
}

#if !arch(wasm32)
extension CommentSeason: Codable {}
#endif
