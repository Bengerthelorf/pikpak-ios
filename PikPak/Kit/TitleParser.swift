#if !arch(wasm32)
import Foundation

/// Filename grammar adapted from the Droid library. An ambiguous title is
/// playable locally but is never used to guess an external match.
struct ScreenTitle: Sendable, Equatable {
    var title: String
    var year: Int?
    var season: Int?
    var episode: Int?
    var through: Int?
    var height: Int?
    var codec: String?
    var subtitle: String?
    var special = false
    var confident = false

    static func normalize(_ text: String) -> String {
        let normalized = text.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(normalized.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static let digits = #"([0-9零〇一二两兩三四五六七八九十百]{1,4})"#
    private static let specials = #"(?:\b(?:SP(?:ecial)?|OVA|OAD)\b|特别篇|特別篇|特別編|番外篇?)\s*"# + digits + "?"
    private static let seasonPattern = #"(?:\b(?:season|saison|temporada|s)\s*([0-9]{1,3})(?![0-9])|第?\s*"# + digits + #"\s*(?:季|期|シーズン))"#
    private static let patterns: [(String, Bool)] = [
        (#"(?<![A-Za-z0-9])s(\d{1,3})\s*e(\d{1,4})(?:\s*(?:e|[-–]\s*e?)\s*(\d{1,4}))?(?!\d)"#, true),
        (#"\b(?:season|saison|temporada)\s*(\d{1,3})\s*[-– ]*\s*(?:episode|épisode|episodio|ep|e)\s*(\d{1,4})(?!\d)"#, true),
        (#"\b(\d{1,3})\s*x\s*(\d{1,3})(?:\s*[-–]\s*(\d{1,3}))?(?!\d)"#, true),
        ("第?\\s*" + digits + "\\s*(?:季|期|シーズン)\\s*[-– ]*第?\\s*" + digits + "\\s*(?:集|话|話|回)", true),
        ("第\\s*" + digits + "\\s*(?:集|话|話|回)", false),
        (#"(?<![a-z])(?:episode|épisode|episodio|folge|ep?|cap[ií]tulo)\s*[- ]*(\d{1,3})(?:\s*[-–]\s*(\d{1,3}))?(?!\d)"#, false),
        (#"(?:\s+[-–]\s*|\[)(\d{1,3})(?:\s*[-–]\s*(\d{1,3}))?(?:v[2-9])?(?=\s|]|$)"#, false),
    ]
    private static let codecPattern = #"\b([xh][ -]?26[456]|HEVC|AVC|VVC|AV1|VP[89]|MPEG[ -]?2)\b"#
    private static let sizePattern = #"\b(4320|2160|1440|1080|720|576|540|480|360)[pi]\b"#
    private static let sourcePattern = #"\b(?:web[ -]?(?:dl|rip)|blu[ -]?ray|bdrip|hdtv|dvdrip|remux|uhd|[248]k|10bit|hdr10?|dolby vision)\b"#
    private static let yearPattern = #"(?:^|[\s(\[])(18\d\d|19\d\d|20\d\d|21\d\d)(?=[\s)\]]|$)"#
    private static let surrounding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]{}()【】-_.–"))

    static func number(_ raw: String) -> Int? {
        if let value = Int(raw) { return value }
        guard !raw.isEmpty else { return nil }
        var current = 0, total = 0
        for letter in raw {
            if letter == "十" || letter == "百" {
                total += max(1, current) * (letter == "百" ? 100 : 10)
                current = 0
            } else if letter == "两" || letter == "兩" {
                current = current * 10 + 2
            } else if let value = "零一二三四五六七八九".firstIndex(of: letter == "〇" ? "零" : letter) {
                current = current * 10 + "零一二三四五六七八九".distance(from: "零一二三四五六七八九".startIndex, to: value)
            } else { return nil }
            if current > 9999 || total > 9999 { return nil }
        }
        return total + current
    }

    static func parse(_ file: CloudItem, parents: [CloudItem] = []) -> Self {
        let stem = String(file.stem.prefix(512)).precomposedStringWithCompatibilityMapping
        var text = stem.replacingOccurrences(of: #"(?<!\d)\.|\.(?!\d\b)|(?<=\d{3})\.|_"#, with: " ", options: .regularExpression)
        if let tag = text.captures(#"^\s*\[([^\[\]]{1,80})]\s*(?=\S)"#), Int(tag[1]) == nil {
            text.removeFirst(tag[0].count)
        }
        var parsed = Self(title: stem)
        func trim(_ text: String) -> String {
            text.trimmingCharacters(in: surrounding).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        func cut(_ marker: String) {
            guard let range = text.range(of: marker) else { return }
            text = String(text[..<range.lowerBound])
        }
        if let size = text.captures(sizePattern) { parsed.height = Int(size[1]) }
        else if let size = text.captures(#"\b([248])k\b"#) { parsed.height = Int(size[1]).map { $0 * 540 } }
        parsed.codec = text.captures(codecPattern)?[1].uppercased().replacingOccurrences(of: " ", with: "")
        for tag in [sizePattern, codecPattern, sourcePattern] {
            if let match = text.captures(tag) { cut(match[0]) }
        }
        for (pattern, hasSeason) in patterns {
            guard let match = text.captures(pattern) else { continue }
            parsed.season = hasSeason ? number(match[1]) : nil
            parsed.episode = number(match[hasSeason ? 2 : 1])
            let last = hasSeason ? 3 : 2
            if last < match.count, let end = number(match[last]), end > (parsed.episode ?? 0) { parsed.through = end }
            if let range = text.range(of: match[0]) { parsed.subtitle = trim(String(text[range.upperBound...])).nonempty }
            cut(match[0])
            break
        }
        if let sp = text.captures(specials) {
            parsed.special = true
            parsed.season = 0
            parsed.episode = number(sp[1]) ?? parsed.episode ?? 1
            cut(sp[0])
        }
        func splitSeason(_ value: String) -> (season: Int?, prefix: String) {
            guard let season = value.captures(seasonPattern), let range = value.range(of: season[0]) else { return (nil, value) }
            return (number(season[1]) ?? number(season[2]), trim(String(value[..<range.lowerBound])))
        }
        let explicit = splitSeason(text)
        if let season = explicit.season {
            parsed.season = parsed.season ?? season
            text = explicit.prefix
        }
        if let directory = parents.last {
            let parent = splitSeason(directory.name)
            if parsed.episode == nil, parent.season != nil, let number = Int(trim(text)), (1...999).contains(number) {
                parsed.episode = number
                text = ""
            }
            if parsed.episode != nil {
                parsed.season = parsed.season ?? parent.season
                if trim(text).isEmpty {
                    text = parent.prefix.nonempty ?? parents.dropLast().last?.name ?? ""
                }
            }
        }
        if parsed.episode != nil { parsed.season = parsed.season ?? 1 }
        if let year = text.captures(yearPattern), let range = text.range(of: year[0]),
           !trim(String(text[..<range.lowerBound])).isEmpty {
            parsed.year = Int(year[1])
            cut(year[0])
        }
        let title = trim(text)
        parsed.title = title.nonempty ?? stem
        let likelyPersonal = title.captures(#"^(?:IMG|VID|DSC|DJI|PXL|Screen[ -]?Recording|录屏|屏幕录制)[ -]?\d"#) != nil
        parsed.confident = !title.isEmpty && !likelyPersonal &&
            (parsed.year != nil || parsed.episode != nil || parsed.height != nil || parsed.codec != nil)
        return parsed
    }
}
#endif
