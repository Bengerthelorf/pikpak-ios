#if os(iOS)
import SwiftUI
import UIKit

/// Keep the system slider, including its accessible adjustable control,
/// while allowing a smaller timescale when a finger moves above the track.
struct PrecisionSlider: UIViewRepresentable {
    let position: Double
    let duration: Double
    var preview: (PrecisionScrub?) -> Void
    var editing: (Bool) -> Void
    var seek: (Double) -> Void

    func makeUIView(context: Context) -> PlaybackSlider {
        let slider = PlaybackSlider()
        slider.accessibilityLabel = L("播放进度")
        slider.accessibilityHint = L("拖动时向上滑可精细调整进度。")
        slider.addAction(UIAction { [weak slider] _ in
            guard let slider, slider.scrub == nil, !slider.isTracking else { return }
            slider.seek?(Double(slider.value))
        }, for: .valueChanged)
        return slider
    }

    func updateUIView(_ slider: PlaybackSlider, context: Context) {
        slider.preview = preview
        slider.editing = editing
        slider.seek = seek
        slider.isEnabled = context.environment.isEnabled && duration > 0
        guard slider.scrub == nil else { return }
        slider.maximumValue = Float(max(1, duration))
        slider.value = Float(min(max(0, position), duration))
        slider.accessibilityValue = Display.duration(position) + " / " + Display.duration(duration)
    }
}

@MainActor
final class PlaybackSlider: UISlider {
    fileprivate var scrub: PrecisionScrub?
    fileprivate var preview: ((PrecisionScrub?) -> Void)?
    fileprivate var editing: ((Bool) -> Void)?
    fileprivate var seek: ((Double) -> Void)?
    private var origin: CGFloat = 0
    private var travel: CGFloat = 0
    private var reversed = false
    private let feedback = UISelectionFeedbackGenerator()

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let track = trackRect(forBounds: bounds)
        let minX = thumbRect(forBounds: bounds, trackRect: track, value: minimumValue).midX
        let maxX = thumbRect(forBounds: bounds, trackRect: track, value: maximumValue).midX
        travel = abs(maxX - minX)
        reversed = minX > maxX
        guard isEnabled, travel > 0 else { return false }
        let point = touch.location(in: self)
        let thumb = thumbRect(forBounds: bounds, trackRect: track, value: value)
        let nearThumb = abs(point.x - thumb.midX) <= max(22, thumb.width / 2)
        guard let draft = PrecisionScrub(duration: Double(maximumValue), position: Double(value),
                                         x: Double(nearThumb ? point.x : thumb.midX)) else { return false }
        origin = point.y
        scrub = draft
        isHighlighted = true
        editing?(true)
        feedback.prepare()
        update(point)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard scrub != nil else { return false }
        update(touch.location(in: self))
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        guard scrub != nil else { return }
        if let touch { update(touch.location(in: self)) }
        finish(commit: true)
    }

    override func cancelTracking(with event: UIEvent?) {
        finish(commit: false)
    }

    private func update(_ point: CGPoint) {
        guard var draft = scrub else { return }
        draft.move(x: Double(point.x), lift: Double(origin - point.y), width: Double(travel), reversed: reversed)
        if draft.divisor != scrub?.divisor { feedback.selectionChanged() }
        scrub = draft
        value = Float(draft.position)
        preview?(draft)
    }

    private func finish(commit: Bool) {
        guard let draft = scrub else { return }
        scrub = nil
        isHighlighted = false
        if commit { seek?(draft.position) }
        else { value = Float(draft.origin) }
        preview?(nil)
        editing?(false)
    }

    override func accessibilityIncrement() { adjust(by: 15) }
    override func accessibilityDecrement() { adjust(by: -15) }
    private func adjust(by seconds: Float) {
        guard isEnabled else { return }
        value = min(maximumValue, max(minimumValue, value + seconds))
        accessibilityValue = Display.duration(Double(value)) + " / " + Display.duration(Double(maximumValue))
        seek?(Double(value))
    }
}
#endif
