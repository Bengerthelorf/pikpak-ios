#if !arch(wasm32)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MetadataServices: Sendable {
    let keys: ServiceKeys
    let language: String
    var rules: [CatalogRule] = []
    var http: any HTTPTransport = HTTPClient.shared
    var budget: MetadataBudget?

    // Never copy the build credential to ServiceKeys, the editor or a backup.
    // The application resource is supplied only at packaging time.
    static let bundledTMDB: String = {
        #if os(iOS)
        guard let url = Bundle.main.url(forResource: "TMDB", withExtension: "token"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text.trimmed
        #else
        return ""
        #endif
    }()
    var appTMDB: String = MetadataServices.bundledTMDB

    private var tmdbCredential: String {
        guard keys.tmdbEnabled != false else { return "" }
        return appTMDB.nonempty ?? keys.tmdb.trimmed
    }

    func forCategory(_ category: Shelf) -> MetadataServices {
        var lookup = self
        lookup.rules = rules.filter { $0.restricted == (category == .restricted) }
        return lookup
    }

    func allows(_ provider: MetadataProvider, for category: Shelf) -> Bool {
        guard available(provider) else { return false }
        let restricted = category == .restricted
        guard !restricted || keys.adultEnabled else { return false }
        switch provider {
        case .personal: return false
        case .tmdb: return !restricted
        case .metaTube, .pornDB, .embedded: return restricted
        case .rules: return rules.contains { $0.restricted == restricted }
        }
    }

    private static let tmdb = URL(string: "https://api.themoviedb.org/3")!
    private static let pornDB = URL(string: "https://api.theporndb.net/jav")!

    static func resource(_ value: String) -> URL? {
        guard let url = value.trimmed.asHTTPS, url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    func available(_ provider: MetadataProvider) -> Bool {
        switch provider {
        case .personal: return false
        case .embedded: return EmbeddedProviders(keys: keys).available
        case .tmdb: return !tmdbCredential.isEmpty
        case .metaTube: return keys.adultEnabled && Self.resource(keys.metaTube) != nil
        case .rules: return !rules.isEmpty
        case .pornDB: return keys.adultEnabled && !keys.pornDBToken.trimmed.isEmpty
        }
    }

    private func get(_ url: URL, token: String, query: [(String, String)] = []) async throws -> JSON {
        var request = try URLRequest(https: url, query: query)
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let reply = try await http.isolated(request, limit: 4 << 20)
        // A provider credential failure does not expire the PikPak account.
        if reply.status == 401 { throw PikError.service(401, "") }
        let result = try reply.checkedJSON()
        try Task.checkCancellation()
        return result
    }

    func tmdb(_ path: String, extra: [(String, String)] = []) async throws -> JSON {
        let token = tmdbCredential
        guard !token.isEmpty else { throw PikError.unavailable }
        var query = [("language", language)] + extra
        let apiKey = token.count == 32 && token.allSatisfy(\.isHexDigit)
        if apiKey { query.append(("api_key", token)) }
        return try await get(Self.tmdb.appendingPathComponent(path), token: apiKey ? "" : token, query: query)
    }

    func search(_ input: String, using provider: MetadataProvider, series: Bool? = nil,
                year: Int? = nil, exact: Bool = false) async throws -> [Metadata] {
        guard available(provider) else { throw PikError.unavailable }
        let text = input.trimmed
        guard !text.isEmpty, text.count <= 200 else { throw PikError.invalidInput }
        let budget = budget ?? MetadataBudget(keys: keys)
        switch provider {
        case .personal: throw PikError.unavailable
        case .tmdb:
            let kind = series.map { $0 ? "tv" : "movie" } ?? "multi"
            var query = [("query", text), ("include_adult", "false")]
            if let year, kind != "multi" { query.append((kind == "tv" ? "first_air_date_year" : "primary_release_year", String(year))) }
            let parameters = query
            let result = try await budget.perform(.tmdb) { try await tmdb("search/" + kind, extra: parameters) }
            return result["results"].list.prefix(40).compactMap { Self.tmdbRecord($0, fallback: kind) }
        case .metaTube:
            guard let base = Self.resource(keys.metaTube) else { throw PikError.invalidInput }
            let result = try await budget.perform(.site(base.host ?? "MetaTube")) {
                try await get(base.appendingPathComponent("v1/movies/search"),
                              token: keys.metaTubeToken, query: [("q", text)])
            }
            return result["data"].list.prefix(40).compactMap { Self.tubeRecord($0, base: base) }
        case .embedded:
            return try await EmbeddedProviders(keys: keys).search(text, exact: exact, year: year, budget: budget)
        case .pornDB:
            return try await budget.perform(.codes) { try await codeLookup(text) }
        case .rules:
            let enabled = rules.filter { !$0.restricted || keys.adultEnabled }
            return try await MetadataSearch.sites(enabled, parallel: keys.querySitesTogether, exact: exact,
                                                  title: text, year: year) { rule in
                try await budget.perform(.site(rule.base.host ?? rule.id)) { try await rule.search(text, http: http) }
            }
        }
    }

    /// Only a unique, exact title (or catalog number) can create an automatic
    /// match. Similar names and ambiguous editions require manual confirmation.
    static func unique(_ candidates: [Metadata], title: String, year: Int?) -> Metadata? {
        let key = ScreenTitle.normalize(title)
        guard !key.isEmpty else { return nil }
        let matches = candidates.filter { item in
            if let year, let actual = item.year, actual != year { return false }
            let values = [item.title, item.original, item.code].compactMap { $0 }
            return values.contains { ScreenTitle.normalize($0) == key }
        }.unique(by: \.id)
        return matches.count == 1 ? matches[0] : nil
    }

    func detail(_ selection: Metadata) async throws -> Metadata {
        guard available(selection.provider) else { throw PikError.unavailable }
        let pieces = selection.key.components(separatedBy: "/")
        guard pieces.count == 2, pieces[0].isIdentifier, pieces[1].isIdentifier else { throw PikError.invalidInput }
        let budget = budget ?? MetadataBudget(keys: keys)
        let record: Metadata?
        switch selection.provider {
        case .personal: throw PikError.unavailable
        case .tmdb:
            guard ["movie","tv"].contains(pieces[0]), Int(pieces[1]) != nil else { throw PikError.invalidInput }
            let images = String(language.prefix(2)) + ",en,null"
            let extra = pieces[0] == "tv" ? "aggregate_credits,images,keywords,content_ratings" :
                "credits,images,keywords,release_dates"
            let result = try await budget.perform(.tmdb) {
                try await tmdb(selection.key, extra: [
                    ("append_to_response", extra), ("include_image_language", images),
                ])
            }
            record = Self.tmdbRecord(result, fallback: pieces[0])
        case .metaTube:
            guard let base = Self.resource(keys.metaTube) else { throw PikError.invalidInput }
            let result = try await budget.perform(.site(base.host ?? "MetaTube")) {
                try await get(base.appendingPathComponent("v1/movies/" + selection.key), token: keys.metaTubeToken)
            }
            record = Self.tubeRecord(result["data"], base: base)
        case .rules:
            guard let rule = rules.first(where: { $0.id == pieces[0] }), !rule.restricted || keys.adultEnabled
            else { throw PikError.unavailable }
            record = try await budget.perform(.site(rule.base.host ?? rule.id)) {
                try await rule.details(id: pieces[1], http: http)
            }
        case .embedded:
            guard let site = LocalSource.movies.first(where: { $0.id == pieces[0] }) else { throw PikError.denied }
            record = try await budget.perform(.site(site.host)) {
                try await EmbeddedProviders(keys: keys).detail(pieces[0], key: pieces[1])
            }
        case .pornDB: return selection
        }
        guard let record, record.id == selection.id else { throw PikError.malformed }
        if let code = selection.code, ScreenTitle.normalize(code) != ScreenTitle.normalize(record.code ?? "") {
            throw PikError.malformed
        }
        return record
    }

    func biography(_ person: Person) async throws -> Person {
        if person.id.hasPrefix("local-actor-") {
            var updated = person
            if let url = try await EmbeddedProviders(keys: keys).portrait(person) { updated.portrait = url }
            return updated
        }
        guard person.id.hasPrefix("tmdb-"), let id = Int(person.id.dropFirst(5)), id > 0 else { return person }
        let jobs = budget ?? MetadataBudget(keys: keys)
        let data = try await jobs.perform(.tmdb) {
            try await tmdb("person/\(id)", extra: [("append_to_response", "combined_credits")])
        }
        guard data["id"].integer == id, data["adult"].flag != true else { throw PikError.malformed }
        var result = person
        result.biography = Self.text(data["biography"], 12_000)
        result.profession = Self.text(data["known_for_department"], 64)
        result.deathday = Self.date(data["deathday"])
        result.highlights = Self.highlights(data)
        result.origin = data["place_of_birth"].text.nonempty
        result.birthday = Self.date(data["birthday"])
        result.portrait = Self.tmdbArt(data["profile_path"], width: "h632") ?? person.portrait
        return result
    }

    static func tmdbArt(_ path: JSON, width: String) -> URL? {
        let name = path.text
        guard name.hasPrefix("/"), (2...180).contains(name.utf8.count),
              name.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }),
              !name.contains("..") else { return nil }
        return ("https://image.tmdb.org/t/p/" + width + name).asHTTPS
    }

    private static func tmdbRecord(_ object: JSON, fallback: String) -> Metadata? {
        let kind = object["media_type"].text.nonempty ?? fallback
        let series = kind == "tv"
        guard (series || kind == "movie"), object["adult"].flag != true,
              let id = object["id"].integer, id > 0, let title = object[series ? "name" : "title"].text.nonempty else { return nil }
        let original = object[series ? "original_name" : "original_title"].text.nonempty
        let date = object[series ? "first_air_date" : "release_date"].text
        let genres = object["genres"].list
        let ids = Set(object["genre_ids"].list.compactMap(\.integer) + genres.compactMap { $0["id"].integer })
        var category = Shelf.classify(ids, title: title + " " + (original ?? ""), series: series)
        let keywords = object["keywords"][series ? "results" : "keywords"].list
        if keywords.contains(where: { ["concert film","live concert","concert performance"].contains($0["name"].text) }) { category = .concert }
        let credits = object["aggregate_credits"]["cast"].list.isEmpty ? object["credits"] : object["aggregate_credits"]
        let cast = credits["cast"].list.prefix(40).compactMap { row -> Person? in
            guard let id = row["id"].integer, id > 0, row["adult"].flag != true,
                  let name = text(row["name"], 256) else { return nil }
            let roles = row["roles"].list.compactMap { text($0["character"], 128) }.unique { $0 }.prefix(4)
            return Person(id: "tmdb-\(id)", name: name, role: roles.joined(separator: " · ").nonempty ?? text(row["character"], 240),
                          portrait: tmdbArt(row["profile_path"], width: "w185"))
        }.unique(by: \.id)
        let details = facts(object, series: series)
        let directors = details.crew.filter { $0.credits?.contains(.director) == true }.map(\.name)
        let rating = object["vote_average"].number.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
        let posters = [object["poster_path"]] + object["images"]["posters"].list.prefix(36).map { $0["file_path"] }
        let stills = [object["backdrop_path"]] + object["images"]["backdrops"].list.prefix(24).map { $0["file_path"] }
        return Metadata(provider: .tmdb, key: kind + "/\(id)", title: title, original: original,
                        year: Int(date.prefix(4)), summary: object["overview"].text.nonempty, category: category,
                        series: series, rating: rating,
                        minutes: object["runtime"].integer ?? object["episode_run_time"].list.first?.integer,
                        genres: genres.compactMap { $0["name"].text.nonempty }, cast: cast,
                        directors: directors.unique { $0 },
                        posters: posters.compactMap { tmdbArt($0, width: "w500") }.unique { $0 },
                        stills: stills.compactMap { tmdbArt($0, width: "w1280") }.unique { $0 }, facts: details)
    }

    private static func tubeRecord(_ value: JSON, base: URL) -> Metadata? {
        let provider = value["provider"].text
        let id = value["id"].text
        guard provider.isIdentifier, id.isIdentifier, let title = value["title"].text.nonempty,
              let number = value["number"].text.nonempty else { return nil }
        let key = provider + "/" + id
        let actors = people(value["actors"], prefix: key, portraits: value["portraits"])
        let cover = base.appendingPathComponent("v1/images/primary/" + key)
        let stills = value["preview_images"].list.compactMap(\.url).filter { CatalogRule.publicHost($0.host ?? "") }
        return Metadata(provider: .metaTube, key: key, title: String(title.prefix(240)),
                        year: Int(value["release_date"].text.prefix(4)), summary: value["summary"].text.nonempty,
                        category: .restricted, minutes: value["runtime"].integer, genres: names(value["genres"]), cast: actors,
                        directors: [value["director"].text.nonempty].compactMap { $0 },
                        posters: [cover], stills: Array(stills.prefix(24)), code: number)
    }

    private static func names(_ list: JSON) -> [String] {
        list.list.prefix(48).compactMap { $0.text.nonempty ?? $0["name"].text.nonempty }.unique { $0 }
    }

    private static func people(_ list: JSON, prefix: String, portraits: JSON = [:]) -> [Person] {
        names(list).map { name in
            let url = portraits[name].url
            let safe = url.flatMap { CatalogRule.publicHost($0.host ?? "") ? $0 : nil }
            return Person(id: prefix + "-" + name, name: name, portrait: safe)
        }
    }

    private func codeLookup(_ text: String) async throws -> [Metadata] {
        for field in ["external_id", "sku"] {
            let result = try await get(Self.pornDB, token: keys.pornDBToken, query: [(field, text), ("per_page", "100")])
            let rows = result["data"].list
            guard (result["meta"]["last_page"].integer ?? 1) == 1, rows.count < 100 else { return [] }
            let found = rows.filter { ScreenTitle.normalize($0[field].text) == ScreenTitle.normalize(text) }
            if found.isEmpty { continue }
            guard found.count == 1, let value = found.first,
                  value["id"].text.isIdentifier, let title = value["title"].text.nonempty else { return [] }
            func image(_ value: JSON) -> URL? {
                guard let url = value.url ?? value["large"].url ?? value["url"].url ?? value["medium"].url,
                      ["cdn.theporndb.net","thumb.theporndb.net"].contains(url.host ?? "") else { return nil }
                return url
            }
            let key = "jav/" + value["id"].text
            let posters = [value["posters"]["medium"], value["posters"]["large"], value["poster"], value["image"]]
                .compactMap(image).unique { $0 }
            let stills = (value["stills"].list + value["screenshots"].list).prefix(24).compactMap(image)
            let minutes = value["duration"].integer.flatMap { (1...108000).contains($0) ? max(1, $0 / 60) : nil }
            return [Metadata(provider: .pornDB, key: key, title: title, year: Int(value["date"].text.prefix(4)),
                             summary: value["description"].text.nonempty, category: .restricted, minutes: minutes,
                             genres: Self.names(value["tags"]), cast: Self.people(value["performers"], prefix: key),
                             posters: posters, stills: stills, code: text)]
        }
        return []
    }
}
#endif
