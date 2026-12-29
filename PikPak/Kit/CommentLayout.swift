#if !arch(wasm32)
import Foundation

/// Compute lanes once per viewport, using the entry and exit times of each
/// bounding box. A wide, faster comment may not catch a shorter one in front.
struct CommentLayout: Sendable {
    struct Line: Sendable {
        let comment: TimedComment
        let row: Int
        let width: Double
        let end: Double
        func x(at seconds: Double, in screen: Double) -> Double {
            guard comment.mode == 1 else { return screen / 2 }
            let fraction = (seconds - comment.start) / (end - comment.start)
            return screen + width / 2 - (screen + width) * fraction
        }
    }
    private struct Slot {
        var entered: Double = -.infinity
        var end: Double = -.infinity
    }

    static let empty = CommentLayout()
    private(set) var lines: [Line] = []
    private var span = 0.0
    private init() {}

    init(_ track: CommentTrack, width: Double, lanes: Int, duration: Double, blocked: [String] = [],
         visibility: CommentVisibility = CommentVisibility(), measure: (String) -> Double) {
        guard width > 0, width.isFinite, duration > 0, duration.isFinite, lanes > 0 else { return }
        span = duration
        let rows = min(48, lanes)
        var free = Array(repeating: Slot(), count: rows)
        let hidden = blocked.filter { !$0.trimmed.isEmpty }.map { $0.trimmed.lowercased() }
        for item in track.list where visibility.shows(item.mode) {
            if Task.isCancelled { break }
            let lower = item.text.lowercased()
            if hidden.contains(where: lower.contains) { continue }
            let length = max(1, measure(item.text) + 12)
            let moving = item.mode == 1
            let time = moving ? duration : min(duration, 4)
            let start = item.start
            let arrival = moving ? start + time * width / (length + width) : start
            for n in 0..<rows {
                let row = item.mode == 4 ? rows - n - 1 : n
                let slot = free[row]
                guard slot.entered <= start, slot.end <= arrival else { continue }
                let end = start + time
                free[row] = Slot(entered: moving ? start + time * length / (length + width) : end, end: end)
                lines.append(Line(comment: item, row: row, width: length, end: end))
                break
            }
        }
    }

    func visible(at seconds: Double) -> [Line] {
        guard seconds.isFinite, seconds >= 0 else { return [] }
        let start = lines.partitionIndex { $0.comment.start > seconds - span }
        let end = lines.partitionIndex { $0.comment.start > seconds }
        return lines[start..<end].filter { $0.end > seconds }
    }
}
#endif
