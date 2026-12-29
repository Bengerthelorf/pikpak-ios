import Foundation
import Testing
@testable import PikPakKit

struct LibraryTests {
    func parse(_ name: String) -> ScreenTitle { ScreenTitle.parse(.init(id: "file", name: name)) }

    @Test func episodeNames() {
        let a = parse("[Studio] 北纬六十度.S02E03-E04.极昼.1080p.WEB-DL.HEVC.mkv")
        #expect(a.title == "北纬六十度")
        #expect(a.season == 2 && a.episode == 3 && a.through == 4)
        #expect(a.height == 1080 && a.codec == "HEVC")
        #expect(a.subtitle == "极昼")
        let b = parse("沿海公路 第二季 第十二話 初雪.mp4")
        #expect(b.title == "沿海公路" && b.season == 2 && b.episode == 12)
        #expect(b.subtitle == "初雪")
        let c = parse("Cove 3x12 [720P].mp4")
        #expect(c.episode == 12 && c.season == 3)
        #expect(parse("海岛日记 特别篇 03.mp4").special)
        #expect(parse("海岛日记 OVA 3.mp4").season == 0)
        #expect(ScreenTitle.number("一百零五") == 105)
    }

    @Test func yearAndEdition() {
        let movie = parse("Sea.Change.(2023).4K.H.265.flv")
        #expect(movie.title == "Sea Change")
        #expect(movie.year == 2023)
        #expect(movie.height == 2160)
        #expect(parse("2001.mkv").year == nil)
        #expect(!parse("IMG_0032.mov").confident)
        #expect(ScreenTitle.normalize("É.C.H.O") == "echo")
        #expect(!Shelf.restricted.canSearchComments && !Shelf.unknown.canSearchComments)
        #expect(Shelf.classify([10402], title: "Sea", series: false) == .film)
        #expect(Shelf.classify([10402], title: "Sea live in Oslo", series: false) == .concert)
        #expect(Shelf.classify([16], title: "Sea", series: true) == .anime)
    }

    let root = CloudItem(id: "root", name: "影视", folder: true)
    let shows = CloudItem(id: "shows", name: "林间", parent: "root", folder: true)
    let one = CloudItem(id: "one", name: "Season 1", parent: "shows", folder: true)
    let two = CloudItem(id: "two", name: "第二季", parent: "shows", folder: true)
    var index: DriveIndex {
        get throws {
            let files: [CloudItem] = [
                root, shows, one, two,
                .init(id: "e1", name: "01.mkv", parent: "one"),
                .init(id: "e2", name: "林间.S01E02.720p.mkv", parent: "one"),
                .init(id: "e2b", name: "林间.S01E02.1080p.mkv", parent: "one"),
                .init(id: "e3", name: "第1集.mkv", parent: "two"),
                .init(id: "extra", name: "Notes.txt", parent: "two"),
                .init(id: "film1", name: "Small Town (1992).mkv", parent: "root"),
                .init(id: "film2", name: "Small Town (2012).mkv", parent: "root"),
                .init(id: "home", name: "IMG_1314.mov", parent: "root"),
            ]
            return try DriveIndex(IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) }),
                                           cursor: nil, fullSync: .now, lastSync: .now))
        }
    }

    @Test func versionsAndResume() throws {
        let prefs = CatalogPreferences(roots: [root, shows])
        let media = try Catalog.build(index, preferences: prefs)
        #expect(media.works.count == 4)
        #expect(media.byFile.count == 7)
        #expect(media.work(for: "home")?.category == .unknown)
        #expect(media.work(for: "film1")?.id != media.work(for: "film2")?.id)
        let show = try #require(media.work(for: "e1"))
        #expect(show.title == "林间")
        #expect(show.seasons == [1, 2])
        #expect(show.parts.map(\.id) == ["e1", "e2b", "e2", "e3"])
        #expect(show.order(choices: [:]).map(\.id) == ["e1", "e2b", "e3"])
        let watched = HistoryEntry(id: "e1", name: "", seconds: 99, duration: 100)
        #expect(show.next(history: [watched], choices: [show.id + ":1.2": "e2"])?.id == "e2")
        let partial = HistoryEntry(id: "e2", name: "", seconds: 66, duration: 100)
        #expect(show.next(history: [partial, watched], choices: [:])?.id == "e2")
    }

    @Test func privacyExclusionsAndCorrections() throws {
        var prefs = CatalogPreferences(roots: [root, shows])
        prefs.policies["shows"] = FolderPolicy(excluded: ["one"], category: .restricted)
        prefs.corrections["e3"] = LibraryBinding(title: "手动", category: .series)
        let media = try Catalog.build(index, preferences: prefs)
        #expect(media.work(for: "e1") == nil)
        #expect(media.work(for: "e3")?.category == .restricted)
        #expect(media.work(for: "e3")?.title == "手动")
        #expect(media.work(for: "e3")?.root == "shows")
        #expect(media.work(for: "e3")?.seasons == [2])
        let restored = try JSONDecoder().decode(CatalogPreferences.self, from: JSONEncoder().encode(prefs))
        #expect(restored == prefs)
    }
}
