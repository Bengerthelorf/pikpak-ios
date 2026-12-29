#if !arch(wasm32)
import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

enum TextEncoding {
    static func decode(_ data: Data, as choice: CaptionEncoding = .auto) -> String? {
        let order: [CaptionEncoding]
        if choice != .auto { order = [choice] }
        else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) { order = [.utf16] }
        else { order = [.utf8, .gb18030, .big5, .sjis, .windows1252] }
        for choice in order {
            let encoding: String.Encoding
            switch choice {
            case .auto: continue
            case .utf8: encoding = .utf8
            case .utf16:
                if data.starts(with: [0xfe, 0xff]) || data.starts(with: [0xff, 0xfe]) { encoding = .utf16 }
                else {
                    let prefix = data.prefix(512).enumerated().filter { $0.element == 0 }
                    let odd = prefix.filter { $0.offset % 2 == 1 }.count
                    encoding = odd > prefix.count / 2 ? .utf16LittleEndian : .utf16BigEndian
                }
            case .gb18030, .big5:
                #if canImport(CoreFoundation)
                let charset = choice == .gb18030 ? CFStringEncodings.GB_18030_2000 : .big5
                let raw = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(charset.rawValue))
                encoding = String.Encoding(rawValue: raw)
                #else
                continue
                #endif
            case .sjis: encoding = .shiftJIS
            case .windows1252: encoding = .windowsCP1252
            }
            if let text = String(data: data, encoding: encoding) {
                return text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
            }
        }
        return nil
    }

    static func local(_ url: URL, limit: Int = 8 << 20) throws -> Data {
        #if os(iOS) || os(macOS)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        guard try ContentID.length(url) <= Int64(limit) else { throw PikError.oversized }
        return try Data(contentsOf: url)
    }
}

struct SubtitleTrack: Sendable {
    struct Cue: Equatable, Sendable {
        let start: Double
        let end: Double
        let text: String
    }
    let name: String
    let cues: [Cue]
    private let maxEnds: [Double]

    init(_ data: Data, name: String, encoding: CaptionEncoding = .auto) throws {
        guard data.count <= 8 << 20 else { throw PikError.oversized }
        guard let raw = TextEncoding.decode(data, as: encoding) else { throw PikError.malformed }
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        let ext = (name as NSString).pathExtension.lowercased()
        let parsed: [Cue]
        if ["ass","ssa"].contains(ext) || lines.contains(where: { $0.trimmed.lowercased() == "[events]" }) {
            parsed = try Self.ass(lines)
        } else { parsed = try Self.timed(lines) }
        guard !parsed.isEmpty else { throw PikError.malformed }
        self.name = name
        self.cues = parsed.sorted { $0.start < $1.start }
        var maxEnd = 0.0
        self.maxEnds = cues.map { maxEnd = max(maxEnd, $0.end); return maxEnd }
    }

    /// Return all overlapping cues at the requested time, including after a
    /// seek backwards. A positive delay moves subtitle presentation later.
    func text(at seconds: Double, delay: Double = 0) -> String? {
        let t = seconds - delay
        guard t.isFinite, t >= 0 else { return nil }
        var i = cues.partitionIndex { $0.start > t } - 1
        var lines = [String]()
        let minIndex = max(0, i - 150)
        while i >= minIndex && maxEnds[i] > t && lines.count < 6 {
            if cues[i].end > t { lines.append(cues[i].text) }
            i -= 1
        }
        return lines.reversed().joined(separator: "\n").nonempty
    }

    static func clock(_ text: String) -> Double? {
        let raw = text.trimmed.replacingOccurrences(of: ",", with: ".")
        let parts = raw.components(separatedBy: ":")
        guard parts.count == 2 || parts.count == 3, let minutes = Int(parts[parts.count - 2]),
              let seconds = Double(parts[parts.count - 1]), seconds.isFinite,
              minutes >= 0, minutes < 60, seconds >= 0, seconds < 60 else { return nil }
        let hours = parts.count == 3 ? Int(parts[0]) : 0
        guard let hours, hours >= 0, hours <= 1000 else { return nil }
        return Double(hours * 3600 + minutes * 60) + seconds
    }

    private static func clean(_ raw: String) -> String {
        String(raw.prefix(4096))
            .replacingOccurrences(of: #"\{\\[^}]{0,600}\}|<[^>]{1,256}>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&").trimmed
    }

    private static func timed(_ lines: [String]) throws -> [Cue] {
        var output: [Cue] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            i += 1
            guard let arrow = line.range(of: "-->") else { continue }
            let left = String(line[..<arrow.lowerBound])
            let right = String(line[arrow.upperBound...].split(whereSeparator: \.isWhitespace).first ?? "")
            guard let start = clock(left), let end = clock(right), end > start else { continue }
            var rows = [String]()
            while i < lines.count && !lines[i].trimmed.isEmpty && !lines[i].contains("-->") {
                if rows.count < 10 { rows.append(lines[i]) }
                i += 1
            }
            let text = clean(rows.joined(separator: "\n"))
            if !text.isEmpty { output.append(Cue(start: start, end: end, text: text)) }
            if output.count > 50_000 { throw PikError.oversized }
        }
        return output
    }

    private static func ass(_ lines: [String]) throws -> [Cue] {
        var output: [Cue] = []
        var columns = ["layer","start","end","style","name","marginl","marginr","marginv","effect","text"]
        var events = true
        for line in lines {
            let raw = line.trimmed
            if raw.hasPrefix("[") { events = raw.lowercased() == "[events]"; continue }
            guard events, let colon = raw.firstIndex(of: ":") else { continue }
            let kind = raw[..<colon].lowercased()
            let body = raw[raw.index(after: colon)...]
            if kind == "format" {
                let names = body.split(separator: ",").map { String($0).trimmed.lowercased() }
                if names.count <= 32 && names.last == "text" { columns = names }
                continue
            }
            guard kind == "dialogue", let a = columns.firstIndex(of: "start"), let b = columns.firstIndex(of: "end") else { continue }
            let parts = body.split(separator: ",", maxSplits: columns.count - 1, omittingEmptySubsequences: false)
            guard parts.count == columns.count, let start = clock(String(parts[a])), let end = clock(String(parts[b])), end > start else { continue }
            let text = clean(String(parts.last ?? ""))
            if !text.isEmpty { output.append(Cue(start: start, end: end, text: text)) }
            if output.count > 50_000 { throw PikError.oversized }
        }
        return output
    }

    static func matches(_ file: CloudItem, in files: [CloudItem],
                        preferring language: CaptionLanguage? = nil) -> [CloudItem] {
        let stem = file.stem.lowercased()
        return files.filter { other in
            guard other.kind == .subtitle, other.parent == file.parent else { return false }
            let title = other.stem.lowercased()
            return title == stem || ["."," ","_","-"].contains(where: { title.hasPrefix(stem + $0) })
        }.sorted { a, b in
            if let language {
                let left = language.score(String(a.stem.dropFirst(stem.count)))
                let right = language.score(String(b.stem.dropFirst(stem.count)))
                if left != right { return left > right }
            }
            return (a.name.count, a.id) < (b.name.count, b.id)
        }
    }
}

extension Array {
    func partitionIndex(_ second: (Element) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let middle = lo + (hi - lo) / 2
            if second(self[middle]) { hi = middle }
            else { lo = middle + 1 }
        }
        return lo
    }
}

#endif

struct RepeatRange: Sendable, Equatable {
    var start: Double
    var end: Double
    var valid: Bool { start.isFinite && end.isFinite && start >= 0 && end >= start + 0.25 }
    func includes(_ seconds: Double) -> Bool { valid && seconds >= start && seconds < end }
}

#if !arch(wasm32)
extension RepeatRange: Codable {}
#endif
