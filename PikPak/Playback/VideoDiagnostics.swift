#if os(iOS)
import SwiftUI
import AVFoundation

/// These preferences affect this device only. Never include file names,
/// service URLs, tokens or account identifiers in diagnostic overlays.
struct VideoDiagnostics: View {
    static let showSource = "player.diagnostics.source"
    static let showCounters = "player.diagnostics.stats"

    @AppStorage(VideoDiagnostics.showSource) private var source = false
    @AppStorage(VideoDiagnostics.showCounters) private var statistics = false
    @ObservedObject var player: PlayerSession

    var body: some View {
        if source || statistics {
            VStack(alignment: .leading, spacing: 3) {
                if source {
                    if let track = player.trackDescription { Text(track) }
                    if let rate = player.bitrateDescription { Text(L("码率") + " " + rate) }
                }
                if statistics {
                    Text(player.surfaceDescription)
                    if let drops = player.droppedFrames {
                        Text(L("丢帧") + " " + String(drops) + "  ·  " + PlayerSettings.speedText(Double(player.currentRate)))
                    }
                    if let buffer = player.bufferDescription { Text(L("缓冲") + " " + buffer) }
                    if let processing = player.effectStatus { Text(processing) }
                }
            }
            .font(.caption2.monospacedDigit())
            .lineLimit(2)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
        }
    }
}

extension PlayerSession {
    var trackDescription: String? {
        var pieces = [String]()
        if videoSize.width > 0, videoSize.height > 0, videoSize.width.isFinite, videoSize.height.isFinite {
            pieces.append("\(Int(videoSize.width)) × \(Int(videoSize.height))")
        }
        if let videoCodec { pieces.append(videoCodec) }
        if frameRate > 0 { pieces.append(frameRate.formatted(.number.precision(.fractionLength(0...2))) + " fps") }
        return pieces.isEmpty ? nil : pieces.joined(separator: "  ·  ")
    }

    var bitrateDescription: String? {
        let indicated = engine.currentItem?.accessLog()?.events.last?.indicatedBitrate ?? 0
        let rate = indicated > 0 ? indicated : Double(videoBitrate ?? 0)
        guard rate.isFinite, rate > 0 else { return nil }
        if rate < 1_000_000 { return (rate / 1000).formatted(.number.precision(.fractionLength(0))) + " kb/s" }
        return (rate / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " Mb/s"
    }

    var surfaceDescription: String {
        var pieces = [String]()
        if let sample = frameSample, playing && !buffering {
            pieces.append("Metal " + sample.submitted.formatted(.number.precision(.fractionLength(1))) + " fps")
            if let display = sample.display {
                pieces.append(display.formatted(.number.precision(.fractionLength(0...1))) + " Hz")
            }
            if sample.multiplier > 1 { pieces.append(String(sample.multiplier) + "×") }
        } else if let screen = videoScene?.screen {
            pieces.append(L("屏幕上限") + " " + String(screen.maximumFramesPerSecond) + " Hz")
        }
        return pieces.isEmpty ? "—" : pieces.joined(separator: "  ·  ")
    }

    var bufferDescription: String? {
        guard !local, let item = engine.currentItem else { return nil }
        let ranges: [(Double, Double)] = item.loadedTimeRanges.map {
            let range = $0.timeRangeValue
            return (range.start.seconds, range.end.seconds)
        }
        guard let length = VideoTelemetry.buffered(at: position, ranges: ranges) else { return nil }
        return length.formatted(.number.precision(.fractionLength(1))) + " " + L("秒")
    }

    var droppedFrames: Int? {
        guard let count = engine.currentItem?.accessLog()?.events.last?.numberOfDroppedVideoFrames, count >= 0 else { return nil }
        return Int(exactly: count)
    }
}
#endif
