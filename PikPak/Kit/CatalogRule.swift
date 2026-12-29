#if !arch(wasm32)
import Foundation
import SwiftSoup
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Data-only v1 descriptors compatible with the Droid rule format. A rule
/// gets no account token, cookies, script runtime or arbitrary HTTP headers.
struct CatalogRule: Identifiable, Sendable {
    let id: String
    let name: String
    let base: URL
    let raw: String
    let rule: JSON
    let restricted: Bool
    private(set) var site: CatalogSite?
    private var browser: (any CatalogBrowser)?
    var sample: String? { rule["test"]["query"].text.nonempty }
    var expected: String? { rule["test"]["expectedNumber"].text.nonempty }
    var consentKey: String { Digest.sha256(Data(raw.utf8)).hex }

    static func publicHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        guard lower.count <= 253, !lower.hasSuffix("."), !lower.contains(":"),
              ![".local",".internal",".invalid",".localhost",".home",".lan"].contains(where: lower.hasSuffix) else { return false }
        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let tld = parts.last, tld.count >= 2, tld.allSatisfy({ $0.isLetter && $0.isASCII }) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 63 && part.first != "-" && part.last != "-" &&
                part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    init(_ input: String) throws {
        guard input.utf8.count <= 64 << 10 else { throw PikError.oversized }
        let rule = try JSON(data: Data(input.utf8))
        let key = rule["id"].text, name = rule["name"].text.trimmed
        guard rule["schemaVersion"].integer == 1, key == key.lowercased(),
              key.captures(#"^[a-z][a-z0-9_-]{0,31}$"#) != nil, !name.isEmpty, name.count <= 64,
              let base = MetadataServices.resource(rule["baseUrl"].text),
              base.port == nil || base.port == 443, Self.publicHost(base.host ?? ""),
              ["list", "detail", "redirect"].contains(rule["search"]["mode"].text)
        else { throw PikError.invalidInput }
        let mode = rule["search"]["mode"].text
        for section in (mode == "detail" ? ["details"] : ["search","details"]) {
            let block = rule[section]
            let path = block["path"].text
            guard path.first == "/", !path.contains("\\"), !path.hasPrefix("//"), !path.contains("#"),
                  !path.contains(".."), path.utf8.count < 1200 else { throw PikError.invalidInput }
            if section == "search", mode == "redirect" {
                guard block["redirectPrefix"].text.hasPrefix("/"), !block["form"].members.isEmpty else { throw PikError.invalidInput }
                continue
            }
            guard ["json", "html"].contains(block["format"].text),
                  block["fields"]["title"] != .null, block["fields"]["number"] != .null else { throw PikError.invalidInput }
            if section == "search" {
                guard block["fields"]["id"] != .null, !block["items"].text.isEmpty, path.contains("{query}") else { throw PikError.invalidInput }
            } else if !path.contains("{id}") { throw PikError.invalidInput }
        }
        self.rule = rule
        self.raw = input
        self.base = base
        self.name = name
        self.id = key
        self.restricted = ["jav321","javbus","missav"].contains(key) || rule["restricted"].flag == true
    }

    static func effective(_ entries: [String], defaults: [String], browser: (any CatalogBrowser)? = nil) -> [Self] {
        let custom = entries.compactMap { try? Self($0) }
        let builtIn = defaults.compactMap { input -> Self? in
            guard var descriptor = try? Self(input) else { return nil }
            if let site = CatalogSite(rawValue: descriptor.id), descriptor.base.absoluteString == site.base {
                descriptor.site = site
                descriptor.browser = browser
            }
            return descriptor
        }
        return (custom + builtIn).unique(by: \.id)
    }

    private func url(_ path: String, value: String) throws -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) else { throw PikError.invalidInput }
        let suffix = path.replacingOccurrences(of: "{query}", with: escaped).replacingOccurrences(of: "{id}", with: escaped)
        let address = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + suffix
        guard let url = address.asHTTPS, url.host == base.host, url.port == base.port,
              !url.pathComponents.contains(".."), !url.path.contains("\\") else { throw PikError.invalidInput }
        return url
    }

    private func request(_ block: JSON, value: String, http: any HTTPTransport) async throws -> HTTPReply {
        let original = try url(block["path"].text, value: value)
        var request = URLRequest(url: original)
        let fields = block["form"].members
        if !fields.isEmpty {
            guard fields.count <= 8 else { throw PikError.invalidInput }
            var form = URLComponents()
            form.queryItems = fields.keys.sorted().map { key in
                URLQueryItem(name: key, value: fields[key]?.text.replacingOccurrences(of: "{query}", with: value))
            }
            request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        if site == .javbus {
            request.setValue("https://www.javbus.com/", forHTTPHeaderField: "Referer")
        }
        if let site, fields.isEmpty, let document = try await browser?.document(original, site: site) {
            if site.needsVerification(document) { throw CatalogChallenge(site: site, url: original) }
            guard document.succeeded else { throw PikError.service(document.status, "") }
            return document
        }
        var visited: Set<URL> = [original]
        while let current = request.url {
            try Task.checkCancellation()
            let reply = try await http.isolated(request, limit: 2 << 20)
            try Task.checkCancellation()
            if let site, site.needsVerification(reply) { throw CatalogChallenge(site: site, url: original) }
            if reply.succeeded { return reply }
            if block["mode"].text == "redirect", (301...303).contains(reply.status) { return reply }
            guard let site, fields.isEmpty, [301, 302, 303, 307, 308].contains(reply.status),
                  visited.count < 4, let location = reply.header("Location"), location.utf8.count <= 2048,
                  !location.contains("\\"), let next = URL(string: location, relativeTo: current)?.absoluteURL,
                  site.permits(next, for: original), visited.insert(next).inserted else {
                throw PikError.service(reply.status, "")
            }
            request.url = next
        }
        throw PikError.invalidInput
    }

    func testSample(http: any HTTPTransport) async throws {
        let test = rule["test"]
        for item in [test, test["fallback"]] {
            guard let query = item["query"].text.nonempty, let target = item["expectedNumber"].text.nonempty else { continue }
            do {
                let results = try await search(query, http: http)
                guard let match = MetadataServices.unique(results, title: target, year: nil) else { continue }
                let record: Metadata
                if rule["search"]["mode"].text == "list" {
                    record = try await details(id: String(match.key.split(separator: "/").last ?? ""), http: http)
                } else { record = match }
                if ScreenTitle.normalize(record.code ?? "") == ScreenTitle.normalize(target) { return }
            } catch PikError.service(404, _) { continue }
        }
        throw PikError.unavailable
    }

    func search(_ input: String, http: any HTTPTransport) async throws -> [Metadata] {
        let block = rule["search"]
        let term = input.trimmed
        guard !term.isEmpty && term.utf8.count <= 512 else { throw PikError.invalidInput }
        switch block["mode"].text {
        case "detail":
            guard term.isIdentifier else { return [] }
            return [try await details(id: term.lowercased(), http: http)]
        case "redirect":
            let result = try await request(block, value: term, http: http)
            guard let location = result.header("Location"), let url = URL(string: location, relativeTo: base)?.absoluteURL,
                  url.absoluteString.asHTTPS != nil, url.host == base.host, url.port == base.port,
                  url.path.hasPrefix(block["redirectPrefix"].text), url.lastPathComponent.isIdentifier else { return [] }
            return [try await details(id: url.lastPathComponent, http: http)]
        default:
            let reply = try await request(block, value: term, http: http)
            let rows = try parse(reply.data, section: "search")
            return rows.compactMap { values in
                guard let key = values["id"]?.first else { return nil }
                return record(values, key: key)
            }.unique(by: \.id)
        }
    }

    func details(id: String, http: any HTTPTransport) async throws -> Metadata {
        guard id.isIdentifier else { throw PikError.invalidInput }
        let details = rule["details"]
        let reply = try await request(details, value: id, http: http)
        guard let fields = try parse(reply.data, section: "details").first,
              let record = record(fields, key: id) else { throw PikError.malformed }
        if details["requireNumberEqualsId"].flag == true,
           ScreenTitle.normalize(id) != ScreenTitle.normalize(record.code ?? "") { throw PikError.malformed }
        return record
    }

    func art(_ string: String, field: String) -> URL? {
        let config = rule["artwork"][field]
        var value = string.trimmed
        if config["upgradeHttp"].flag == true && value.hasPrefix("http://") { value = "https://" + value.dropFirst(7) }
        let from = config["preferSuffix"]["from"].text
        if !from.isEmpty && value.hasSuffix(from) { value = String(value.dropLast(from.count)) + config["preferSuffix"]["to"].text }
        guard value.utf8.count <= 2048, let address = URL(string: value, relativeTo: base)?.absoluteURL.absoluteString.asHTTPS,
              let host = address.host?.lowercased(), Self.publicHost(host), address.port == nil || address.port == 443 else { return nil }
        let hosts = config["hosts"].list.map(\.text)
        guard (hosts.isEmpty || hosts.contains("@site")) && host == base.host || hosts.contains(host) else { return nil }
        let suffixes = config["suffixes"].list.map(\.text)
        if !suffixes.isEmpty, !suffixes.contains(where: address.path.hasSuffix) { return nil }
        let paths = config["paths"].list.map(\.text)
        if !paths.isEmpty && !paths.contains(where: { $0.hasSuffix("*") ? address.path.hasPrefix(String($0.dropLast())) : address.path == $0 }) { return nil }
        return address
    }

    typealias Values = [String: [String]]

    private func record(_ fields: Values, key: String) -> Metadata? {
        guard key.isIdentifier, let code = fields["number"]?.first?.trimmed.nonempty,
              var title = fields["title"]?.first?.trimmed.nonempty else { return nil }
        if rule["details"]["stripNumberFromTitle"].flag == true, title.lowercased().hasPrefix(code.lowercased()) {
            title = String(title.dropFirst(code.count)).trimmed.nonempty ?? title
        }
        let minutes = fields["duration"]?.first?.captures(#"\d{1,6}"#).flatMap { Int($0[0]) }.map {
            rule["details"]["durationUnit"].text == "seconds" ? max(1, $0 / 60) : $0
        }
        let people = (fields["cast"] ?? []).prefix(40).map { name in
            Person(id: self.id + "-" + name, name: name, portrait: fields["portrait:" + name]?.first.flatMap { art($0, field: "portrait") })
        }
        let posters = (fields["cover"] ?? []).compactMap { art($0, field: "cover") }
        let stills = (fields["stills"] ?? []).compactMap { art($0, field: "still") }.unique { $0 }
        return Metadata(provider: .rules, key: id + "/" + key, title: String(title.prefix(240)),
                        year: fields["release"]?.first.flatMap { Int($0.prefix(4)) },
                        summary: fields["summary"]?.first.map { String($0.prefix(5000)) },
                        category: restricted ? .restricted : .film, minutes: minutes,
                        genres: fields["genres"] ?? [], cast: people, directors: fields["director"] ?? [],
                        posters: Array(posters.prefix(10)), stills: Array(stills.prefix(24)), code: code)
    }
}
#endif
