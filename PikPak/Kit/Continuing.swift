import Foundation

extension MediaPart {
    /// A short identifier fits both a recent item's second line and the
    /// primary play button. Do not change numbering for a multi-episode file.
    var episodeCode: String? {
        guard let episode else { return nil }
        let range = through.flatMap { $0 > episode ? "–" + String($0) : nil } ?? ""
        let prefix = season == 0 ? L("特别篇") : "S" + String(season ?? 1)
        return prefix + " E" + String(episode) + range
    }

    var resumeSubtitle: String? {
        guard let episodeCode else { return nil }
        if let title = subtitle?.trimmed.nonempty { return episodeCode + " · " + title }
        return episodeCode
    }
}

extension Catalog {
    /// The input already excludes hidden and private content. Keep only the
    /// newest resumable file of each *actual* work. A title can have different
    /// works with identical names and multiple editions per episode.
    func continuing(_ visible: [HistoryEntry]) -> [HistoryEntry] {
        var byWork = [Int: HistoryEntry]()
        for entry in visible {
            guard entry.resume > 0, let index = byFile[entry.id] else { continue }
            if let chosen = byWork[index], chosen.updated >= entry.updated { continue }
            byWork[index] = entry
        }
        return byWork.values.sorted { a, b in
            a.updated == b.updated ? a.id < b.id : a.updated > b.updated
        }
    }
}

extension HistoryEntry {
    var positionText: String {
        if finished { return L("已看完") }
        guard duration.isFinite && duration > 0 else { return Display.duration(seconds) }
        return Display.duration(seconds) + " / " + Display.duration(duration)
    }
}
