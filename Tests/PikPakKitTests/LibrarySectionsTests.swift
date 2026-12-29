import Foundation
import Testing
@testable import PikPakKit

struct LibrarySectionsTests {
    private func item(_ id: String) -> Work {
        let file = CloudItem(id: id, name: id + ".mp4")
        return Work(id: id, title: id, category: .film, parts: [MediaPart(file: file)], root: "")
    }

    @Test func localIndexHeadingsPreserveMembershipOrderAndPartialRows() {
        let catalog = ["B1", "A1", "A2", "B2", "A3", "C1"].map(item)
        let headings = ["A", "B", "C", "D"]
        let sections = LibrarySection.grouped(catalog, headings: headings) { entry in
            headings.firstIndex(of: String(entry.title.prefix(1))) ?? -1
        }
        #expect(sections.map(\.id) == [0,1,2])
        #expect(sections.compactMap(\.title) == ["A","B","C"])
        #expect(sections[0].lines(columns: 2).map(\.id) == ["A1","A3"])
        #expect(sections[0].lines(columns: 2).map { $0.items.map(\.title) } == [["A1","A2"],["A3"]])
        #expect(sections.flatMap { $0.lines(columns: 0).flatMap(\.items) }.map(\.id) == ["A1","A2","A3","B1","B2","C1"])
        #expect(sections[1].works.first?.parts.map(\.id) == ["B1"])
    }

    @Test func unsupportedCollationEntriesRemainReachable() {
        let items = ["☆","123","?"].map(item)
        let fallback = LibrarySection.grouped(items, headings: ["A","B"]) { $0.id == "☆" ? -1 : 3 }
        #expect(fallback.count == 1)
        #expect(fallback.first?.title == "#")
        #expect(fallback.first?.lines(columns: 9).first?.items.map(\.title) == items.map(\.title))
        #expect(LibrarySection.grouped([], headings: ["A"]) { _ in 0 }.isEmpty)
    }

    @Test func driveAndLibraryLayoutsAreIndependentAndPortable() throws {
        var workspace = SyncContent(state: AccountState(), keys: ServiceKeys())
        workspace.state.settings.grid = true
        workspace.state.settings.browsing.libraryList = true
        var second = SyncContent(state: AccountState(), keys: ServiceKeys())
        #expect(!second.state.settings.browsing.libraryList)
        try second.replace(.settings, with: workspace.export(.settings))
        #expect(second.state.settings.grid)
        #expect(second.state.settings.browsing.libraryList)
    }
}
