import Foundation
import Testing
@testable import PikPakKit

struct VideoRouteTests {
    @Test func shortEdgeSettingsNeverAffectStreamSelection() throws {
        var settings = AppPreferences()
        settings.quality = 720
        settings.outputHeight = 896
        settings.setVideoRoute(for: 720, to: 1536)
        settings.setVideoRoute(for: 1080, to: VideoResolution.disabled)
        settings.filter = .automatic
        settings.validate()
        #expect(settings.outputHeight == 896)
        #expect(settings.videoOptions(for: 720).outputHeight == 1536)
        #expect(settings.videoOptions(for: 720).quality == 720)
        #expect(settings.videoOptions(for: 480).outputHeight == 896)
        #expect(settings.videoOptions(for: 1080).usesSystemPlayer(for: .video))
        settings.interpolation = 2
        #expect(settings.videoOptions(for: 1080).needsVideoProcessing)
        settings.setVideoRoute(for: 720, to: nil)
        #expect(settings.videoOptions(for: 720).outputHeight == 896)
        #expect(VideoResolution.choices(including: 896).contains(896))
        #expect(VideoResolution.choices(including: 720).filter { $0 == 720 }.count == 1)
        #expect(VideoResolution.custom(" 1536 ") == 1536)
        #expect(VideoResolution.custom("2160") == 2160)
        #expect(VideoResolution.custom("1") == 1)
        for invalid in ["2161","0","-1","＋1","24p","55.5",""] {
            #expect(VideoResolution.custom(invalid) == nil)
        }
    }

    @Test func doNotPersistLabelsUrlsOrUnexpectedValues() throws {
        var settings = AppPreferences()
        settings.videoOutputs = ["720":900, "1080":-100, "2160":5120, "1080p":123, "rendition.signed-url":480]
        settings.validate()
        #expect(settings.videoOutputs == ["720":900])
        #expect(VideoResolution.edge(.nan) == nil && VideoResolution.edge(.infinity) == nil)
        #expect(VideoResolution.edge(720.01) == 720)
        #expect(VideoResolution.edge(16384) == nil)
        var before = SyncContent(state: AccountState(), keys: ServiceKeys())
        before.state.settings = settings
        before.state.settings.playbackInterface = .extended
        var copy = SyncContent(state: AccountState(), keys: ServiceKeys())
        try copy.replace(.settings, with: before.export(.settings))
        #expect(copy.state.settings.playbackInterface == .extended)
        #expect(copy.state.settings.videoOutputs == ["720":900])
    }

    @Test func androidRenditionsAreMappedWithoutReadingPrivateNames() throws {
        let data = DroidData(groups: ["settings/video":[
            "video_processing_mode":["value":"Auto"],"video_output.720":["value":"Qhd"],
            "video_output.480":["value":"1000"],"video_output.1080":["value":"Window"],
            "video_output.2160":["value":"-2"], "video_output.rendition.label":["value":"480"]
        ]])
        let empty = SyncContent(state: AccountState(), keys: ServiceKeys())
        let settings = try data.plan(for: empty, chosen: [.settings], index: nil, known: []).applying(to: empty).state.settings
        #expect(settings.videoOutputs == ["720":1440,"480":1000,"1080":-1,"2160":-2])
        #expect(settings.filter == .automatic)
    }

    @Test func automaticModeRespectsKnownCodecsFrameBudgetsAndPower() throws {
        let size = VideoSize(width: 1280, height: 720)
        var prefs = AppPreferences(filter: .automatic, outputHeight: 1536, interpolation: 3)
        func plan(_ fps: Double, _ bits: Double, _ codec: String? = "H.264", reduced: Bool = false) throws -> VideoPlan {
            try #require(VideoPlan(source: size, viewport: size, hdr: false, options: prefs, refresh: 120,
                                   reducedPower: reduced, fps: fps, codec: codec, bitrate: bits))
        }
        let normal = try plan(24, 4_000_000)
        #expect(normal.filter == .natural && normal.output.short == 1536)
        #expect(normal.analysis.short == 720 && !normal.efficient)
        let economy = try plan(60, 10_000_000)
        #expect(economy.efficient && economy.analysis.short == 360)
        #expect(try plan(24, 800_000).efficient)
        #expect(try !plan(24, 800_000, "HEVC").efficient)
        #expect(try !plan(24, 800_000, nil).efficient)
        #expect(try plan(24, 4_000_000, reduced: true).multiplier == 1)
        prefs.filter = .economy
        #expect(try plan(24, 4_000_000).analysis.short == 360)
        prefs.filter = .natural
        #expect(try !plan(60, 10_000_000).efficient)
    }

    @Test func sustainedDropsDisableAndThreeStableWindowsRestoreInterpolation() {
        var meter = FrameHealth()
        meter.observe(rendered: 54, dropped: 6)
        #expect(!meter.constrained)
        meter.observe(rendered: 54, dropped: 6)
        #expect(meter.constrained)
        meter.observe(rendered: 60, dropped: 0)
        meter.observe(rendered: 60, dropped: 0)
        #expect(meter.constrained)
        meter.observe(rendered: 60, dropped: 0)
        #expect(!meter.constrained)
        var view = RenderHealth()
        var requests = 0
        for i in 0...60 {
            view.record(Double(i)/30, playing: true) { requests += 1; return (i/30)*5 }
        }
        #expect(requests == 3)
        #expect(view.constrained)
        view.record(5.0, playing: true) { 0 }
        #expect(!view.constrained)
        view.record(5.5, playing: false) { 0 }
        #expect(!view.constrained)
    }
}
