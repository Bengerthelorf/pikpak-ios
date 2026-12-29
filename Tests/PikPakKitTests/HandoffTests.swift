import Testing
import Foundation
@testable import PikPakKit

struct HandoffTests {
    let first = String(repeating: "a", count: 64)
    let second = String(repeating: "b", count: 64)
    private func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    @Test func widgetRequiresMatchingProfileAndToken() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = ResumeSnapshot.Row(id: UUID(), item: "video001", title: "Lake", subtitle: "Two", progress: 0.5)
        let snapshot = ResumeSnapshot(scope: first, rows: [row])
        try AppGroup.write(Data(first.utf8), to: AppGroup.owner(root))
        try AppGroup.write(JSONEncoder().encode(snapshot), to: AppGroup.snapshot(root))
        let link = try #require(row.link)
        #expect(!link.absoluteString.contains("video001"))
        #expect(try ResumeSnapshot.read(in: root).resolve(link, scope: first) == row)
        #expect(snapshot.resolve(link, scope: second) == nil)
        #expect(snapshot.resolve(link.appending(queryItems: [.init(name: "fake", value: "1")]), scope: first) == nil)
        #expect(snapshot.resolve(URL(string: "pikpak-ios://resume/video001")!, scope: first) == nil)
        try AppGroup.write(Data(second.utf8), to: AppGroup.owner(root))
        #expect(throws: InboxFailure.invalid) { try ResumeSnapshot.read(in: root) }
    }

    @Test func publicationIsAtomicAndScoped() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        var packet = PendingImport(scope: first)
        try packet.prepare(in: root)
        let file = try PendingImport.File(name: "行程计划.pdf")
        packet.files.append(file)
        #expect(throws: (any Error).self) { try packet.commit(in: root) }
        try Data("hello".utf8).write(to: file.url(in: packet.folder(in: root)))
        #expect(try PendingImport.list(in: root, account: first).isEmpty)
        try packet.commit(in: root)
        #expect(try PendingImport.list(in: root, account: first) == [packet])
        #expect(try PendingImport.list(in: root, account: second).isEmpty)
        #expect(try PendingImport.list(in: root, account: first, now: Date.now.addingTimeInterval(8 * 86400)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: packet.folder(in: root).path))
    }

    @Test func rejectSymlinksAndInvalidFileNames() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["../photo", "", "new\\folder", "..", "line\n", "/", String(repeating: "中", count: 180)] {
            #expect(throws: InboxFailure.invalid) { try PendingImport.File(name: name) }
        }
        var packet = PendingImport(scope: first)
        try packet.prepare(in: root)
        let file = try PendingImport.File(name: "symlink")
        packet.files = [file]
        try Data("other".utf8).write(to: AppGroup.owner(root))
        try FileManager.default.createSymbolicLink(at: file.url(in: packet.folder(in: root)),
                                                   withDestinationURL: AppGroup.owner(root))
        #expect(throws: InboxFailure.invalid) { try packet.validate(in: root) }
        packet.files = []
        packet.text = String(repeating: "a", count: 32769)
        #expect(throws: InboxFailure.invalid) { try packet.validate(in: root) }
    }
}
extension HandoffTests {
    @Test func folderWidgetSharesOnlyExplicitNamesAndOpaqueLinkIDs() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = CloudItem(id: "catalogueID", name: "Trips", parent: "parentID", folder: true,
                               thumbnail: URL(string: "https://example.org/bearer"))
        var local = HomeFolders()
        try local.add(folder)
        try local.add(folder)
        #expect(local.entries.count == 1)
        let snapshot = local.snapshot(scope: first)
        let bytes = try JSONEncoder().encode(snapshot)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("catalogueID") && !text.contains("parentID") && !text.contains("bearer"))
        try AppGroup.write(Data(first.utf8), to: AppGroup.owner(root))
        try AppGroup.write(bytes, to: AppGroup.folderSnapshot(root))
        let current = try HomeSnapshot.read(in: root)
        let url = try #require(current.rows.first?.link)
        #expect(local.resolve(url, snapshot: current, account: first)?.id == folder.id)
        #expect(local.resolve(url, snapshot: current, account: second) == nil)
        #expect(local.resolve(url.appending(queryItems: [.init(name: "f", value: "1")]), snapshot: current, account: first) == nil)
        #expect(local.resolve(try #require(URL(string: "pikpak-ios://folder/catalogueID")), snapshot: current, account: first) == nil)
        local.remove(folder.id)
        try local.add(folder)
        #expect(local.resolve(url, snapshot: current, account: first) == nil)
        try AppGroup.write(Data(second.utf8), to: AppGroup.owner(root))
        #expect(throws: InboxFailure.invalid) { try HomeSnapshot.read(in: root) }
    }

    @Test func homeFolderLinksAreLocalBoundedAndCannotContainFiles() throws {
        var source = SyncContent(state: AccountState(), keys: ServiceKeys())
        var folders = HomeFolders()
        #expect(throws: PikError.invalidInput) { try folders.add(CloudItem(id: "x", name: "Film.mov")) }
        for i in 1...4 {
            try folders.add(CloudItem(id: "private\(i)", name: "Trips \(i)", folder: true))
        }
        #expect(folders.entries.count == 4 && folders.full)
        #expect(throws: PikError.oversized) { try folders.add(CloudItem(id: "fifth", name: "Fifth", folder: true)) }
        source.state.homeFolders = folders
        for area in SyncArea.allCases {
            let exported = try JSONEncoder().encode(source.export(area))
            #expect(!String(decoding: exported, as: UTF8.self).contains("private1"))
        }
    }
}
extension HandoffTests {
    @Test func providerFileURLYieldsACopyAndKeepsItsExtension() throws {
        let root = try temporary()
        let external = try temporary()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: external)
        }
        var packet = PendingImport(scope: first)
        try packet.prepare(in: root)
        let directory = packet.folder(in: root)
        let source = external.appendingPathComponent("provider-export.pdf")
        let bytes = Data("independent attachment".utf8)
        try bytes.write(to: source)
        let file = try PendingImport.File.stage(source, suggested: "行程", extensionHint: nil, directory: directory)
        #expect(file.name == "行程.pdf")
        try FileManager.default.removeItem(at: source)
        #expect(try Data(contentsOf: file.url(in: directory)) == bytes)
        let unnamed = external.appendingPathComponent("asset")
        try bytes.write(to: unnamed)
        let other = try PendingImport.File.stage(unnamed, suggested: nil, extensionHint: "png", directory: directory)
        #expect(other.name == "asset.png")
        packet.files = [file, other]
        try packet.commit(in: root)
        #expect(try PendingImport.list(in: root, account: first) == [packet])
    }

    @Test func refusesLinksDirectoriesURLsAndPreviouslyStagedData() throws {
        let root = try temporary()
        let external = try temporary()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: external)
        }
        let packet = PendingImport(scope: first)
        try packet.prepare(in: root)
        let folder = packet.folder(in: root)
        let source = external.appendingPathComponent("a.txt")
        let alias = external.appendingPathComponent("alias")
        try Data("test".utf8).write(to: source)
        try Data(first.utf8).write(to: AppGroup.owner(root))
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
        for url in [URL(string: "https://example.org/movie.mov")!, URL(string: "file://remote/payload")!,
                    alias, external, AppGroup.owner(root)] {
            #expect(throws: (any Error).self) {
                try PendingImport.File.stage(url, suggested: nil, extensionHint: nil, directory: folder)
            }
        }
        #expect(throws: InboxFailure.invalid) {
            try PendingImport.File.stage(source, suggested: "../escape", extensionHint: nil, directory: folder)
        }
        let firstFile = try PendingImport.File.stage(source, suggested: nil, extensionHint: nil, directory: folder)
        #expect(throws: InboxFailure.invalid) {
            try PendingImport.File.stage(firstFile.url(in: folder), suggested: nil, extensionHint: nil, directory: folder)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }
}
