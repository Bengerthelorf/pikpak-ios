import Testing
@testable import PikPakKit

struct TelemetryTests {
    @Test func precisionChangesDoNotReinterpretPreviousMovement() throws {
        var session = try #require(PrecisionScrub(duration: 1600, position: 40, x: 50))
        session.move(x: 70, lift: 0, width: 200)
        #expect(session.position == 200)
        session.move(x: 70, lift: 32, width: 200)
        #expect(session.position == 200 && session.divisor == 4)
        session.move(x: 90, lift: 60, width: 200)
        #expect(session.position == 240)
        session.move(x: 92, lift: 72, width: 200)
        #expect(session.position == 241 && session.divisor == 16)
        session.move(x: 94, lift: 92, width: 200, reversed: true)
        #expect(session.position == 240 && session.origin == 40)
        session.move(x: 900, lift: 0, width: 200)
        #expect(session.position == 1600)
        session.move(x: -30, lift: 0, width: 200)
        #expect(session.position == 0)
        session.move(x: 10, lift: 0, width: 0)
        #expect(session.position == 0)
        #expect(PrecisionScrub(duration: .nan, position: 0, x: 0) == nil)
    }

    @Test func discontinuousRangesDoNotOverstateBufferDuration() {
        #expect(VideoTelemetry.buffered(at: 3, ranges: [(5, 11), (0, 6), (14, 40), (11, 12)]) == 9)
        #expect(VideoTelemetry.buffered(at: 12, ranges: [(0, 11), (13, 50)]) == 0)
        #expect(VideoTelemetry.buffered(at: 12, ranges: [(.nan, 15), (8, .infinity)]) == nil)
        #expect(VideoTelemetry.buffered(at: .infinity, ranges: [(8, 11)]) == nil)
    }

    @Test func onlySubmittedFramesAreCountedAndLongPausesResetTheWindow() {
        var meter = FrameRateSamples()
        var samples = [FrameRateSamples.Sample]()
        for i in 0...48 {
            let time = Double(i) / 48.0
            if let sample = meter.record(time: time, interval: 1 / 120, multiplier: 2) { samples.append(sample) }
            #expect(meter.record(time: time, interval: 1 / 120, multiplier: 2) == nil)
        }
        #expect(samples == [.init(submitted: 48, display: 120, multiplier: 2)])
        #expect(meter.record(time: 9, interval: 0, multiplier: 1) == nil)
        #expect(meter.record(time: 9.5, interval: 0, multiplier: 1) == nil)
        #expect(meter.record(time: 10, interval: .nan, multiplier: 1) == .init(submitted: 2, display: nil, multiplier: 1))
        #expect(meter.record(time: .nan, interval: 0, multiplier: 0) == nil)
    }

    @Test func fourCCAndZoomAreBounded() {
        #expect(VideoTelemetry.codec(0x68766331) == "HEVC")
        #expect(VideoTelemetry.codec(0x61766331) == "H.264")
        #expect(VideoTelemetry.codec(0x61763031) == "AV1")
        #expect(VideoTelemetry.codec(0x00000001) == nil)
        #expect(VideoTelemetry.zoom(1.5, by: 1.5) == 2.25)
        #expect(VideoTelemetry.zoom(2, by: 8) == 3)
        #expect(VideoTelemetry.zoom(1, by: 0.5) == 1)
        #expect(VideoTelemetry.zoom(.infinity, by: 0.5) == 1)
    }
}
