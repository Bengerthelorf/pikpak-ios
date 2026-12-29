#if !arch(wasm32)
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct TimedComment: Equatable, Sendable, Codable {
    let start: Double
    let mode: Int
    let color: Int
    let text: String

    init?(_ parameters: String, message: String, xml: Bool) {
        let values = parameters.split(separator: ",", maxSplits: 4, omittingEmptySubsequences: false)
        let text = String(message.prefix(200)).replacingOccurrences(of: "\n", with: " ").trimmed
        guard values.count >= 2, let seconds = Double(values[0]), seconds.isFinite, (0...2147483647).contains(seconds),
              let mode = Int(values[1]), [1,4,5].contains(mode), !text.isEmpty else { return nil }
        let position = xml ? 3 : 2
        let rgb = values.indices.contains(position) ? Int(values[position]) : nil
        self.start = seconds
        self.mode = mode
        self.color = (rgb ?? 0xffffff) & 0xffffff
        self.text = text
    }
}

struct CommentTrack: Sendable {
    let list: [TimedComment]
    init(comments: [TimedComment]) throws {
        guard comments.count <= 50_000 else { throw PikError.oversized }
        list = comments.sorted { $0.start < $1.start }
    }

    init(data: JSON) throws {
        let rows = try data["comments"].requireList()
        guard rows.count <= 50_000 else { throw PikError.oversized }
        try self.init(comments: rows.compactMap { TimedComment($0["p"].text, message: $0["m"].text, xml: false) })
    }

    init(xml data: Data) throws {
        guard data.count <= 8 << 20 else { throw PikError.oversized }
        guard let decoded = TextEncoding.decode(data), !decoded.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !decoded.localizedCaseInsensitiveContains("<!ENTITY"), !decoded.contains("\u{0}") else { throw PikError.malformed }
        let parser = XMLParser(data: Data(decoded.utf8))
        let collector = CommentReader()
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = collector
        let success = parser.parse()
        if collector.tooLarge { throw PikError.oversized }
        guard success, collector.depth == 0 else { throw PikError.malformed }
        try self.init(comments: collector.rows)
    }

    func visible(at timestamp: Double, delay: Double = 0, duration: Double, limit: Int = 150) -> ArraySlice<TimedComment> {
        let seconds = timestamp - delay
        guard seconds.isFinite, seconds >= 0, duration > 0 else { return [] }
        let end = list.partitionIndex { $0.start > seconds }
        let start = list.partitionIndex { $0.start > seconds - duration }
        return list[max(start, end - max(0, limit))..<end]
    }
}

private final class CommentReader: NSObject, XMLParserDelegate {
    var rows = [TimedComment]()
    var tooLarge = false
    var depth = 0
    private var parameters: String?
    private var buffer = ""
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        depth += 1
        if depth > 32 { tooLarge = true; parser.abortParsing(); return }
        if elementName == "d" { parameters = attributeDict["p"]; buffer = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if parameters != nil, buffer.count < 200 { buffer += string.prefix(200) }
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        depth -= 1
        guard elementName == "d", let parameters else { return }
        defer { self.parameters = nil }
        if let comment = TimedComment(parameters, message: buffer, xml: true) {
            if rows.count >= 50_000 { tooLarge = true; parser.abortParsing(); return }
            rows.append(comment)
        }
    }
}

struct CommentEpisode: Identifiable, Equatable, Sendable {
    let id: String
    let series: String
    let name: String
    let seriesID: String
    var title: String { [series, name].filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct CommentService: Sendable {
    // Only the signed request uses this resource. Keep it out of personal
    // credentials, backups, extensions and the settings text fields.
    struct Credentials: Decodable, Sendable {
        let appId: String
        let appSecret: String
    }

    static let bundled: Credentials? = {
        #if os(iOS)
        guard let url = Bundle.main.url(forResource: "DandanPlay", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(Credentials.self, from: data),
              !value.appId.trimmed.isEmpty, !value.appSecret.trimmed.isEmpty else { return nil }
        return value
        #else
        return nil
        #endif
    }()

    let endpoint: URL
    let custom: Bool
    let appID: String
    let secret: String
    let http: any HTTPTransport
    var identifier: String { Digest.sha256(Data((endpoint.absoluteString + "|" + appID).utf8)).hex }

    init(keys: ServiceKeys, http: any HTTPTransport = HTTPClient.shared,
         bundled: Credentials? = CommentService.bundled) throws {
        self.http = http
        custom = !keys.danmaku.trimmed.isEmpty
        appID = custom ? "" : (bundled?.appId ?? keys.appID).trimmed
        secret = custom ? "" : (bundled?.appSecret ?? keys.appSecret).trimmed
        if custom {
            guard var url = MetadataServices.resource(keys.danmaku) else { throw PikError.invalidInput }
            if url.path.hasSuffix("/api/v2") { url.deleteLastPathComponent(); url.deleteLastPathComponent() }
            endpoint = url
        } else {
            guard !appID.isEmpty, !secret.isEmpty else { throw PikError.unavailable }
            endpoint = URL(string: "https://api.dandanplay.net")!
        }
    }
    func search(_ title: String, episode: String = "") async throws -> [CommentEpisode] {
        guard !title.trimmed.isEmpty, title.count <= 200 && episode.count <= 80 else { throw PikError.invalidInput }
        var query = [("anime",title),("v2","true")]
        if !episode.trimmed.isEmpty { query.append(("episode",episode.trimmed)) }
        let result = try await fetch("/api/v2/search/episodes", query: query)
        var rows = [CommentEpisode]()
        for anime in result["animes"].list {
            guard let name = anime["animeTitle"].text.nonempty else { continue }
            for ep in anime["episodes"].list {
                guard let id = ep["episodeId"].integer, id > 0 else { continue }
                rows.append(CommentEpisode(id: String(id), series: name, name: ep["episodeTitle"].text, seriesID: anime["animeId"].text))
            }
        }
        return rows.unique(by: \.id)
    }
    func comments(_ id: String) async throws -> CommentTrack {
        guard let id = Int(id), id > 0 else { throw PikError.invalidInput }
        let payload = try await fetch("/api/v2/comment/\(id)", query: [("withRelated","true")])
        return try CommentTrack(data: payload)
    }
    private func fetch(_ path: String, query: [(String, String)]) async throws -> JSON {
        let url = endpoint.appendingPathComponent(String(path.dropFirst()))
        var request = try URLRequest(https: url, query: query)
        if !custom {
            let timestamp = String(Int(Date().timeIntervalSince1970))
            let signature = Digest.sha256(Data((appID + timestamp + path + secret).utf8)).base64EncodedString()
            request.setValue(appID, forHTTPHeaderField: "X-AppId")
            request.setValue(timestamp, forHTTPHeaderField: "X-Timestamp")
            request.setValue(signature, forHTTPHeaderField: "X-Signature")
        }
        for _ in 0..<4 {
            request.timeoutInterval = 16
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let response = try await http.isolated(request, limit: 8 << 20)
            if [301,302,303,307,308].contains(response.status) {
                guard let path = response.header("Location"),
                      let next = URL(string: path, relativeTo: request.url)?.absoluteURL.absoluteString.asHTTPS,
                      let host = next.host?.lowercased() else { throw PikError.denied }
                // Official comments are served by the provider's download hosts.
                // Compatible endpoints remain restricted to their own origin.
                let sameOrigin = host == endpoint.host?.lowercased() && (next.port ?? 443) == (endpoint.port ?? 443)
                let download = !custom && (next.port ?? 443) == 443 &&
                    (host.hasSuffix(".dandanplay.net") || host.hasSuffix(".dandanplay.com"))
                guard sameOrigin || download else { throw PikError.denied }
                request = try URLRequest(https: next)
                continue
            }
            // A provider credential failure does not expire the PikPak account.
            if response.status == 401 { throw PikError.service(401, "") }
            let result = try response.checkedJSON()
            guard result["success"].flag != false else { throw PikError.unavailable }
            return result
        }
        throw PikError.repeatedPage
    }
}
#endif
