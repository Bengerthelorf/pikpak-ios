import Foundation
import Testing
@testable import PikPakKit

struct FollowedSourcesTests {
    private func route(_ path: [String] = [], code: String = "secret") throws -> WatchedShare {
        let parents = path.map { CloudItem(id: $0, name: $0, folder: true) }
        return try WatchedShare(OpenShare(id: "share", token: "never-persist", code: code, parents: parents, files: []))
    }

    @Test func deviceWatchesUseStablePathsAndIsolatedRevisions() throws {
        var config = FollowRoutes()
        let before = try route(["top", "inner"])
        let updated = try route(["top", "inner"], code: "changed")
        #expect(before.id == updated.id && before.revision != updated.revision)
        try config.watch(before)
        try config.watch(updated)
        try config.watch(route(["top"]))
        try config.set(source: "", watching: true)
        #expect(config.shares.count == 2 && config.revisions.count == 3)
        #expect(!config.revisions.contains(before.revision))
        #expect(throws: PikError.invalidInput) { try route(["top", "top"]) }
        #expect(throws: PikError.invalidInput) { try route([".."]) }
        #expect(throws: PikError.invalidInput) { try route(code: String(repeating: "X", count: 129)) }
        let contents = try JSONEncoder().encode(config)
        #expect(contents.range(of: Data("never-persist".utf8)) == nil)
        #expect(try JSONDecoder().decode(FollowRoutes.self, from: contents) == config)
    }

    @Test func partialFailuresPreserveTheLastCompleteBaseline() throws {
        var state = FollowStatus()
        #expect(state.apply(["one", "two"]) == 0)
        state.failed(unavailable: false)
        #expect(state.status == .incomplete)
        #expect(state.apply(["two", "three"]) == 1)
        #expect(state.additions == ["three"])
        state.failed(unavailable: true)
        let encoded = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(FollowStatus.self, from: encoded)
        #expect(state.status == .unavailable && state.files == ["two", "three"])
        #expect(state.apply(["three", "two"]) == 0)
        state.read()
        #expect(state.additions.isEmpty)
        #expect(state.apply(["four", "two"]) == 1)
        #expect(state.apply(["two"]) == 0 && state.additions.isEmpty)
    }

    @Test func workSourcesHaveIndependentExclusionsAndOnlyTrackVideo() throws {
        let parent = CloudItem(id: "A", name: "Parent", folder: true)
        let nested = CloudItem(id: "B", name: "Child", parent: "A", folder: true)
        let hidden = CloudItem(id: "C", name: "Ignored", parent: "A", folder: true)
        let rows = [
            parent, nested, hidden, CloudItem(id: "D", name: "clip.mov", parent: "A"),
            CloudItem(id: "E", name: "clip.mov", parent: "B"), CloudItem(id: "F", name: "clip.mov", parent: "C"),
            CloudItem(id: "G", name: "music.mp3", parent: "A")
        ]
        var preferences = CatalogPreferences(roots: [parent, nested])
        preferences.policies["A"] = FolderPolicy(excluded: ["C"])
        let table = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let index = try DriveIndex(IndexSnapshot(rows: table, cursor: nil, fullSync: .now, lastSync: .now))
        #expect(try FollowStatus.library("A", preferences: preferences, index: index) == ["D"])
        #expect(try FollowStatus.library("B", preferences: preferences, index: index) == ["E"])
        #expect(throws: PikError.unavailable) { try FollowStatus.library("C", preferences: preferences, index: index) }
    }

    private let access: HTTPReply = HTTPReply(["share_id": "share", "share_status": "OK", "pass_code_token": "token"])
    private let root: HTTPReply = HTTPReply(["files": [["id": "folder", "name": "Watch", "kind": "drive#folder"]]])

    @Test func reopensEachAncestorAndCountsDescendants() async throws {
        let (client, server) = fixtureClient([access, root,
            HTTPReply(["files": [["id": "sub", "name": "Child", "kind": "folder"]], "next_page_token": "page2"]),
            HTTPReply(["files": [["id": "m1", "name": "first.mp4", "kind": "file"]]]),
            HTTPReply(["files": [["id": "m2", "name": "other.jpg", "kind": "drive#file"]]])
        ])
        let files = try await client.snapshot(route(["folder"]))
        #expect(files == ["m1", "m2"])
        let requests = await server.requests
        #expect(requests[0].param("pass_code") == "secret")
        #expect(requests[2].param("parent_id") == "folder")
        #expect(requests[3].param("page_token") == "page2")
        #expect(requests[4].param("parent_id") == "sub")
        #expect(requests.dropFirst().allSatisfy { $0.param("pass_code") == nil })
    }

    @Test func missingParentsCyclesAndTruncationCannotReplaceSnapshots() async throws {
        let (denied, _) = fixtureClient([access, root])
        await #expect(throws: PikError.unavailable) { try await denied.snapshot(route(["gone"])) }
        let (cycle, _) = fixtureClient([access, root, root])
        await #expect(throws: PikError.malformed) { try await cycle.snapshot(route(["folder"])) }
        let (partial, _) = fixtureClient([access, HTTPReply(["files": [], "truncated": true])])
        await #expect(throws: PikError.malformed) { try await partial.snapshot(route()) }
        let files = (0..<96).map { i -> JSON in ["id": JSON("F\(i)"), "name": "file", "kind": "folder"] }
        let (large, _) = fixtureClient([access, HTTPReply(["files": .array(files)])])
        await #expect(throws: PikError.oversized) { try await large.snapshot(route()) }
    }
}
