#if !arch(wasm32)
import Foundation

/// Do not switch the processing budget on a single slow frame. Measure
/// several windows and use separate thresholds for recovery and overload.
struct FrameHealth: Equatable, Sendable {
    private(set) var constrained = false
    private var slow = 0
    private var steady = 0

    mutating func observe(rendered: Int, dropped: Int) {
        guard rendered >= 0, dropped >= 0, Double(rendered) + Double(dropped) >= 12 else {
            slow = 0
            steady = 0
            return
        }
        let ratio = Double(dropped) / (Double(rendered) + Double(dropped))
        if !constrained, dropped >= 3, ratio >= 0.05 {
            slow += 1
            steady = 0
            if slow >= 2 { constrained = true; slow = 0 }
        } else if constrained, ratio <= 0.01 {
            slow = 0
            steady += 1
            if steady >= 3 { constrained = false; steady = 0 }
        } else {
            slow = 0
            steady = 0
        }
    }

    static func savePower(source: VideoSize, output: VideoSize, fps: Double, rate: Double,
                          codec: String?, bitrate: Double) -> Bool {
        guard source.valid, output.valid, fps.isFinite, fps > 0,
              rate.isFinite, rate > 0 else { return false }
        let load = Double(source.width * source.height) * fps
        let speed = rate * fps
        if speed >= 48 || load * rate > 62_208_000 ||
            Double(output.width * output.height) * speed > 124_416_000 { return true }
        guard bitrate.isFinite, bitrate > 0 else { return false }
        switch codec {
        case "H.264": return bitrate / load < 0.045
        case "HEVC", "AV1", "VP9": return bitrate / load < 0.025
        default: return false
        }
    }
}

/// Sample actual changes to the cumulative AVPlayer drop count once per
/// second. Ignore stream switches, seeks, pauses, missing logs and resets.
struct RenderHealth: Sendable {
    private var health = FrameHealth()
    private var start: Double?
    private var previousDrops: Int?
    private var frames = 0
    var constrained: Bool { health.constrained }

    mutating func record(_ now: Double, playing: Bool, dropped: () -> Int?) {
        guard now.isFinite, playing else { self = Self(); return }
        guard let start, now >= start, now - start < 2.5 else {
            self = Self()
            self.start = now
            previousDrops = dropped()
            return
        }
        frames += 1
        guard now - start >= 1 else { return }
        self.start = now
        let count = dropped()
        defer {
            previousDrops = count
            frames = 0
        }
        guard let count, count >= 0, let previousDrops, previousDrops >= 0, count >= previousDrops else {
            health = FrameHealth()
            return
        }
        health.observe(rendered: frames, dropped: count - previousDrops)
    }
}
#endif
