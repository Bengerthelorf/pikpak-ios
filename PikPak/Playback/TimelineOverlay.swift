#if os(iOS)
import SwiftUI
import AVFoundation
import CoreText

struct TimelineOverlay: View {
    @ObservedObject var player: PlayerSession
    @ObservedObject var tracks: PlaybackTracks
    @ObservedObject var model: Workspace
    var controls: Bool
    @State private var captionHeight = 0.0
    private var settings: AppPreferences { model.state.settings }

    var body: some View {
        if let id = player.item?.id {
            GeometryReader { geo in
                let options = settings.captions
                let top = options.placement == .top
                let inset = options.margin(height: geo.size.height, percent: settings.subtitlesMargin, controls: controls)
                let band = options.occupiedBand(height: geo.size.height, inset: inset, content: captionHeight)
                ZStack(alignment: top ? .top : .bottom) {
                    if let comments = tracks.comments, settings.showDanmaku {
                        CommentOverlay(engine: player.engine, track: comments, revision: tracks.commentRevision,
                                       options: settings, delay: model.state.notes.commentDelay[id] ?? 0, captionBand: band)
                    }
                    VStack(spacing: 5) {
                        if let label = tracks.first?.text(at: player.position, delay: model.state.notes.subtitleDelay[id] ?? options.delay) {
                            subtitle(label, secondary: false)
                        }
                        if let label = tracks.second?.text(at: player.position, delay: model.state.notes.secondDelay[id] ?? options.secondDelay) {
                            subtitle(label, secondary: true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { captionHeight = $0 }
                    .padding(top ? .top : .bottom, inset)
                    .frame(maxWidth: .infinity)
                }.frame(width: geo.size.width, height: geo.size.height, alignment: top ? .top : .bottom)
            }
            .allowsHitTesting(false)
        }
    }

    private func subtitle(_ text: String, secondary: Bool) -> some View {
        SubtitleLine(text: text, size: settings.subtitlesSize, secondary: secondary, style: settings.captions.style)
    }
}

private struct CommentOverlay: View {
    let engine: AVPlayer
    let track: CommentTrack
    let revision: UUID
    let options: AppPreferences
    let delay: Double
    let captionBand: ClosedRange<Double>?
    @State private var layout = CommentLayout.empty
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var spacing: Double { options.danmakuSize * 1.32 }

    private struct Input: Equatable {
        var id: UUID
        var size: CGSize
        var blocked: [String]
        var seconds: Double
        var font: Double
        var coverage: Double
        var visibility: CommentVisibility
    }
    var body: some View {
        GeometryReader { proxy in
            let visibility = CommentVisibility(scrolling: options.visibility.scrolling && !reduced,
                                               top: options.visibility.top, bottom: options.visibility.bottom)
            let input = Input(id: revision, size: proxy.size, blocked: options.mutedWords,
                              seconds: options.danmakuSeconds, font: options.danmakuSize, coverage: options.danmakuCoverage,
                              visibility: visibility)
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: engine.rate == 0)) { _ in
                let seconds = engine.currentTime().seconds - delay
                Canvas { context, size in
                    let lines = layout.visible(at: seconds)
                    context.opacity = options.danmakuOpacity
                    for line in lines where !reduced || line.comment.mode != 1 {
                        let point = CGPoint(x: line.x(at: seconds, in: size.width), y: 10 + (Double(line.row) + 0.5) * spacing)
                        if let captionBand, captionBand.overlaps((point.y - spacing / 2)...(point.y + spacing / 2)) { continue }
                        let title = Text(verbatim: line.comment.text).font(.system(size: options.danmakuSize, weight: .semibold))
                        context.draw(title.foregroundColor(.black.opacity(0.8)), at: CGPoint(x: point.x + 1, y: point.y + 1))
                        context.draw(title.foregroundColor(Color(rgb: line.comment.color)), at: point)
                    }
                }
            }
            .task(id: input) {
                let value = track
                let worker = Task.detached(priority: .utility) {
                    let rows = Int(max(0, input.size.height * input.coverage - 16) / (input.font * 1.32))
                    let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, input.font, nil)
                    let key = NSAttributedString.Key(kCTFontAttributeName as String)
                    return CommentLayout(value, width: input.size.width, lanes: rows, duration: input.seconds,
                                         blocked: input.blocked, visibility: input.visibility) { text in
                        let attr = NSAttributedString(string: text, attributes: [key: font])
                        return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), nil, nil, nil)
                    }
                }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { layout = result }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
#endif
