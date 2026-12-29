import Foundation
import Testing
@testable import PikPakKit

struct CoverTests {
    @Test func directBeforeSubfolderAndEmptyFoldersLoseStaleCovers() throws {
        let folder = CloudItem(id: "f", name: "Media", folder: true)
        let nested = CloudItem(id: "child", name: "Trips", parent: "f", folder: true)
        let a = URL(string: "https://example.org/a.jpg")!
        let b = URL(string: "https://example.org/b.jpg")!
        let c = URL(string: "https://example.org/c.jpg")!
        let old = CloudItem(id: "old", name: "A.mp4", parent: "f", modified: .distantPast, thumbnail: a)
        let recent = CloudItem(id: "new", name: "B.png", parent: "f", modified: .now, thumbnail: b)
        let inner = CloudItem(id: "inner", name: "C.jpg", parent: "child", modified: .now, thumbnail: c)
        let outside = CloudItem(id: "moved", name: "Moved.jpg", thumbnail: c)
        let rows = [folder,nested,old,recent,inner,outside]
        let index = try DriveIndex(IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }),
                                                 fullSync: .now, lastSync: .now))
        #expect(index.totals["f"]?.pictures == [b,a,c])
        #expect(FolderArtwork.resolve("f", ids: ["old","inner","new"], index: index, open: [:]) == [a,c,b])
        #expect(FolderArtwork.resolve("f", ids: ["child","old"], index: index, open: [:]) == [c,a])
        #expect(FolderArtwork.resolve("f", ids: ["old","moved"], index: index, open: ["f":[recent]]) == [b])
        #expect(FolderArtwork.resolve("f", ids: ["inner"], index: index, open: ["f":[]]) == [])
        #expect(FolderArtwork.resolve("f", ids: ["inner"], index: index, open: ["child":[], "f":[old]]) == [a])
        var replacement = old
        replacement.thumbnail = b
        #expect(FolderArtwork.resolve("f", ids: ["old"], index: index, open: ["f":[replacement]]) == [b])
    }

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

    @Test func initialProbeIsBoundedAndInvalidated() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["files": [["id": "p", "name": "a.jpg", "thumbnail_link": "https://example.org/A"]]]),
            HTTPReply(["files": []]),
        ])
        let preview = CoverLoader(client: client)
        let folder = CloudItem(id: "f", name: "folder", folder: true)
        #expect(try await preview.load(folder).count == 1)
        #expect(try await preview.load(folder).count == 1)
        #expect(await server.requests.count == 1)
        await preview.invalidate()
        #expect(try await preview.load(folder).isEmpty)
        #expect(await server.requests.count == 2)
    }
}
