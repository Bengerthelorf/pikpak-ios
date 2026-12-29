import Testing
import Foundation
@testable import PikPakKit

struct VideoTests {
    let hd = VideoSize(width: 1920, height: 1080)
    let ultra = VideoSize(width: 3840, height: 2160)

    @Test func frameLimitsAndSeeks() throws {
        let options = AppPreferences(interpolation: 4)
        let plan = try #require(VideoPlan(source: hd, viewport: hd, hdr: false, options: options, refresh: 60))
        #expect(plan.count(gap: 1 / 23.976) == 2)
        #expect(plan.count(gap: 1 / 59.94) == 1)
        #expect(plan.count(gap: 1 / 20.0) == 3)
        #expect(plan.count(gap: 0.5) == 1)
        #expect(plan.count(gap: 0) == 1)
        #expect(plan.phase(previous: 1, current: 1.04, clock: 1.0599) == 0.5)
        #expect(plan.phase(previous: 1, current: 1.04, clock: 1.07) == 0.5)
        #expect(plan.phase(previous: 1, current: 1.04, clock: 1.1) == 1)
        #expect(plan.phase(previous: 9, current: 1.04, clock: 1.05) == 1)
        let pro = try #require(VideoPlan(source: hd, viewport: hd, hdr: false, options: options, refresh: 120))
        #expect(pro.count(gap: 1 / 30) == 4)
        let fast = try #require(VideoPlan(source: hd, viewport: hd, hdr: false, options: options, refresh: 120, playbackRate: 2))
        #expect(fast.count(gap: 1 / 30) == 2)
    }

    @Test func fallbackAndScale() throws {
        #expect(VideoPlan(source: hd, viewport: hd, hdr: true, options: AppPreferences(filter: .animation), refresh: 60) == nil)
        #expect(VideoPlan(source: ultra, viewport: hd, hdr: false, options: AppPreferences(interpolation: 3), refresh: 60) == nil)
        #expect(VideoPlan(source: hd, viewport: hd, hdr: false, options: AppPreferences(), refresh: 60) == nil)
        let options = AppPreferences(filter: .natural, outputHeight: -1, interpolation: 3)
        let portrait = VideoSize(width: 720, height: 1280)
        let render = try #require(VideoPlan(source: portrait, viewport: hd, hdr: false, options: options, refresh: 120))
        #expect(render.output == VideoSize(width: 1080, height: 1920))
        #expect(render.analysis == portrait)
        let economy = try #require(VideoPlan(source: ultra, viewport: hd, hdr: false, options: options, refresh: 120, reducedPower: true))
        #expect(economy.analysis == VideoSize(width: 640, height: 360))
        #expect(economy.detail == VideoSize(width: 1280, height: 720))
        #expect(economy.output == hd)
        #expect(economy.multiplier == 1)
    }

    @Test func modelResourcesAreComplete() throws {
        let home = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("PikPak/Resources/Models")
        let one = try Data(contentsOf: home.appendingPathComponent("mulut-stage-1.rgba"))
        let two = try Data(contentsOf: home.appendingPathComponent("mulut-stage-2.rgba"))
        #expect(one.count == 289 * 289 * 4)
        #expect(two.count == 1156 * 867 * 4)
        #expect(Digest.sha256(one).hex == "aeef912a5818bde21887c3020ef28e5ac79313b99eee44bd7649e363733fb226")
        #expect(Digest.sha256(two).hex == "f326d27317b75e1b60afce3ee0ce62bde1121e6f9e125512d1e79a12e5604916")
    }
}
