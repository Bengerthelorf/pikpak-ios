import Foundation
import Testing
@testable import PikPakKit

struct FilesCatalogTests {
    private func testStore() throws -> FilesCatalog {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        return FilesCatalog(root: path, domain: UUID())
    }

    private func table(_ rows: [CloudItem]) -> [String: CloudItem] { Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }) }

    @Test func excludesPrivateUnknownLargeAndDetachedEntries() throws {
        let db = try testStore()
        defer { try? FileManager.default.removeItem(at: db.root) }
        let file = CloudItem(id: "A", name: "Readme.PDF", bytes: 120, thumbnail: URL(string: "https://example.org/token_to_exclude"))
        let rows = [
            file, CloudItem(id: "B", name: "README.pdf", bytes: 120),
            CloudItem(id: "C", name: "Too large", bytes: ProviderDocument.maximumBytes + 1),
            CloudItem(id: "D", name: "Unknown size"),
            CloudItem(id: "E", name: ".pikpak-ios", folder: true),
            CloudItem(id: "F", name: "Personal.json", parent: "E", bytes: 12),
            CloudItem(id: "G", name: "Orphan", parent: "deleted", bytes: 1),
            CloudItem(id: "H", name: "Nested", parent: "A", bytes: 1),
            CloudItem(id: "I", name: "Empty", bytes: 0),
        ]
        let revision = try db.publish(table(rows))
        #expect(try db.publish(table(rows.reversed())) == revision)
        let page = try db.page(parent: "", limit: 2)
        #expect(page.more)
        #expect(page.items.map(\.name) == ["Readme.PDF", "README (2).pdf"])
        let second = try db.page(parent: "", after: page.items[1].id, expected: page.revision)
        #expect(!second.more && second.items.map(\.id) == ["I"])
        #expect(try db.page(parent: nil).items.count == 3)
        #expect(try db.lookup("F") == nil)
        #expect(try db.lookup("A")?.matches(file) == true)
        let bytes = try Data(contentsOf: db.root.appendingPathComponent(db.domain.uuidString + ".sqlite"))
        #expect(bytes.range(of: Data("token_to_exclude".utf8)) == nil)
        #expect(bytes.range(of: Data("Personal.json".utf8)) == nil)
    }

    @Test func changesIncludeMovesAndRevocations() throws {
        let db = try testStore()
        defer { try? FileManager.default.removeItem(at: db.root) }
        let folder = CloudItem(id: "F", name: "Folder", folder: true)
        var file = CloudItem(id: "M", name: "move.txt", bytes: 8)
        let other = CloudItem(id: "D", name: "gone.dat", bytes: 20)
        let before = try db.publish(table([file, folder, other]))
        let original = try #require(try db.lookup(file.id))
        file.parent = folder.id
        let after = try db.publish(table([file, folder]))
        #expect(after > before)
        #expect(throws: PikError.stale) { try db.page(parent: "", expected: before) }
        let moved = try #require(try db.lookup(file.id))
        #expect(original.contentVersion == moved.contentVersion && original.metadataVersion != moved.metadataVersion)
        #expect(!original.matches(file))
        func diff(_ scope: String?) throws -> ([String], [String]) {
            var edits = [String](), gone = [String]()
            let version = try db.changes(parent: scope, after: before) { entries, removed in
                edits += entries.map(\.id)
                gone += removed
            }
            #expect(version == after)
            return (edits, gone)
        }
        #expect(try diff("") == ([], ["D", "M"]))
        #expect(try diff(folder.id) == (["M"], []))
        #expect(try diff(nil) == (["M"], ["D"]))
        try db.discard()
        #expect(throws: PikError.unavailable) { try db.lookup(file.id) }
    }

    @Test func cancellationNeverPublishesHalfAnIndex() throws {
        let db = try testStore()
        defer { try? FileManager.default.removeItem(at: db.root) }
        let rows = (0..<480).map { CloudItem(id: "I\($0)", name: "\($0).txt", bytes: 1) }
        let original = try db.publish([:])
        var checks = 0
        #expect(throws: CancellationError.self) {
            try db.publish(table(rows)) {
                checks += 1
                if checks == 4 { throw CancellationError() }
            }
        }
        #expect(try db.revision() == original)
        #expect(try db.page(parent: "").items.isEmpty)
        let current = try db.publish(table(rows))
        var batches = [Int]()
        _ = try db.changes(parent: nil, after: original) { items, _ in batches.append(items.count) }
        #expect(batches == [200, 200, 80])
        #expect(throws: PikError.stale) { try db.changes(parent: nil, after: current + 1) { _, _ in } }
        for n in 0..<33 { _ = try db.publish(table([rows[n]])) }
        #expect(throws: PikError.stale) { try db.changes(parent: nil, after: original) { _, _ in } }
    }
}
extension FilesCatalogTests {
    @Test func scopedCredentialDoesNotTravelWithDocument() async throws {
        let file = CloudItem(id: "note", name: "Readme.txt", bytes: 12)
        var names = Set<String>()
        let item = try #require(ProviderDocument(file, occupied: &names))
        let domain = UUID()
        let (client, server) = fixtureClient([
            HTTPReply(["id": "note", "name": "Readme.txt", "size": 12, "web_content_link": "https://cdn.example.org/content"]),
            HTTPReply(["id": "note", "name": "Replaced.txt", "size": 12, "web_content_link": "https://cdn.example.org/other"]),
        ])
        let ticket = try await client.filesGrant(domain: domain)
        #expect(ticket.expires.timeIntervalSinceNow <= 3600)
        #expect(throws: PikError.signedOut) { try ticket.validate(UUID()) }
        #expect(throws: PikError.signedOut) { try ticket.validate(domain, now: ticket.expires) }
        let stored = try JSON.wrap(ticket).serialized
        #expect(!stored.contains("refresh-me") && !stored.contains("person@example.org"))
        let download = try await ticket.contentRequest(for: item, http: server)
        let queries = await server.requests
        #expect(queries.count == 1)
        #expect(queries.first?.url?.path == "/drive/v1/files/note")
        #expect(queries.first?.value(forHTTPHeaderField: "Authorization") == "Bearer old")
        #expect(download.url?.host == "cdn.example.org")
        #expect(download.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(download.value(forHTTPHeaderField: "X-Device-Id") == nil)
        await #expect(throws: PikError.stale) { try await ticket.contentRequest(for: item, http: server) }
    }
}
