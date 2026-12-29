import Foundation

enum WatchCondition: String, Identifiable, CaseIterable, Sendable {
    case any, unwatched, inProgress, finished, unknown
    var id: Self { self }
    var title: String {
        switch self {
        case .any: L("不限")
        case .unwatched: L("未观看")
        case .inProgress: L("观看中")
        case .finished: L("已看完")
        case .unknown: L("无观看记录")
        }
    }
    static func status(_ entry: HistoryEntry?) -> Self {
        guard let entry else { return .unknown }
        if entry.finished { return .finished }
        return entry.seconds > 0 ? .inProgress : .unwatched
    }
}

struct ShelfRule: Equatable, Sendable, Identifiable {
    var id = UUID().uuidString
    var title = ""
    var category: Shelf?
    var color: Annotation.Mark?
    var watch: WatchCondition = .any
    var days: Int?

    var isValid: Bool {
        id.isIdentifier && !title.trimmed.isEmpty && title.utf16.count <= 120 &&
            (days == nil || [7,30,90].contains(days ?? 0))
    }
    static var presets: [ShelfRule] {
        [
            ShelfRule(id: "recent", title: L("最近添加"), days: 30),
            ShelfRule(id: "watching", title: L("观看中"), watch: .inProgress),
            ShelfRule(id: "unwatched", title: L("未观看"), watch: .unwatched),
            ShelfRule(id: "finished", title: L("已看完"), watch: .finished)
        ]
    }
    var summary: String {
        var labels = [String]()
        if let category { labels.append(category.title) }
        if let color { labels.append(color.title) }
        if watch != .any { labels.append(watch.title) }
        if let days { labels.append(L("%@ 天内添加").replacingOccurrences(of: "%@", with: String(days))) }
        return labels.isEmpty ? L("全部作品") : labels.joined(separator: " · ")
    }

    /// Match a single media file against *every* clause before including it.
    /// A label on one edition and a history event on another cannot be combined.
    func filter(_ works: [Work], history: [HistoryEntry], annotations: [String: Annotation],
                now: Date = .now) -> [Work] {
        let prior = Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
        let start = days.map { now.addingTimeInterval(-Double($0) * 86400) }
        var matches = [Work]()
        for var work in works {
            if let category, work.category != category { continue }
            work.parts = work.parts.filter { item in
                if let color, annotations[item.id]?.color != color { return false }
                if watch != .any && WatchCondition.status(prior[item.id]) != watch { return false }
                if let start {
                    guard let date = item.file.created, date >= start && date <= now else { return false }
                }
                return true
            }
            if !work.parts.isEmpty { matches.append(work) }
        }
        if start != nil { matches.sort { ($0.added, $0.id) > ($1.added, $1.id) } }
        return matches
    }
}

extension CatalogPreferences {
    var customRules: [ShelfRule] {
        (collections ?? []).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    mutating func upsert(_ rule: ShelfRule) {
        guard rule.isValid, !ShelfRule.presets.contains(where: { $0.id == rule.id }) else { return }
        var rules = collections ?? []
        rules.removeAll { $0.id == rule.id }
        rules.append(rule)
        collections = rules.sorted { $0.id < $1.id }
    }
}

#if !arch(wasm32)
extension ShelfRule: Codable {}
extension WatchCondition: Codable {}
#endif
