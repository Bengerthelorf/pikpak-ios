import Foundation

/// An isolated, local fixture used in SwiftUI previews, UI tests and an
/// explicitly entered sample space. Never merged with a signed-in account.
enum SampleSpace {
    static let account = AccountInfo(name: "示例空间", limit: 128_000_000_000, used: 0,
                                     trash: 0, plan: "Premium", bands: [
                                        .upload: AccountQuota(used: 4_250_000_000, total: 50_000_000_000),
                                        .download: AccountQuota(used: 36_800_000_000, total: 100_000_000_000),
                                        .offline: AccountQuota(used: 13_750_000_000, total: 80_000_000_000),
                                        .daily: AccountQuota(used: 740_000_000, total: nil, unlimited: true)
                                     ])
    static func entries() -> [CloudItem] {
        let now = Date()
        func folder(_ id: String, _ name: String, _ parent: String = "", _ favorite: Bool = false) -> CloudItem {
            CloudItem(id: id, name: name, parent: parent, folder: true, modified: now, created: now, starred: favorite)
        }
        func item(_ id: String, _ name: String, _ parent: String, _ size: Int64, _ days: Double,
                  _ favorite: Bool = false) -> CloudItem {
            let date = now.addingTimeInterval(-days * 86400)
            return CloudItem(id: id, name: name, parent: parent, bytes: size, modified: date, created: date, starred: favorite,
                             hash: id == "tripCopy" || id == "trip" ? "sample-trip" : "sample-" + id)
        }
        return [
            folder("movies", "电影", "", true), folder("shows", "剧集"), folder("photos", "旅行相册", "", true),
            folder("audio", "音乐"), folder("reading", "文稿"), folder("incoming", "云下载"),
            item("sea", "潮汐之间 (2025).mp4", "movies", 3_618_067_288, 1, true),
            item("desert", "日落之后 (2024).mp4", "movies", 2_312_123_115, 2),
            item("planet", "深空来信 (2025).mp4", "movies", 5_129_214_000, 4),
            item("pine", "去往森林 (2023).mp4", "movies", 972_000_000, 6),
            item("sky", "凌晨四点 (2024).mp4", "movies", 1_712_000_000, 46),
            item("isle", "海岛日记 (2026).mp4", "movies", 2_920_010_304, 104),
            folder("north", "北纬六十度", "shows", true),
            item("e1", "北纬六十度 S01E01 北方的岛.mp4", "north", 1_007_525_600, 11),
            item("e2", "北纬六十度 S01E02 极昼.mp4", "north", 999_525_600, 9),
            item("e2hd", "北纬六十度 S01E02 极昼 4K.mp4", "north", 4_198_665_895, 8),
            item("e3", "北纬六十度 S01E03 漫长的夜.mp4", "north", 1_483_000_000, 35),
            item("e4", "北纬六十度 S02E01 初雪.mp4", "north", 1_099_000_000, 7),
            item("l1", "海岸线.heic", "photos", 3_715_300, 3),
            item("l2", "山谷的清晨.jpg", "photos", 4_572_000, 5, true),
            item("l3", "蓝色时刻.jpg", "photos", 1_707_000, 7),
            item("sound", "海风与浪声.m4a", "audio", 16_000_000, 135),
            item("notes", "拍摄手记.txt", "reading", 3584, 171),
            item("trip", "旅行计划.pdf", "", 3_612_100, 1),
            item("tripCopy", "旅行计划（副本）.pdf", "reading", 3_612_100, 3),
            item("map", "徒步路线.zip", "reading", 60_620_000, 23),
            item("shot", "山谷日出.jpg", "", 4_825_200, 3),
            item("clip", "沿海公路.mov", "", 219_100_000, 5),
        ]
    }

    static func recent(_ entries: [CloudItem]) -> [HistoryEntry] {
        let records: [(String, Double, Double)] = [("e2", 1010, 2640), ("sea", 3705, 6124), ("planet", 709, 5700)]
        return records.enumerated().compactMap { i, record in
            guard let file = entries.first(where: { $0.id == record.0 }) else { return nil }
            return HistoryEntry(id: file.id, name: file.name, seconds: record.1, duration: record.2,
                                updated: Date().addingTimeInterval(-Double(i) * 3600))
        }
    }

    /// Copies have their own IDs and keep the sample content reference.
    /// A new task can also produce media without one of the built-in IDs.
    static func scene(_ file: CloudItem) -> Int? {
        if let original = scene(file.id) { return original }
        guard file.kind == .video || file.kind == .image else { return nil }
        if let ref = file.hash, ref.hasPrefix("sample-"),
           let original = scene(String(ref.dropFirst(7))) { return original }
        return (file.hash ?? file.id).utf8.reduce(0) { ($0 + Int($1)) % 7 }
    }

    private static func scene(_ id: String) -> Int? {
        switch id {
        case "shows", "north", "e1", "e2", "e2hd", "e3", "e4", "l2", "shot", "beach": 0
        case "movies", "sea", "l1", "clip", "lagoon": 1
        case "desert", "photos": 2
        case "planet", "l3": 3
        case "pine": 4
        case "sky": 5
        case "isle": 6
        default: nil
        }
    }
    static func title(_ item: CloudItem) -> String {
        if item.parent == "north" { return "北纬六十度" }
        return String(item.stem.split(separator: "(").first ?? "").trimmed
    }
}

extension SampleSpace {
    private struct Film {
        let id: String
        let year: Int
        let genres: [String]
        let synopsis: String
        init(_ id: String, _ year: Int, _ genre: String, _ synopsis: String) {
            self.id = id
            self.year = year
            self.genres = [genre]
            self.synopsis = synopsis
        }
    }

    static func catalog(_ index: DriveIndex, roots: [CloudItem]) -> Catalog {
        let titles = [
            Film("sea", 2025, "剧情", "守塔人即将离开海岛。退潮的最后一天下午，一艘熟悉的渔船驶回了港口。"),
            Film("north", 2026, "旅行", "沿北纬六十度出发，穿过群岛、针叶林和漫长的极夜，看四季怎样改变海边小镇的生活。"),
            Film("planet", 2025, "科幻", "远方一座沉默多年的空间站，突然发来一封寄给地球的信。"),
            Film("desert", 2024, "公路", "两位老朋友带着一台胶片相机，重走少年时未能走完的沙漠公路。"),
            Film("pine", 2023, "自然", "从第一缕晨光到最后一片落叶，守林员记录下山谷的一年。"),
            Film("sky", 2024, "剧情", "凌晨四点钟的城市，第一班公交车从海边驶向山间。"),
            Film("isle", 2026, "旅行", "一间小木屋，一条旧木船，一段在海岛上的夏日生活。"),
        ]
        let rootsByID = Set(roots.map(\.id))
        var owned = [String: String]()
        for root in roots {
            let exclude = rootsByID.subtracting([root.id])
            for file in index.descendants(of: root.id, excluding: exclude) where file.kind == .video {
                owned[file.id] = root.id
            }
        }
        var works: [Work] = []
        for film in titles {
            guard let file = index.snapshot.rows[film.id], file.folder || owned[file.id] != nil else { continue }
            var parts = [MediaPart]()
            let series = file.folder
            if series {
                let episodes = [("e1", 1, 1, "北方的岛"), ("e2", 1, 2, "极昼"), ("e2hd", 1, 2, "极昼"),
                                ("e3", 1, 3, "漫长的夜"), ("e4", 2, 1, "初雪")]
                for (id, season, episode, label) in episodes {
                    guard let child = index.snapshot.rows[id], child.parent == file.id, owned[child.id] != nil else { continue }
                    parts.append(MediaPart(file: child, season: season, episode: episode, subtitle: label,
                                           height: id == "e2hd" ? 2160 : 1080, codec: "HEVC"))
                }
            } else { parts = [MediaPart(file: file, height: 1080)] }
            guard let first = parts.first, let owner = owned[first.id] else { continue }
            let name = series ? file.name : title(file)
            let category: Shelf = series ? .series : film.id == "pine" ? .documentary : .film
            var info = Metadata(provider: .tmdb, key: "sample-" + film.id, title: name, year: film.year,
                                summary: film.synopsis, category: category, series: series, genres: film.genres)
            info.cast = credits(film.id)
            if !info.cast.isEmpty { info.directors = ["许泊宁"] }
            if film.id == "sea" { info.minutes = 102 }
            if film.id == "north" {
                let creator = Person(id: "sample-director", name: "许泊宁",
                                     biography: "从海岸到北方森林，记录人们与季节的关系。",
                                     credits: [.creator, .director], highlights: ["北纬六十度 · 2026", "去往森林 · 2023"])
                info.facts = ScreenFacts(date: "2026-04-17", originalLanguage: "zh", countries: ["CN"],
                                         studios: ["远岸影像"], networks: ["风景频道"], crew: [creator])
            }
            works.append(Work(id: film.id, title: name, year: film.year, category: category, parts: parts,
                              root: owner, metadata: info))
        }
        let represented = Set(works.flatMap { $0.parts.map(\.id) })
        // Files created, copied, moved or saved from a share during this
        // session are playable even when no sample metadata is supplied.
        for id in owned.keys.sorted() where !represented.contains(id) {
            guard let file = index.snapshot.rows[id], let owner = owned[id] else { continue }
            works.append(Work(id: "sample-file-" + id, title: file.stem, category: .unknown,
                              parts: [MediaPart(file: file)], root: owner))
        }
        return Catalog(works)
    }

    private static func credits(_ key: String) -> [Person] {
        let field = Person(id: "sample-field", name: "林舟", role: "摄影",
                           biography: "长期跟随沿海社区拍摄，记录天气和潮汐对日常生活的影响。")
        let voice = Person(id: "sample-voice", name: "沈遥", role: "旁白",
                           biography: "从广播走进纪录片，曾为多部自然主题作品录制旁白。")
        let sound = Person(id: "sample-sound", name: "徐见青", role: "录音",
                           biography: "从海岛到高原，收集不同地域的环境声音。")
        switch key {
        case "north": return [voice, field, sound]
        case "sea": return [field, sound]
        case "pine": return [voice, sound]
        case "isle": return [field]
        default: return []
        }
    }
}

extension SampleSpace {
    static func seasonGuide(_ item: Work, season: Int) -> SeasonGuide? {
        guard item.id == "north", let record = item.metadata else { return nil }
        let entries: [SeasonEpisode]
        if season == 2 {
            entries = [
                SeasonEpisode(episode: 1, name: "初雪", minutes: 46, date: "2026-10-02",
                              summary: "第一场雪落在码头。海湾封冻前，邮船还要去一趟灯塔。"),
                SeasonEpisode(episode: 2, name: "冰面来信", minutes: 43, date: "2026-10-09",
                              summary: "湖边的小屋开始接收冬季的第一批信件。")
            ]
        } else {
            entries = [
                SeasonEpisode(episode: 1, name: "北方的岛", minutes: 41, date: "2026-04-17"),
                SeasonEpisode(episode: 2, name: "极昼", minutes: 44, date: "2026-04-24"),
                SeasonEpisode(episode: 3, name: "漫长的夜", minutes: 45, date: "2026-05-01")
            ]
        }
        return SeasonGuide(titleID: record.id, season: season, entries: entries)
    }
}
