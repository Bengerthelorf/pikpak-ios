import Foundation
import Testing
@testable import PikPakKit

struct ContinuingTests {
    private func entry(_ id: String, _ position: Double, _ time: Double, length: Double = 1_000, done: Bool = false) -> HistoryEntry {
        HistoryEntry(id: id, name: id + ".mp4", seconds: position, duration: length,
                     updated: Date(timeIntervalSince1970: time), markedWatched: done)
    }

    private var catalog: Catalog {
        let episode1 = MediaPart(file: CloudItem(id: "first", name: "Recording.mp4"),
                                 season: 1, episode: 1, subtitle: "Harbor")
        let other = MediaPart(file: CloudItem(id: "alt", name: "Other.mp4"), season: 1, episode: 1, height: 2160)
        let episode2 = MediaPart(file: CloudItem(id: "second", name: "Final.mp4"), season: 2, episode: 1, through: 3)
        let movie = MediaPart(file: CloudItem(id: "movie", name: "Film.mp4"))
        return Catalog([Work(id: "show", title: "Ocean", category: .series, parts: [episode1, other, episode2], root: "shows"),
                        Work(id: "film", title: "Ocean", category: .film, parts: [movie], root: "films")])
    }

    @Test func distinguishesOpeningFinishingAndTheLastFewSeconds() {
        #expect(entry("a", 3, 0).resume == 0)
        #expect(entry("a", 3.1, 0).resume == 3.1)
        let long = entry("a", 6_880, 0, length: 7_200)
        #expect(!long.finished && long.resume == 6_880)
        #expect(!entry("a", 990, 0).finished)
        #expect(entry("a", 990, 0).resume == 0)
        #expect(entry("a", 995, 0).finished)
        #expect(!entry("a", 18, 0, length: 20).finished)
        #expect(entry("a", 19, 0, length: 20).finished)
        #expect(entry("a", 18, 0, length: 0).resume == 18)
        #expect(entry("a", .nan, 0).resume == 0)
        #expect(!entry("a", .infinity, 0).finished)
        #expect(entry("a", 10, 0, done: true).resume == 0)
    }

    @Test func oneActualEditionPerWorkAndIndependentDriveHistory() {
        let history = [entry("second", 0, 100), entry("missing", 23, 97), entry("alt", 52, 20),
                       entry("first", 71, 10), entry("movie", 25, 90)]
        let continuing = catalog.continuing(history)
        #expect(continuing.map(\.id) == ["movie", "alt"])
        #expect(continuing.last?.resume == 52)
        #expect(history.count == 5)
        #expect(catalog.work(for: "second")?.next(history: history, choices: [:])?.id == "alt")
        #expect(catalog.work(for: "second")?.next(history: history, choices: [:], inSeason: 2)?.id == "second")
    }

    @Test func neverResurrectsHiddenOrFinishedEntries() {
        let visible = [entry("second", 995, 80), entry("movie", 20, 40, done: true), entry("first", 32, 13)]
        #expect(catalog.continuing(visible).map(\.id) == ["first"])
        #expect(catalog.continuing(Array(visible.dropLast())).isEmpty)
        #expect(catalog.continuing([]).isEmpty)
        #expect(Catalog().continuing(visible).isEmpty)
    }

    @Test func recentLabelsDifferentiateSeasonsAndEpisodeRanges() throws {
        let work = try #require(catalog.work(for: "first"))
        #expect(work.parts.first?.resumeSubtitle == "S1 E1 · Harbor")
        #expect(work.parts.last?.resumeSubtitle == "S2 E1–3")
        #expect(catalog.work(for: "movie")?.parts.first?.resumeSubtitle == nil)
        var special = work.parts[0]
        special.season = 0
        #expect(special.episodeCode == L("特别篇") + " E1")
    }

    @Test func rowPlaybackAndAdvanceUseTheSameVersionRegardlessOfHistoryOrder() throws {
        let work = try #require(catalog.work(for: "first"))
        // The 4K version played most recently. No explicit version was chosen.
        let recent = [entry("first", 54, 3), entry("second", 0, 11), entry("alt", 92, 7)]
        let plan = work.playback(history: recent, choices: [:])
        #expect(plan.ordered.map(\.id) == ["alt", "second"])
        #expect(plan.next?.id == "alt")
        #expect(work.order(choices: [:], history: Array(recent.reversed())).first?.id == plan.next?.id)
        let explicit = work.playback(history: recent, choices: ["show:1.1": "first"])
        #expect(explicit.next?.id == "first")
        #expect(explicit.ordered.first == explicit.next)
        for invalid in ["missing", "second"] {
            let fallback = work.playback(history: recent, choices: ["show:1.1": invalid])
            #expect(fallback.next?.id == "alt")
            #expect(fallback.ordered.first == fallback.next)
        }
        let finished = recent + [entry("first", 999, 15)]
        #expect(work.next(history: finished, choices: [:])?.id == "second")
        #expect(work.next(history: finished, choices: [:], inSeason: 1)?.id == "first")
    }

    @Test func nextEpisodeUsesTheResumableVersionUnlessExplicitlyChanged() throws {
        var work = try #require(catalog.work(for: "first"))
        let before = MediaPart(file: CloudItem(id: "intro", name: "Introduction.mp4"), season: 1, episode: 0)
        work.parts.insert(before, at: 0)
        let seen = [entry("alt", 180, 10), entry("intro", 995, 50)]
        func advance(_ choices: [String: String]) -> CloudItem? {
            PlaybackSequence.next(after: before.file, queue: [], work: work,
                                  choices: choices, siblings: [], history: seen)
        }
        #expect(advance([:])?.id == "alt")
        #expect(advance(["show:1.1": "first"])?.id == "first")
        #expect(work.next(history: seen, choices: [:])?.file == advance([:]))
        let started = [entry("alt", 0, 15), entry("first", 2, 20)]
        #expect(work.order(choices: [:], history: started)[1].id == "first")
        #expect(work.playback(history: seen, choices: [:], inSeason: 3).ordered.isEmpty)
    }
}
