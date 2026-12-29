import Foundation
import Testing
@testable import PikPakKit

struct CaptionTests {
    @Test func reloadForeignEncodingsWithKnownBytes() throws {
        let records: [(CaptionEncoding, [UInt8], String)] = [
            (.gb18030, [0xd7,0xd6,0xc4,0xbb,0xb2,0xe2,0xca,0xd4], "字幕测试"),
            (.big5, [0xa6,0x72,0xb9,0xf5,0xb4,0xfa,0xb8,0xd5], "字幕測試"),
            (.sjis, [0x8e,0x9a,0x96,0x8b,0x82,0xcc,0x97,0xe1], "字幕の例"),
            (.windows1252, [0x93,0x43,0x61,0x66,0xe9,0x94], "“Café”")
        ]
        let header = "1\n00:00:00,000 --> 00:00:02,500\n"
        for (encoding, bytes, expected) in records {
            let data = Data(header.utf8) + Data(bytes)
            let track = try SubtitleTrack(data, name: "video.srt", encoding: encoding)
            #expect(track.text(at: 1) == expected)
            #expect(TextEncoding.decode(data, as: .utf8) == nil)
        }
    }

    @Test func unicodeBOMAndManualByteOrder() throws {
        let input = "1\n00:00:00,000 --> 00:00:02,500\n字幕"
        for encoding in [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian] {
            let data = try #require(input.data(using: encoding))
            #expect(try SubtitleTrack(data, name: "video.srt", encoding: .utf16).text(at: 1) == "字幕")
            if encoding == .utf16 { #expect(TextEncoding.decode(data) == input) }
        }
        #expect(TextEncoding.decode(Data([0xef, 0xbb, 0xbf]) + Data(input.utf8)) == input)
    }

    @Test func preferenceRanksOnlyAdjacentSubtitleFiles() {
        let video = CloudItem(id: "movie", name: "Arctic.en.mp4", parent: "shows")
        var rows = ["chs", "zh-Hant", "ja", "KOR", "en", "English"].map {
            CloudItem(id: $0, name: "Arctic.en." + $0 + ".srt", parent: "shows")
        }
        rows.append(CloudItem(id: "other", name: "Arctic.en.ja.srt", parent: "other"))
        rows.append(CloudItem(id: "none", name: "Arctic.en.vtt", parent: "shows"))
        for (language, key) in [(CaptionLanguage.korean,"KOR"), (.japanese,"ja"), (.english,"en"),
                                (.traditional,"zh-Hant"), (.simplified,"chs")] {
            let sorted = SubtitleTrack.matches(video, in: rows, preferring: language)
            #expect(sorted.first?.id == key)
            #expect(!sorted.contains(where: { $0.id == "other" }))
        }
        #expect(CaptionLanguage.device.score("en", deviceTag: "en-GB") == 3)
        #expect(CaptionLanguage.device.score("繁體", deviceTag: "zh-Hant-HK") == 3)
        #expect(CaptionLanguage.device.score("ja-JP", deviceTag: "ja") == 3)
        #expect(CaptionLanguage.traditional.score("zh") == 2)
    }

    @Test func captionDefaultsFromAndroidSurviveSyncWithoutLocalPermissions() throws {
        let before = SyncContent(state: AccountState(), keys: ServiceKeys())
        let source = DroidData(groups: ["settings/subtitles": ["defaults": [
            "encoding":"Sjis", "language":"Japanese", "delay":-420, "secondDelay":890, "size":125,
            "placement":"Top", "style":"Outline", "item":"content://private", "secondUri":"content://private-other"
        ]]])
        let plan = try source.plan(for: before, chosen: [.settings], index: nil, known: [])
        let applied = try plan.applying(to: before)
        let prefs = applied.state.settings
        #expect(prefs.captions.language == .japanese && prefs.captions.encoding == .sjis)
        #expect(prefs.captions.placement == .top && prefs.captions.style == .outline)
        #expect(prefs.subtitlesSize == 26.25)
        #expect(prefs.captions.delay == -0.42 && prefs.captions.secondDelay == 0.89)
        let settings = try applied.export(.settings)
        let serialized = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        #expect(!serialized.contains("content://") && !serialized.contains("private-other"))
        var restored = before
        try restored.replace(.settings, with: settings)
        #expect(restored.state.settings.captions == prefs.captions)
    }

    @Test func sampleAndNativeCommentsKeepClearOfBothCaptionTracks() {
        var prefs = CaptionPreferences()
        #expect(prefs.occupiedBand(height: 500, inset: 50, content: 0) == nil)
        #expect(prefs.occupiedBand(height: 500, inset: 50, content: 70) == 376...454)
        #expect(prefs.sampleCommentsAtTop(height: 500, inset: 50))
        prefs.placement = .top
        #expect(prefs.occupiedBand(height: 500, inset: 50, content: 70) == 46...124)
        #expect(!prefs.sampleCommentsAtTop(height: 500, inset: 50))
        #expect(prefs.sampleCommentsAtTop(height: 500, inset: 225))
        prefs.placement = .raised
        #expect(prefs.margin(height: 500, percent: 75, controls: false) == 110)
    }

    @Test func marginsAvoidControlsAndImportedDelaysAreClamped() {
        var prefs = AppPreferences()
        prefs.captions.placement = .raised
        #expect(prefs.captions.margin(height: 500, percent: 6, controls: false) == 110)
        #expect(prefs.captions.margin(height: 500, percent: 6, controls: true) == 146)
        prefs.captions.placement = .top
        #expect(prefs.captions.margin(height: 500, percent: 6, controls: true) == 86)
        prefs.captions.delay = 1e9
        prefs.captions.secondDelay = -1e9
        prefs.validate()
        #expect(prefs.captions.delay == 600 && prefs.captions.secondDelay == -600)
    }
}
