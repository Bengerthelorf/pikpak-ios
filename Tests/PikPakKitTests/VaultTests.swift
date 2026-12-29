import Foundation
import Testing
@testable import PikPakKit

actor MemoryBackup: BackupDrive {
    private(set) var items: [CloudItem] = []
    private(set) var payloads = [String: Data]()
    private var next = 0
    private var hidden = Set<String>()
    private var damage = false
    func corruptNext() { damage = true }
    func hide(_ ids: Set<String>) { hidden = ids }
    private(set) var trash: [String] = []
    private var deferred = false
    func deferRemoval() { deferred = true }
    func trashBackupFolder(_ id: String) async throws {
        trash.append(id)
        if !deferred { hidden.insert(id) }
    }

    func files(_ listing: Listing) async throws -> [CloudItem] {
        items.filter { $0.parent == listing.parent && !hidden.contains($0.id) }
    }
    func makeFolder(_ name: String, in parent: String) async throws -> CloudItem {
        next += 1
        let folder = CloudItem(id: "d\(next)", name: name, parent: parent, folder: true)
        items.append(folder)
        return folder
    }
    func read(_ file: CloudItem, limit: Int) async throws -> Data {
        guard let content = payloads[file.id], content.count <= limit else { throw PikError.damaged }
        return content
    }
    @discardableResult func putBackup(_ data: Data, name: String, parent: String) async throws -> String {
        next += 1
        let id = "f\(next)"
        let file = CloudItem(id: id, name: name, parent: parent, bytes: Int64(data.count),
                             created: Date(timeIntervalSince1970: 5000 + Double(next)))
        payloads[id] = damage ? Data([255]) : data
        damage = false
        items.append(file)
        return id
    }
}

struct VaultTests {
    private func annotation(_ note: String) throws -> JSON {
        try JSON.wrap(Annotation(note: note, modified: Date(timeIntervalSince1970: 100)))
    }

    @Test func foregroundEditsSurviveMerge() {
        let initial = SyncDocument(records: ["a": "before", "b": "before", "c": "before"])
        let current = SyncDocument(records: ["a": "edited", "b": "before", "d": "new"])
        let cloud = SyncDocument(records: ["a": "other", "b": "other", "c": "other", "e": "other"])
        let final = cloud.retainingChanges(from: initial, to: current)
        #expect(final.records == ["a": "edited", "b": "other", "d": "new", "e": "other"])
        #expect(final.deleted.contains("c"))
    }

    @Test func mergeDistinguishesStaleDeviceAndIntentionalRevival() throws {
        let original = SyncDocument(records: ["id": "one", "old": "content", "same": "base"])
        let known = try original.ledger(key: nil)
        var local = original
        local.set("change", for: "id")
        local.set("mine", for: "same")
        local.set("content", for: "new")
        var cloud = original
        cloud.set(nil, for: "old")
        cloud.set("theirs", for: "same")
        cloud.set("b", for: "another")
        let combined = try Reconciliation.merge(local: local, cloud: cloud, base: known, key: nil)
        #expect(combined.document.records == ["id": "change", "same": "theirs", "new": "content", "another": "b"])
        #expect(combined.document.deleted == ["old"])
        #expect(combined.conflicts.records == ["same": "mine"])
        let fresh = try Reconciliation.merge(local: original, cloud: combined.document, base: [:], key: nil)
        #expect(fresh.document.records["old"] == nil)
        var reinstated = combined.document
        reinstated.set("re-added", for: "old")
        let updated = try Reconciliation.merge(local: reinstated, cloud: combined.document, base: combined.ledger, key: nil)
        #expect(updated.document.records["old"] == "re-added")
        #expect(!updated.document.deleted.contains("old"))
        #expect(updated.document.overlay(combined.document).records["old"] == "re-added")
    }

    @Test func selectiveRoundTripAndNoLocalGrants() throws {
        var source = SyncContent(state: AccountState(), keys: ServiceKeys())
        source.state.library.roots = [.root, CloudItem(id: "a", name: "Shows", folder: true, thumbnail: URL(string: "https://cdn.example.com/image?auth=private"))]
        source.state.library.policies[""] = FolderPolicy(providers: [.tmdb], excluded: ["b","a"])
        let media = Metadata(provider: .tmdb, key: "series/1", title: "Lake", category: .series, series: true,
                             posters: [URL(string: "https://cdn.example.com/cover.jpg")!])
        source.state.library.metadata[media.id] = media
        source.state.library.corrections["v"] = LibraryBinding(match: media.id, episode: 1)
        source.state.library.favoriteIDs = ["library/one"]
        source.state.library.selectedSource["library/one:1.1"] = "v"
        source.state.settings.loadDanmaku = true
        source.state.settings.automaticMatches = true
        source.state.settings.privacyCover = false
        source.state.settings.quality = 720
        source.state.annotations["v"] = Annotation(note: "unread", color: .red)
        source.state.notes.skip["library/one"] = SkipRule(opening: RepeatRange(start: 3, end: 14))
        source.state.notes.record("v", title: "start", at: 5)
        source.state.notes.commentDelay["v"] = -1.5
        source.state.history.entries.append(HistoryEntry(id: "v", name: "video", seconds: 9, duration: 20))
        source.keys.tmdb = "user-api-key"
        source.keys.adultEnabled = true
        source.keys.enabledRules = ["consent"]
        source.keys.allowWidget = true
        var target = SyncContent(state: AccountState(), keys: ServiceKeys())
        for area in SyncArea.allCases {
            let document = try source.export(area)
            let raw = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
            if area != .services { #expect(!raw.contains("user-api-key")) }
            #expect(!raw.contains("auth=private"))
            try target.replace(area, with: document)
            #expect(try target.export(area) == document)
        }
        #expect(!target.state.settings.loadDanmaku)
        #expect(!target.state.settings.automaticMatches)
        #expect(target.state.settings.privacyCover)
        #expect(!target.keys.allowWidget)
        #expect(target.keys.enabledRules.isEmpty)
        #expect(!target.keys.adultEnabled)
        #expect(target.state.settings.quality == 720)
        #expect(target.state.history.entries.isEmpty)
        #expect(target.keys.tmdb == source.keys.tmdb)
        #expect(target.state.notes == source.state.notes)
    }

    @Test func encryptedRestoreAndTamperProtection() async throws {
        let disk = MemoryBackup()
        let vault = Vault(drive: disk)
        #expect(try await vault.mode() == .absent)
        let password = "custom 秘密 phrase"
        let ticket = try await vault.connect(expected: .absent, password: password)
        #expect(try await vault.mode() == .encrypted)
        try await vault.verify(ticket)
        let copy = try await vault.connect(expected: .encrypted, password: password)
        #expect(copy == ticket)
        await #expect(throws: PikError.wrongPassword) { try await vault.connect(expected: .encrypted, password: "incorrect") }
        let original = SyncDocument(records: ["id": try annotation("first confidential note")])
        let result = try await vault.sync(area: .drive, access: ticket, local: original, baseline: nil)
        let ledger = BackupLedger(signature: copy.signature, records: result.change.ledger)
        #expect(result.uploaded)
        let duplicate = try await vault.sync(area: .drive, access: copy, local: original, baseline: ledger)
        #expect(!duplicate.uploaded)
        let first = try #require(try await vault.history(access: ticket, selected: [.drive]).first)
        let newer = SyncDocument(records: ["id": try annotation("second"), "newID": try annotation("retained")])
        let changed = try await vault.sync(area: .drive, access: copy, local: newer, baseline: ledger)
        let current = BackupLedger(signature: copy.signature, records: changed.change.ledger)
        let restored = try await vault.sync(area: .drive, access: copy, local: newer, baseline: current, restoring: first)
        #expect(restored.change.document.records["id"] == original.records["id"])
        #expect(restored.change.document.records["newID"] == newer.records["newID"])
        let stored = await disk.payloads
        #expect(!stored.values.contains(where: { String(decoding: $0, as: UTF8.self).contains("confidential") }))
        let bytes = try #require(stored[first.file.id])
        let id = try #require(BackupVersion.identifier(first.file.name))
        #expect(throws: PikError.wrongPassword) { try copy.open(bytes, area: .settings, id: id) }
        #expect(throws: PikError.wrongPassword) { try copy.open(bytes, area: .drive, id: UUID()) }
        try await disk.putBackup(Data("false".utf8), name: "sync.json", parent: copy.root)
        await #expect(throws: PikError.duplicate) { try await vault.verify(copy) }
    }

    @Test func concurrentPublishesKeepBothHeadsAndConflictCopy() async throws {
        let disk = MemoryBackup()
        let vault = Vault(drive: disk)
        let access = try await vault.connect(expected: .absent, password: nil)
        let base = SyncDocument(records: ["one": try annotation("initial")])
        let initial = try await vault.sync(area: .drive, access: access, local: base, baseline: nil)
        let ledger = BackupLedger(signature: access.signature, records: initial.change.ledger)
        let alice = SyncDocument(records: ["one": try annotation("Alice"), "a": try annotation("a")])
        let bob = SyncDocument(records: ["one": try annotation("Bob"), "b": try annotation("b")])
        _ = try await vault.sync(area: .drive, access: access, local: alice, baseline: ledger)
        let first = try #require(try await vault.history(access: access, selected: [.drive]).first)
        await disk.hide([first.file.id])
        _ = try await vault.sync(area: .drive, access: access, local: bob, baseline: ledger)
        await disk.hide([])
        let both = try await vault.sync(area: .drive, access: access, local: base, baseline: ledger)
        #expect(both.change.document.records.count == 3)
        #expect(both.change.document.records["one"] == alice.records["one"])
        #expect(both.change.conflicts.records["one"] == bob.records["one"])
        let conflicts = try await vault.history(access: access, selected: [.drive]).filter(\.isConflict)
        #expect(conflicts.count == 1)
        let records = BackupLedger(signature: access.signature, records: both.change.ledger)
        let restore = try await vault.sync(area: .drive, access: access, local: both.change.document,
                                           baseline: records, restoring: conflicts.first)
        #expect(restore.change.document.records["one"] == bob.records["one"])
        #expect(restore.change.document.records.count == 3)
        await #expect(throws: PikError.denied) {
            try await vault.sync(area: .services, access: access, local: SyncDocument(), baseline: nil)
        }
    }

    @Test func failedVerificationDoesNotCommit() async throws {
        let disk = MemoryBackup()
        let vault = Vault(drive: disk)
        let access = try await vault.connect(expected: .absent, password: nil)
        let data = SyncDocument(records: ["a": try annotation("one")])
        await disk.corruptNext()
        await #expect(throws: PikError.damaged) {
            try await vault.sync(area: .drive, access: access, local: data, baseline: nil)
        }
        var target = SyncContent(state: AccountState(), keys: ServiceKeys())
        #expect(throws: PikError.malformed) { try target.replace(.settings, with: SyncDocument(records: ["loadDanmaku": true])) }
        #expect(throws: PikError.malformed) { try SyncDocument(records: ["a":"1"], deleted: ["a"]).validate() }
        #expect(throws: PikError.malformed) { try VaultHeader.decode(Data(#"{"version":1,"encrypted":false,"key":"YQ=="}"#.utf8)) }
    }
}
extension VaultTests {
    @Test func removalIsLimitedToTheConfirmedIOSBackupFolder() async throws {
        let storage = MemoryBackup()
        let archive = Vault(drive: storage)
        _ = try await storage.makeFolder(".pikpak-droid", in: "")
        _ = try await storage.makeFolder(".pikpak-ios-old", in: "")
        let user = try await storage.makeFolder("Work", in: "")
        _ = try await storage.makeFolder(".pikpak-ios", in: user.id)
        #expect(try await archive.removalReview() == nil)
        let access = try await archive.connect(expected: .absent, password: nil)
        let local = try SyncContent(state: AccountState(), keys: ServiceKeys()).export(.settings)
        _ = try await archive.sync(area: .settings, access: access, local: local, baseline: nil)
        let review = try #require(try await archive.removalReview())
        #expect(review.versions == 1)
        #expect(review.bytes ?? 0 > 0)
        #expect(!review.encrypted)
        try await archive.trash(review)
        #expect(await storage.trash == [access.root])
        #expect(try await archive.mode() == .absent)
        let remaining = try await storage.files(.folder(""))
        #expect(remaining.map(\.name) == [".pikpak-droid", ".pikpak-ios-old", "Work"])
        #expect(try await storage.files(.folder(user.id)).count == 1)
    }

    @Test func changedOrUnrecognizedContentsAbortRemoval() async throws {
        let drive = MemoryBackup()
        let vault = Vault(drive: drive)
        let ticket = try await vault.connect(expected: .absent, password: nil)
        let first = try #require(try await vault.removalReview())
        let local = try SyncContent(state: AccountState(), keys: ServiceKeys()).export(.settings)
        _ = try await vault.sync(area: .settings, access: ticket, local: local, baseline: nil)
        await #expect(throws: PikError.stale) { try await vault.trash(first) }
        let updated = try #require(try await vault.removalReview())
        let folder = try #require(try await drive.files(.folder(ticket.root)).first { $0.name == "settings" })
        try await drive.putBackup(Data([1]), name: "notes.txt", parent: folder.id)
        await #expect(throws: PikError.unsafeFile) { try await vault.trash(updated) }
        #expect(await drive.trash.isEmpty)
    }

    @Test func lostAuthorizationAndServerDelayNeverReportSuccess() async throws {
        let drive = MemoryBackup()
        let vault = Vault(drive: drive)
        let ticket = try await vault.connect(expected: .absent, password: "temporary vault password")
        let plan = try #require(try await vault.removalReview())
        #expect(plan.encrypted && plan.versions == 0)
        await #expect(throws: PikError.ownerChanged) {
            try await vault.trash(plan) { throw PikError.ownerChanged }
        }
        #expect(await drive.trash.isEmpty)
        await drive.deferRemoval()
        await #expect(throws: PikError.pending) { try await vault.trash(plan) }
        #expect(await drive.trash == [ticket.root])
        try await vault.verify(ticket)
    }

    @Test func sameNameFileAndNonVaultFolderAreNotRemovalCandidates() async throws {
        let store = MemoryBackup()
        let vault = Vault(drive: store)
        let folder = try await store.makeFolder(".pikpak-ios", in: "")
        await #expect(throws: PikError.unsafeFile) { try await vault.removalReview() }
        await store.hide([folder.id])
        try await store.putBackup(Data(), name: ".pikpak-ios", parent: "")
        await #expect(throws: PikError.malformed) { try await vault.removalReview() }
        #expect(await store.trash.isEmpty)
    }
}
