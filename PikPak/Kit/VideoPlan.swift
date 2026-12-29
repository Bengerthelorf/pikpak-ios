#if !arch(wasm32)
import Foundation

struct VideoSize: Equatable, Sendable {
    var width: Int
    var height: Int
    var short: Int { min(width, height) }
    var long: Int { max(width, height) }
    var valid: Bool { short > 0 && long <= 8192 }
    var text: String { "\(width) × \(height)" }

    func fit(shortEdge: Int, maximum: Int = 4096) -> Self {
        guard valid, shortEdge > 0 else { return self }
        let scale = min(Double(shortEdge) / Double(short), Double(maximum) / Double(long))
        return VideoSize(width: max(1, Int((Double(width) * scale).rounded())),
                         height: max(1, Int((Double(height) * scale).rounded())))
    }
}

/// Frame dimensions refer to the encoded orientation. Fractional refresh
/// budgets (24 fps on a 60 Hz panel) must not schedule extra intermediate frames.
struct VideoPlan: Equatable, Sendable {
    let source: VideoSize
    let output: VideoSize
    let analysis: VideoSize
    let detail: VideoSize
    let filter: VideoFilter
    let efficient: Bool
    let strength: Float
    let sharpening: Float
    let multiplier: Int
    let refresh: Int
    let playbackRate: Double

    static func requested(_ preferences: AppPreferences) -> Bool {
        preferences.needsVideoProcessing
    }

    init?(source: VideoSize, viewport: VideoSize, hdr: Bool, options: AppPreferences, refresh: Int,
          playbackRate: Double = 1, reducedPower: Bool = false, fps: Double = 0,
          codec: String? = nil, bitrate: Double = 0) {
        guard !hdr, source.valid, source.long <= 4096, source.short <= 2160,
              viewport.valid, playbackRate.isFinite else { return nil }
        self.source = source
        self.playbackRate = min(4, max(0.25, playbackRate))
        self.refresh = min(240, max(1, refresh))
        let target = options.outputHeight == -1 ? viewport.short : options.outputHeight
        output = source.fit(shortEdge: max(1, min(2160, target > 0 ? target : source.short)))
        let cost = FrameHealth.savePower(source: source, output: output, fps: fps, rate: self.playbackRate,
                                         codec: codec, bitrate: bitrate)
        let adaptive = options.filter == .automatic && cost
        efficient = reducedPower || adaptive || options.filter == .economy
        let algorithm: VideoFilter = options.filter.usesLookupTables ? .natural : options.filter
        filter = options.strength > 0 ? algorithm : .off
        strength = Float(max(0, min(1, options.strength)))
        sharpening = Float(max(0, min(1, options.sharpening)))
        let eligible = source.short <= 1080 && source.long <= 1920
        multiplier = eligible && !reducedPower ? min(4, max(1, options.interpolation)) : 1
        // Evaluate the residual on a bounded grid, then add it to the original
        // video. A larger source must never be replaced by a low-resolution model input.
        let edge = filter == .animation ? (efficient ? 540 : 1080) : (efficient ? 360 : 720)
        analysis = source.fit(shortEdge: min(source.short, edge), maximum: edge * 2)
        detail = output.fit(shortEdge: min(output.short, edge * 2), maximum: edge * 4)
        if filter == .off && sharpening == 0 && multiplier == 1 && output == source { return nil }
    }

    func count(gap: Double) -> Int {
        guard gap.isFinite && gap >= 0.008 && gap <= 0.1001 else { return 1 }
        let maxCount = Int((Double(refresh) * gap / playbackRate + 0.03).rounded(.down))
        return min(multiplier, max(1, maxCount))
    }

    /// The original frames are retained for one source interval. A seek,
    /// stall or an incompatible cadence immediately returns to the new frame.
    func phase(previous: Double, current: Double, clock: Double) -> Float {
        let gap = current - previous
        let steps = count(gap: gap)
        guard steps > 1, clock.isFinite, clock >= current - 0.002 else { return 1 }
        let progress = min(1, max(0, (clock - current) / gap))
        let index = (progress * Double(steps) + 0.07).rounded(.down)
        return Float(min(1, index / Double(steps)))
    }
}
#endif
