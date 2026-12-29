#if !arch(wasm32)
import Foundation

/// A vertical movement changes the sensitivity of future horizontal
/// movement only. Crossing a threshold must never jump to another time.
struct PrecisionScrub: Equatable, Sendable {
    let duration: Double
    let origin: Double
    private(set) var position: Double
    private(set) var divisor = 1
    private var previous: Double

    init?(duration: Double, position: Double, x: Double) {
        guard duration.isFinite, duration > 0, position.isFinite, x.isFinite else { return nil }
        self.duration = duration
        origin = min(duration, max(0, position))
        self.position = origin
        previous = x
    }

    mutating func move(x: Double, lift: Double, width: Double, reversed: Bool = false) {
        guard x.isFinite, lift.isFinite, width.isFinite, width > 0 else { return }
        divisor = lift >= 72 ? 16 : (lift >= 32 ? 4 : 1)
        let fraction = (x - previous) / width / Double(divisor)
        position = min(duration, max(0, position + duration * (reversed ? -fraction : fraction)))
        previous = x
    }
}

struct FrameRateSamples: Sendable {
    struct Sample: Equatable, Sendable {
        let submitted: Double
        let display: Double?
        let multiplier: Int
    }
    private var start: Double?
    private var frames = 0
    private var previous: Double?

    /// Count actual submissions to the Metal command queue, not decoded
    /// frames or CADisplayLink ticks when the previous image was reused.
    mutating func record(time: Double, interval: Double, multiplier: Int) -> Sample? {
        guard time.isFinite else { self = Self(); return nil }
        defer { previous = time }
        guard let start, let previous, time >= previous, time - previous <= 0.5 else {
            self.start = time
            frames = 0
            return nil
        }
        guard time > previous else { return nil }
        frames += 1
        let elapsed = time - start
        guard elapsed >= 1 else { return nil }
        let measured = Double(frames) / elapsed
        let rate = interval.isFinite && interval > 0 ? 1 / interval : 0
        self.start = time
        frames = 0
        return Sample(submitted: measured, display: (1...480).contains(rate) ? rate : nil,
                      multiplier: max(1, multiplier))
    }
}

enum VideoTelemetry {
    static func codec(_ code: UInt32) -> String? {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        switch text {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        case "dvhe", "dvh1": return "Dolby Vision"
        case "": return nil
        default: return text
        }
    }

    /// Sum only playable media from the playhead to the first gap.
    static func buffered(at position: Double, ranges: [(Double, Double)]) -> Double? {
        guard position.isFinite, position >= 0 else { return nil }
        let valid = ranges.filter { $0.0.isFinite && $0.1.isFinite && $0.1 > $0.0 }
        guard !valid.isEmpty else { return nil }
        var end = position
        for (start, stop) in valid.sorted(by: { $0.0 < $1.0 }) {
            guard start <= end + 0.001 else { break }
            end = max(end, stop)
        }
        return end - position
    }

    static func zoom(_ current: Double, by factor: Double) -> Double {
        guard current.isFinite, factor.isFinite, factor > 0 else { return 1 }
        return min(3, max(1, current * factor))
    }
}
#endif
