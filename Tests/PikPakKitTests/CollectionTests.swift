import Foundation
import Testing
@testable import PikPakKit

struct CollectionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var versions: Work {
        let files: [CloudItem] = [
            CloudItem(id: "first", name: "A.mp4", created: now.addingTimeInterval(-60)),
            CloudItem(id: "second", name: "B.mp4", created: now.addingTimeInterval(-86400)),
            CloudItem(id: "future", name: "C.mp4", created: now.addingTimeInterval(10)),
            CloudItem(id: "old", name: "D.mp4", created: now.addingTimeInterval(-86400 * 40)),
            CloudItem(id: "unknown", name: "E.mp4")
        ]
        return Work(id: "film", title: "Film", category: .film, parts: files.map { MediaPart(file: $0) }, root: "")
    }

    @Test func allPredicatesMustReferToTheSameFile() {
        let current = HistoryEntry(id: "first", name: "A.mp4", seconds: 1, duration: 60)
        let summary = ShelfRule(title: "进行中", category: .film, color: .blue, watch: .inProgress, days: 7)
        let labels = ["second": Annotation(color: .blue)]
        #expect(summary.filter([versions], history: [current], annotations: labels, now: now).isEmpty)
        let both = labels.merging(["first":Annotation(color: .blue)]) { a, _ in a }
        let matches = summary.filter([versions], history: [current], annotations: both, now: now)
        #expect(matches.first?.parts.map(\.id) == ["first"])
        var rule = summary
        rule.category = .series
        #expect(rule.filter([versions], history: [current], annotations: both, now: now).isEmpty)
        let recent = ShelfRule(title: "本月", days: 30).filter([versions], history: [], annotations: [:], now: now)
        #expect(recent.first?.parts.map(\.id) == ["first","second"])
    }

    @Test func progressZeroIsDistinctFromNoRecord() {
        let zero = HistoryEntry(id: "first", name: "A.mp4", seconds: 0, duration: 300)
        let marked = HistoryEntry(id: "second", name: "B.mp4", seconds: 3, duration: 300, markedWatched: true)
        #expect(WatchCondition.status(nil) == .unknown)
        #expect(WatchCondition.status(zero) == .unwatched)
        #expect(WatchCondition.status(marked) == .finished)
        let progress = ShelfRule(watch: .unwatched)
        let filtered = progress.filter([versions], history: [zero,marked], annotations: [:])
        #expect(filtered.first?.parts.map(\.id) == ["first"])
        #expect(ShelfRule(watch: .unknown).filter([versions], history: [zero,marked], annotations: [:]).first?.parts.count == 3)
    }

    @Test func portableRulesAndLocalSelectionAcrossDevices() throws {
        var local = SyncContent(state: AccountState(), keys: ServiceKeys())
        local.state.library.upsert(ShelfRule(id: "A", title: "收藏", color: .red, days: 7))
        local.state.settings.lastCollection = "A"
        let android = DroidData(groups: ["media-library/collection": [
            "custom": ["title": "新片", "color": "Blue", "kind": "Films", "watch": "InProgress", "days": 90]
        ]])
        let plan = try android.plan(for: local, chosen: [.library], index: nil, known: [])
        #expect(plan.count == 1)
        let imported = try plan.applying(to: local)
        let original = try #require(imported.state.library.collections?.first(where: { $0.id == "droid-custom" }))
        #expect(original.title == "新片")
        #expect(original.watch == .inProgress && original.color == .blue && original.days == 90 && original.category == .film)
        #expect(imported.state.library.collections?.count == 2)
        var replacement = original
        replacement.watch = .unknown
        var copy = imported
        copy.state.library.upsert(replacement)
        #expect(copy.state.library.collections?.count == 2)
        var other = SyncContent(state: AccountState(), keys: ServiceKeys())
        try other.replace(.library, with: copy.export(.library))
        try other.replace(.settings, with: copy.export(.settings))
        #expect(other.state.library.collections == copy.state.library.collections)
        #expect(other.state.settings.lastCollection == nil)
        #expect(!ShelfRule(title: "bad", days: 50).isValid)
    }
}
