import Foundation
import Testing
@testable import PikPakKit

struct CoverTests {
    @Test func stableOrderingAndGrouping() {
        let first = CloudItem(id: "first", name: "1.png")
        let doc = CloudItem(id: "doc", name: "2.pdf")
        let second = CloudItem(id: "second", name: "3.jpg")
        let groups = FileGrouping.kind.sections([first,doc,second], index: nil)
        #expect(groups.keys == [FileKind.image.title, FileKind.document.title])
        #expect(groups.items[FileKind.image.title] == [first,second])
        #expect(FileGrouping.none.sections([doc], index: nil).items[""] == [doc])
    }

    @Test func coverSelectionsSurviveBothBackupFormats() throws {
        var legacy = Annotation(coverID: "A")
        legacy.coverIDs.append("B")
        legacy.coverIDs.append("A")
        #expect(legacy.coverIDs == ["A","B"])
        let archive = DroidData(groups: ["drive/folder-covers": [
            "f": ["items": [["id":"X"],["id":"Y","parent":"sub","path":["sub"]],["id":"Z"]]]
        ]])
        let local = SyncContent(state: AccountState(), keys: ServiceKeys())
        let plan = try archive.plan(for: local, chosen: [.drive], index: nil, known: [])
        #expect(plan.count == 1)
        #expect(plan.skipped == 0)
        let imported = try plan.applying(to: local)
        var restored = local
        try restored.replace(.drive, with: imported.export(.drive))
        #expect(restored.state.annotations["f"]?.coverIDs == ["X","Y","Z"])
        #expect(try archive.plan(for: restored, chosen: [.drive], index: nil, known: []).count == 0)
        let error = DroidData(groups: ["drive/folder-covers": ["f": ["items": [["id":"A"],["id":"A"]]]]])
        #expect(throws: PikError.malformed) { try error.plan(for: local, chosen: [.drive], index: nil, known: []) }
    }
}
