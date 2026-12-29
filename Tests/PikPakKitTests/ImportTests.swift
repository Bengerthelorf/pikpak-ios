import Foundation
import Testing
@testable import PikPakKit

struct ImportTests {
    private let file = "UEsDBBQAAAAIAO1mnV2GphA2BwAAAAUAAAAIAAAAb2svYS50eHTLSM3JyQcAUEsDBBQAAAAAAO1mnV0Mfn/YBAAAAAQAAAAIAAAAbm90ZS50eHR0ZXN0UEsBAhQDFAAAAAgA7WadXYamEDYHAAAABQAAAAgAAAAAAAAAAAAAAIABAAAAAG9rL2EudHh0UEsBAhQDFAAAAAAA7WadXQx+f9gEAAAABAAAAAgAAAAAAAAAAAAAAIABLQAAAG5vdGUudHh0UEsFBgAAAAACAAIAbAAAAFcAAAAAAA=="
    private let unsafe = "UEsDBBQAAAAIAO1mnV2GphA2BwAAAAUAAAAMAAAALi4vYmFkL2EudHh0y0jNyckHAFBLAwQUAAAAAADtZp1dDH5/2AQAAAAEAAAACAAAAG5vdGUudHh0dGVzdFBLAQIUAxQAAAAIAO1mnV2GphA2BwAAAAUAAAAMAAAAAAAAAAAAAACAAQAAAAAuLi9iYWQvYS50eHRQSwECFAMUAAAAAADtZp1dDH5/2AQAAAAEAAAACAAAAAAAAAAAAAAAgAExAAAAbm90ZS50eHRQSwUGAAAAAAIAAgBwAAAAWwAAAAAA"

    @Test func extractSelection() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let zip = try ZIPArchive(data: #require(Data(base64Encoded: file)))
        #expect(zip.entries.map(\.path) == ["ok/a.txt", "note.txt"])
        let folder = try zip.extract(["ok/a.txt"], inside: dir)
        #expect(try Data(contentsOf: folder.appendingPathComponent("ok/a.txt")) == Data("hello".utf8))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("note.txt").path))
    }

    @Test func invalidZipAndTruncatedHeaders() throws {
        let bad = try #require(Data(base64Encoded: unsafe))
        #expect(throws: PikError.unsafeFile) { try ZIPArchive(data: bad) }
        let valid = try #require(Data(base64Encoded: file))
        for i in 0..<valid.count { #expect(throws: PikError.self) { try ZIPArchive(data: valid.prefix(i)) } }
    }

    @Test func zipChecksumFailureRemovesOutput() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var data = try #require(Data(base64Encoded: file))
        let location = try #require(data.range(of: Data("test".utf8)))
        data[location.lowerBound] ^= 16
        let zip = try ZIPArchive(data: data)
        #expect(throws: PikError.damaged) { try zip.extract(["ok/a.txt", "note.txt"], inside: dir) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func torrentOriginalInfoBytes() throws {
        let info = "d6:lengthi5e4:name5:a.txt12:piece lengthi16384e6:pieces20:01234567890123456789e"
        let bytes = Data(("d4:info" + info + "e").utf8)
        let torrent = try Torrent(bytes)
        #expect(torrent.title == "a.txt")
        #expect(torrent.files.first?.bytes == 5)
        #expect(torrent.hash == Digest.sha1(Data(info.utf8)).hex)
        #expect(try Incoming.offline(torrent.magnet) == torrent.magnet)
        #expect(throws: PikError.self) { try Torrent(bytes.dropLast()) }
        #expect(throws: PikError.self) { try Torrent(Data(("d4:info" + info + "4:info" + info + "e").utf8)) }
        #expect(throws: PikError.self) { try Torrent(Data(repeating: 108, count: 1000)) }
    }

    @Test func separateSharesFromCloudTasks() throws {
        let link = try ShareLink(["share_id": "ABCDE", "pass_code": "X0r4"])
        #expect(try ShareAddress(link.text).code == "X0r4")
        let share = try ShareAddress("链接 https://mypikpak.com/s/ABCDE。 提取码：X0r4")
        #expect(share.id == "ABCDE" && share.code == "X0r4")
        #expect(throws: PikError.invalidInput) { try Incoming.offline("https://mypikpak.com/s/ABCDE") }
        #expect(throws: PikError.invalidInput) { try ShareAddress("https://evil.example/s/ABCDE") }
        #expect(throws: PikError.invalidInput) { try ShareAddress("https://a@mypikpak.com/s/ABCDE") }
        #expect(throws: PikError.invalidInput) { try ShareAddress("https://mypikpak.com/s/ABCDE/../x") }
        #expect(throws: PikError.invalidInput) { try Incoming.offline("magnet:?xt=urn:btih:") }
        #expect(try Incoming.offline("地址 https://example.org/sample。") == "https://example.org/sample")
    }

    @Test func nestedLinkChecksAncestry() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["share_status": "OK", "pass_code_token": "result"]),
            HTTPReply(["files": [["id": "child", "kind": "drive#folder", "name": "folder"]]]),
            HTTPReply(["files": [["id": "item", "name": "item.pdf"]]]),
            HTTPReply(["share_status": "OK", "restore_status": "RESTORE_COMPLETE"]),
        ])
        let opened = try await client.openShare("https://mypikpak.com/s/ABCDE/child?pass_code=CODE")
        #expect(opened.files.first?.id == "item")
        try await client.saveShare(opened, ids: ["item"], to: "dest")
        let requests = await server.requests
        #expect(requests[0].param("pass_code") == "CODE")
        #expect(requests[1].param("pass_code_token") == "result")
        #expect(requests[2].param("parent_id") == "child")
        #expect(requests[3].body["ancestor_ids"] == ["child"])
        #expect(requests[3].body["parent_id"] == "dest")
    }

    @Test func cloudTaskProgressAndSafeDeletion() async throws {
        let (client, server) = fixtureClient([
            HTTPReply(["tasks": [["id": "task", "name": "Sample", "progress": 127, "phase": "PHASE_TYPE_RUNNING"]]]),
            HTTPReply([:]),
        ])
        let tasks = try await client.tasks()
        #expect(tasks.first?.progress == 1)
        try await client.deleteTasks(["task"], deleteFiles: false)
        #expect(await server.requests.last?.param("delete_files") == "false")
    }
}
