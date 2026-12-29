import Foundation
import Testing
@testable import PikPakKit

struct StateTests {
    @Test func historyNewestPositionWinsIncludingBackwardSeek() {
        let now = Date()
        let first = HistoryEntry(id: "1", name: "Title.mp4", seconds: 90, duration: 100, updated: now)
        let back = HistoryEntry(id: "1", name: "1", seconds: 30, duration: 100, updated: now.addingTimeInterval(1))
        var journal = WatchJournal(entries: [first])
        journal.merge([back, first])
        #expect(journal.entries.count == 1)
        #expect(journal.entries.first?.seconds == 30)
        #expect(journal.entries.first?.name == "Title.mp4")
        journal.remove(["1"], now: now.addingTimeInterval(5))
        journal.merge([first, back])
        #expect(journal.entries.isEmpty)
        var newer = first
        newer.updated = now.addingTimeInterval(6)
        journal.merge([newer, first])
        #expect(journal.entries == [newer])
    }

    @Test func normalizeRestoredSettings() throws {
        var state = AccountState()
        state.settings.startTab = 77
        state.settings.quality = -999
        state.settings.danmakuSeconds = 0
        state.settings.transferLimit = -1
        state.library.roots = [.root, .root, .init(id: "bad", name: "foo.mp4")]
        state.annotations["f"] = Annotation(note: "note", color: .red)
        let data = try JSONEncoder().encode(state)
        #expect(!String(decoding: data, as: UTF8.self).contains("metaTubeToken"))
        var restored = try JSONDecoder().decode(AccountState.self, from: data)
        #expect(restored == state)
        restored.normalize()
        #expect(restored.settings.transferLimit == 0)
        #expect(restored.settings.quality == 1080)
        #expect(restored.library.roots == [.root])
        #expect(!SkipRule(intro: 10, credits: 90).shouldSkipCredits(position: 1, duration: 100))
        #expect(SkipRule(credits: 40).shouldSkipCredits(position: 260, duration: 300))
    }
}
