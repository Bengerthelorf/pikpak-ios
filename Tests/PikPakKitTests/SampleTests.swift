import Foundation
import Testing
@testable import PikPakKit

struct SampleTests {
    @Test func requestsAreAtomicAndProduceOneResultOnly() throws {
        var context = SampleCloud()
        let input = SampleCloud.resource
        #expect(try context.preview(input).rows.first?.path == "Sunrise.mov")
        #expect(throws: PikError.invalidInput) {
            try context.enqueue([input, "broken"], name: "", parent: "", existing: [])
        }
        #expect(context.tasks.isEmpty)
        let existing = [CloudItem(id: "orig", name: "sunrise.mov")]
        try context.enqueue([input, input], name: "", parent: "", existing: existing)
        #expect(context.tasks.map(\.name) == ["Sunrise (2).mov", "Sunrise (3).mov"])
        let first = try #require(context.tasks.first)
        context.removeTask(first.id)
        for _ in 1...9 { #expect(context.advance().isEmpty) }
        #expect(context.running && context.tasks.first?.progress == 0.9)
        let files = context.advance()
        #expect(files.count == 1)
        #expect(context.tasks.first?.fileID == files.first?.id)
        #expect(!context.running && context.advance().isEmpty)
    }

    @Test func nestedSelectionAndRevocation() throws {
        var context = SampleCloud()
        context.prepare()
        let folder = CloudItem(id: "folder", name: "Folder", folder: true)
        let item = CloudItem(id: "item", name: "Audio.m4a", parent: folder.id)
        let index = try DriveIndex(IndexSnapshot(rows: [folder.id: folder, item.id: item], cursor: nil, fullSync: .now, lastSync: .now))
        let result = try context.create([folder, item], index: index, protected: true, days: 1)
        #expect(!result.url.contains("://"))
        #expect(throws: PikError.wrongPassword) { try context.open(result.id, code: "") }
        let share = try context.open(result.id, code: result.code)
        #expect(share.files.map(\.id) == [folder.id])
        let copies = try context.copies(share, selected: [folder.id], parent: "", existing: [folder])
        #expect(copies.count == 2)
        #expect(copies[0].name == "Folder (2)")
        #expect(copies[1].parent == copies[0].id && copies[1].id != item.id)
        context.follow(result.id)
        #expect(context.records(owned: false) == [result])
        context.revoke(result.id, owned: true)
        #expect(context.records(owned: false).isEmpty)
        #expect(throws: PikError.unavailable) { try context.copies(share, selected: [folder.id], parent: "", existing: []) }
    }
}
