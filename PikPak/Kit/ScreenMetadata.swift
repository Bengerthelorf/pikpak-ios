#if !arch(wasm32)
import Foundation

extension MetadataServices {
    func guide(_ item: Metadata, season: Int) async throws -> SeasonGuide {
        let root = try Self.seasonPath(item, season)
        let limit = budget ?? MetadataBudget(keys: keys)
        let data = try await limit.perform(.tmdb) { try await tmdb(root) }
        guard data["season_number"].integer == season, data["adult"].flag != true,
              case .array(let results) = data["episodes"], results.count <= 1000 else { throw PikError.malformed }
        var entries = [SeasonEpisode]()
        for row in results {
            guard let number = row["episode_number"].integer, (1...99999).contains(number),
                  row["season_number"].integer.map({ $0 == season }) != false, row["adult"].flag != true else { continue }
            let duration = row["runtime"].integer.flatMap { (1...1440).contains($0) ? $0 : nil }
            entries.append(SeasonEpisode(episode: number, name: Self.text(row["name"], 300), minutes: duration,
                                         date: Self.date(row["air_date"]), summary: Self.text(row["overview"], 4000),
                                         image: Self.tmdbArt(row["still_path"], width: "w300")))
        }
        return SeasonGuide(titleID: item.id, season: season,
                           entries: entries.unique(by: \.episode).sorted { $0.episode < $1.episode })
    }

    func photographs(_ item: Metadata, season: Int, episode: Int) async throws -> [URL] {
        let root = try Self.seasonPath(item, season)
        guard (1...99999).contains(episode) else { throw PikError.invalidInput }
        let path = root + "/episode/\(episode)/images"
        let limit = budget ?? MetadataBudget(keys: keys)
        let data = try await limit.perform(.tmdb) {
            try await tmdb(path, extra: [("include_image_language", String(language.prefix(2)) + ",en,null")])
        }
        guard case .array(let results) = data["stills"] else { throw PikError.malformed }
        return results.prefix(50).compactMap { Self.tmdbArt($0["file_path"], width: "w1280") }.unique { $0 }
    }

    private static func seasonPath(_ item: Metadata, _ season: Int) throws -> String {
        guard item.provider == .tmdb, item.category != .restricted, item.series,
              (0...9999).contains(season), item.key.hasPrefix("tv/"),
              let id = Int(item.key.dropFirst(3)), id > 0, item.key == "tv/\(id)" else { throw PikError.invalidInput }
        return "tv/\(id)/season/\(season)"
    }

    static func text(_ value: JSON, _ count: Int) -> String? {
        guard case .string(let value) = value else { return nil }
        return String(value.trimmed.prefix(count)).nonempty
    }

    static func date(_ value: JSON) -> String? {
        guard let label = text(value, 24), label.captures(#"^\d{4}-\d{2}-\d{2}$"#) != nil else { return nil }
        let fields = label.split(separator: "-").compactMap { Int($0) }
        guard fields.count == 3, fields[0] > 0, (1...12).contains(fields[1]), (1...31).contains(fields[2]) else { return nil }
        return label
    }

    private static func region(_ value: JSON) -> String? {
        let code = value.text
        return code.utf8.count == 2 && code.utf8.allSatisfy({ (65...90).contains($0) }) ? code : nil
    }

    private static func certifications(_ object: JSON, series: Bool) -> [ScreenFacts.Certification] {
        let rows = object[series ? "content_ratings" : "release_dates"]["results"].list
        var entries = [ScreenFacts.Certification]()
        for row in rows.prefix(256) {
            guard let country = region(row["iso_3166_1"]) else { continue }
            let value: String?
            if series { value = text(row["rating"], 16) }
            else {
                let labels: [(Int, String)] = row["release_dates"].list.compactMap { date in
                    guard let label = text(date["certification"], 16) else { return nil }
                    let type = date["type"].integer
                    return (type == 3 ? 0 : (type == 4 ? 1 : 2), label)
                }
                value = labels.min(by: { $0.0 < $1.0 })?.1
            }
            if let value { entries.append(.init(region: country, rating: value)) }
        }
        return Array(entries.unique(by: \.region).prefix(50))
    }

    private static func keyPeople(_ object: JSON) -> [Person] {
        var people = [Person]()
        func add(_ row: JSON, credit: ScreenFacts.Credit) {
            guard let number = row["id"].integer, number > 0, row["adult"].flag != true,
                  let name = text(row["name"], 256) else { return }
            let key = "tmdb-\(number)"
            if let index = people.firstIndex(where: { $0.id == key }) {
                if people[index].credits?.contains(credit) != true { people[index].credits?.append(credit) }
            } else if people.count < 40 {
                people.append(Person(id: key, name: name, portrait: tmdbArt(row["profile_path"], width: "w185"),
                                     credits: [credit]))
            }
        }
        for row in object["created_by"].list { add(row, credit: .creator) }
        let crew = (object["aggregate_credits"]["crew"].list + object["credits"]["crew"].list).prefix(2048)
        let writers = Set(["Writer", "Screenplay", "Story", "Teleplay", "Novel", "Original Story", "Adaptation"])
        for row in crew where row["job"].text == "Director" || row["jobs"].list.contains(where: { $0["job"].text == "Director" }) { add(row, credit: .director) }
        for row in crew where writers.contains(row["job"].text) || row["jobs"].list.contains(where: { writers.contains($0["job"].text) }) { add(row, credit: .writer) }
        return people
    }

    static func facts(_ object: JSON, series: Bool) -> ScreenFacts {
        func names(_ field: String, count: Int) -> [String] {
            Array(object[field].list.compactMap { text($0["name"], 200) }.unique { $0 }.prefix(count))
        }
        let origin = object["origin_country"].list
        let regions = object["production_countries"].list.map { $0["iso_3166_1"] } + origin
        let language = object["original_language"].text
        let valid = (2...3).contains(language.utf8.count) && language.utf8.allSatisfy { (97...122).contains($0) }
        return ScreenFacts(date: date(object[series ? "first_air_date" : "release_date"]),
                           votes: object["vote_count"].integer.flatMap { $0 > 0 ? $0 : nil },
                           originalLanguage: valid ? language : nil,
                           countries: Array(regions.compactMap(region).unique { $0 }.prefix(8)),
                           studios: names("production_companies", count: 8), networks: names("networks", count: 6),
                           status: text(object["status"], 64),
                           certifications: certifications(object, series: series), crew: keyPeople(object))
    }

    static func highlights(_ data: JSON) -> [String] {
        let credits = data["combined_credits"]
        let all = credits["cast"].list + credits["crew"].list
        var seen = Set<String>()
        var results = [String]()
        for entry in all.sorted(by: { ($0["vote_count"].integer ?? 0) > ($1["vote_count"].integer ?? 0) }) {
            let kind = entry["media_type"].text
            guard ["movie", "tv"].contains(kind), entry["adult"].flag != true,
                  let id = entry["id"].integer, id > 0,
                  let name = text(entry[kind == "movie" ? "title" : "name"], 256),
                  seen.insert(kind + "/" + String(id)).inserted else { continue }
            let year = date(entry[kind == "movie" ? "release_date" : "first_air_date"]).map { String($0.prefix(4)) }
            results.append([name, year].compactMap { $0 }.joined(separator: " · "))
            if results.count == 10 { break }
        }
        return results
    }
}
#endif
