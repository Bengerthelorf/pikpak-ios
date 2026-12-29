import Foundation

extension SkipRule {
    var intervals: [RepeatRange] { [opening, ending].compactMap { $0 } }
    func valid(for duration: Double) -> Bool {
        guard !intervals.isEmpty else { return true }
        if let opening, let ending, opening.end > ending.start { return false }
        return duration.isFinite && duration >= 60 &&
            intervals.allSatisfy { $0.valid && $0.end <= duration && $0.end - $0.start < duration / 2 }
    }
}

/// A decision lasts for a whole episode, including changes of media source.
/// An intentional seek into a range must win over an automatic skip.
struct SkipDecision: Equatable, Sendable {
    var cancelled = false
    private(set) var used = [RepeatRange]()
    var notice: SkippedInterval?

    mutating func undo(_ id: UUID) -> Double? {
        guard let notice, id == notice.id else { return nil }
        cancelled = true
        self.notice = nil
        return notice.position
    }

    mutating func jump(at time: Double, duration: Double, rule: SkipRule) -> Double? {
        guard !cancelled, rule.valid(for: duration),
              let interval = rule.intervals.first(where: { $0.includes(time) && !used.contains($0) }) else { return nil }
        used.append(interval)
        let target = min(interval.end, duration - 1)
        guard target > time else { return nil }
        notice = SkippedInterval(position: time, intro: interval == rule.opening)
        return target
    }

    mutating func seek(from: Double, to: Double, rule: SkipRule) {
        notice = nil
        for interval in rule.intervals where !used.contains(interval) {
            if interval.includes(to) || (to < from && to <= interval.start && from >= interval.start) {
                used.append(interval)
            }
        }
    }
}

extension PlaybackNotes {
    mutating func record(_ id: String, title: String, at time: Double) {
        guard !id.isEmpty, time.isFinite, time >= 0 else { return }
        let label = String((title.trimmed.nonempty ?? Display.duration(time)).prefix(180))
        var list = bookmarks[id] ?? []
        if let index = list.firstIndex(where: { abs($0.seconds - time) < 0.25 }) {
            list[index].name = label
        } else {
            list.append(Bookmark(name: label, seconds: time))
        }
        bookmarks[id] = list.sorted { $0.seconds < $1.seconds }
    }
}
struct PlaybackTransition: Equatable, Sendable {
    var cancelled = false

    func canAdvance(autoplay: Bool, repeating: Bool, timer: SleepMode?) -> Bool {
        autoplay && !cancelled && !repeating && timer != .endOfItem
    }

    private func timeLeft(position: Double, duration: Double, rate: Double) -> Double? {
        guard !cancelled, position.isFinite, position >= 0, duration.isFinite, duration > position,
              rate.isFinite, rate > 0 else { return nil }
        return (duration - position) / rate
    }

    func prepare(position: Double, duration: Double, rate: Double) -> Bool {
        guard let remaining = timeLeft(position: position, duration: duration, rate: rate) else { return false }
        return remaining <= 15
    }

    func countdown(position: Double, duration: Double, rate: Double) -> Int? {
        guard let remaining = timeLeft(position: position, duration: duration, rate: rate),
              remaining <= 5 else { return nil }
        return max(1, Int(remaining.rounded(.up)))
    }
}

enum PlaybackSequence {
    /// An explicit queue takes precedence, followed by the selected version
    /// of each episode. The end of a work never falls through to another cut.
    static func next(after item: CloudItem, queue: [CloudItem], work: Work?,
                     choices: [String: String], siblings: [CloudItem], history: [HistoryEntry] = []) -> CloudItem? {
        if let explicit = queue.first(where: { $0.id != item.id && $0.kind.playable }) { return explicit }
        if let work, let current = work.parts.first(where: { $0.id == item.id }) {
            let sequence = work.order(choices: choices, history: history)
            guard let offset = sequence.firstIndex(where: { $0.slot == current.slot }),
                  sequence.indices.contains(offset + 1) else { return nil }
            return sequence[offset + 1].file
        }
        let files = FileOrder.name.sorted(siblings, descending: false).filter { $0.kind == item.kind }
        guard let offset = files.firstIndex(where: { $0.id == item.id }), files.indices.contains(offset + 1) else { return nil }
        return files[offset + 1]
    }
}

struct SkippedInterval: Identifiable, Equatable, Sendable {
    var id = UUID()
    let position: Double
    let intro: Bool
    var title: String { intro ? L("已跳过片头") : L("已跳过片尾") }
}
