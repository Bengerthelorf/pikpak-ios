import Foundation
import Testing
@testable import PikPakKit

struct CommentSeasonTests {
    private func row(_ id: Int, _ name: String, series: Int = 42) -> CommentEpisode {
        CommentEpisode(id: String(id), series: "Coast", name: name, seriesID: String(series))
    }

    @Test func bindsExplicitLabelsButNeverConflictsOrCompilations() throws {
        let rows = [row(11, "S02E01 Coast"), row(12, "第二季 第二集"), row(13, "EP03"),
                    row(14, "EP04"), row(15, "04: other"), row(16, "第5话 海岸"), row(16, "第5话 海岸"),
                    row(17, "EP06–07"), row(18, "S1E08"), row(19, "S02E09E10"), row(20, "Episode 11"),
                    row(21, "2012 release"), row(22, "OVA 2"), row(23, "SP01"), row(24, "OAD 3"),
                    row(25, "无集数"), row(26, "第三季 第六集"), row(0, "EP07"), row(31, "EP01", series: 43)]
        let options = CommentSeason.matches(rows, season: 2)
        #expect(options.count == 2)
        let option = try #require(options.first)
        #expect(option.episodes == ["Episode:1":"11","Episode:2":"12","Episode:3":"13","Episode:5":"16","Episode:11":"20",
                                    "Ova:2":"22","Special:1":"23","Oad:3":"24"])
        #expect(options.last?.episodes == ["Episode:1":"31"])
    }

    @Test func bindingIsScopedAndAllVersionsFollowManualOverridesIndependently() throws {
        let source = try #require(CommentSeason.matches([row(123, "EP02")], season: 1).first)
        let a = MediaPart(file: CloudItem(id:"a", name:"Clip.mp4"), season: 1, episode: 2)
        let b = MediaPart(file: CloudItem(id:"b", name:"Clip.mkv"), season: 1, episode: 2)
        var next = a
        next.season = 2
        var notes = PlaybackNotes()
        let provider = String(repeating: "a", count: 64)
        notes.bindComments(source, service: provider, work: "Coast/01", season: 1)
        #expect(notes.commentEpisode(service: provider, work: "Coast/01", part: a) == "123")
        #expect(notes.commentEpisode(service: provider, work: "Coast/01", part: next) == nil)
        #expect(notes.commentEpisode(service: "other", work: "Coast/01", part: a) == nil)
        #expect(notes.commentEpisode(service: provider, work: "Coast/02", part: a) == nil)
        next.season = 1
        next.through = 3
        #expect(notes.commentEpisode(service: provider, work: "Coast/01", part: next) == nil)
        notes.setCommentEpisode("990", fileID: "a", service: provider)
        notes.commentEpisodes["legacy"] = "101"
        notes.clearLegacyEpisodes()
        #expect(notes.commentEpisodes["legacy"] == nil)
        #expect(notes.commentEpisode(service: provider, work: "Coast/01", part: a) == "990")
        #expect(notes.commentEpisode(service: provider, work: "Coast/01", part: b) == "123")
        notes.bindComments(nil, service: provider, work: "Coast/01", season: 1)
        #expect(notes.commentEpisode(service: provider, work: "Coast/01", part: a) == "990")
        #expect(notes.commentEpisode(service: provider, work: "Coast/01", part: b) == nil)
        #expect(notes.commentSeasons == nil)
    }

    @Test func playbackBackupIncludesSeasonMapsAndRejectsMalformedImportedIDs() throws {
        var content = SyncContent(state: AccountState(), keys: ServiceKeys())
        var restored = content
        let source = try #require(CommentSeason.matches([row(1, "01: Foo")], season: 4).first)
        content.state.notes.bindComments(source, service: "server", work: "coast", season: 4)
        let backup = try content.export(.playback)
        try restored.replace(.playback, with: backup)
        #expect(restored.state.notes == content.state.notes)
        var damaged = backup
        let key = try #require(damaged.records.keys.first)
        damaged.records[key]?["episodes"]["Episode:1"] = "0"
        #expect(throws: PikError.malformed) { try restored.replace(.playback, with: damaged) }
        #expect(restored.state.notes == content.state.notes)
        let old = Data(#"{"bookmarks":{},"loops":{},"skip":{},"commentDelay":{},"subtitleDelay":{},"secondDelay":{},"commentEpisodes":{}}"#.utf8)
        #expect(try JSONDecoder().decode(PlaybackNotes.self, from: old).commentSeasons == nil)
    }
}
