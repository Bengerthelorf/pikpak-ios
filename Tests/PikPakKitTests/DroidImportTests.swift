import Foundation
import Testing
@testable import PikPakKit

struct DroidImportTests {
    private let local = SyncContent(state: AccountState(), keys: ServiceKeys())

    // Independent v1 fixture. Computed with Python hashlib, hmac and cryptography's AESGCM.
    // The sync password is synthetic. These bytes do not come from an account.
    @Test func importEncryptedAndroidFolderReadOnly() async throws {
        let rootHeader = #"{"version":1,"salt":"AAECAwQFBgcICQoLDA0ODw==","key":"AAECAwQFBgcICQoLLWNoWtojMyGxYZaYQbZzcIkoSCszK7tBb7l7UHDJIpnAjtEEbrmRDhIDPLb5jJ05"}"#
        let file = #"{"version":1,"ciphertext":"DA0ODxAREhMUFRYXcGdFa1GIn5rzIt3a3Ib9SIYZknGMYaBsSg2daYEQ9So5wprrCatpoV9XR4Uj1lpfqb38lxbOhWncPmbS/HeVfVENLr6WWuLnoaiTl+kEdEEmdkh3LgSZ5pJgGBPzzcbzgcQgEAT0"}"#
        let storage = MemoryBackup()
        let archive = DroidArchive(drive: storage)
        #expect(try await archive.mode() == .absent)
        let root = try await storage.makeFolder(".pikpak-droid", in: "")
        let drive = try await storage.makeFolder("drive", in: root.id)
        try await storage.putBackup(Data(rootHeader.utf8), name: "sync.json", parent: root.id)
        try await storage.putBackup(Data(file.utf8), name: "file-annotations.json", parent: drive.id)
        let before = await storage.payloads
        #expect(try await archive.mode() == .encrypted)
        await #expect(throws: (any Error).self) {
            try await archive.pull(expected: .encrypted, password: "test", selected: [.drive])
        }
        let info = try await archive.pull(expected: .encrypted, password: "清晨·测试-2026", selected: [.drive])
        let preview = try info.plan(for: local, chosen: [.drive], index: nil, known: [])
        #expect(preview.count == 1)
        let result = try preview.applying(to: local)
        #expect(result.state.annotations["A"]?.note == "下次再读")
        #expect(result.state.annotations["A"]?.color == .red)
        #expect(await storage.payloads == before)
        #expect(await storage.items.count == 4)
        #expect(try info.plan(for: result, chosen: [.drive], index: nil, known: []).count == 0)
        var edited = local
        edited.state.annotations["A"] = Annotation(note: "now")
        #expect(throws: PikError.stale) { try preview.applying(to: edited) }
    }

    @Test func playbackRequiresMatchingFileIdentityAndKeepsOthers() throws {
        let file = CloudItem(id: "A", name: "Sunset S01E04.mp4", parent: "")
        let other = CloudItem(id: "B", name: "Sunset S01E04.mp4", parent: "")
        let hash = DroidData.key(["sunset", "", "directory:"])
        let series = DroidData.key(["season", "dandanplay", hash, "1"])
        let data = DroidData(groups: [
            "playback/marks": [
                "D6iO9lwYZMR5TL1GynouEBYi_YUHsbN2HkbBzEERbJw": ["points": [500, 76500], "a": 1250, "b": 15250],
                DroidData.key(["cloud:Z"]): ["points": [1111]]
            ],
            "playback/danmaku-offsets": ["4L4h-eOHQEY4hS48XFnnktME9emwrDv5JCgdH2j6GEY": ["milliseconds": -1250]],
            "playback/danmaku-seasons": [series: ["episodes": ["Episode:4": 20004]]],
            "playback/skips": [hash: ["intro": ["start": 3200, "end": 76200]]]
        ])
        let index = try DriveIndex(IndexSnapshot(rows: ["A": file, "B": other], fullSync: .now, lastSync: .now))
        let candidate = try data.plan(for: local, chosen: [.playback], index: index, known: [])
        #expect(candidate.skipped == 1)
        var newer = local
        newer.state.notes.commentDelay["B"] = 0.5
        let imported = try candidate.applying(to: newer)
        let notes = imported.state.notes
        #expect(notes.bookmarks["A"]?.map(\.seconds) == [0.5, 76.5])
        #expect(notes.bookmarks["B"] == nil)
        #expect(notes.loops["A"] == RepeatRange(start: 1.25, end: 15.25))
        #expect(notes.commentDelay["A"] == -1.25)
        #expect(notes.commentDelay["B"] == 0.5)
        #expect(notes.commentEpisodes["A"] == "20004")
        #expect(notes.skip.values.contains { $0.opening == RepeatRange(start: 3.2, end: 76.2) })
        #expect(try data.plan(for: imported, chosen: [.playback], index: index, known: []).count == 0)
    }

    @Test func plainOnlyReadsSelectedAreasAndRejectsUnfinishedWrites() async throws {
        let storage = MemoryBackup()
        let archive = DroidArchive(drive: storage)
        let root = try await storage.makeFolder(".pikpak-droid", in: "")
        let connections = try await storage.makeFolder("connections", in: root.id)
        let settings = try await storage.makeFolder("settings", in: root.id)
        let drive = try await storage.makeFolder("drive", in: root.id)
        let appearance = #"{"schemaVersion":1,"records":{"theme":{"value":"Dark"}},"deleted":[]}"#
        try await storage.putBackup(Data(appearance.utf8), name: "appearance.json", parent: settings.id)
        try await storage.putBackup(Data(), name: "services.json", parent: connections.id)
        try await storage.putBackup(Data(), name: ".pending--file-annotations--1--2--3.json", parent: drive.id)
        #expect(try await archive.mode() == .plain)
        let info = try await archive.pull(expected: .plain, password: nil, selected: [.settings])
        #expect(info.groups.keys.sorted() == ["settings/appearance"])
        let plan = try info.plan(for: local, chosen: [.settings], index: nil, known: [])
        #expect(try plan.applying(to: local).state.settings.appearance == .dark)
        await #expect(throws: PikError.stale) {
            try await archive.pull(expected: .plain, password: nil, selected: [.drive])
        }
    }
}
extension DroidImportTests {
    @Test func localAndRemoteMetadataChoicesRemainSeparate() throws {
        let files = ["A","B","C","D"].map { CloudItem(id: $0, name: $0 + ".mp4", parent: "root1") }
        let selections: [String: JSON] = [
            DroidData.key(["A"]): ["local": true, "provider": "Go_JavBus", "id": "234", "number": "XYZ-234"],
            DroidData.key(["B"]): ["local": true, "provider": "JavBus", "id": "234", "number": "XYZ-234"],
            DroidData.key(["C"]): ["local": false, "provider": "JavBus", "id": "234", "number": "XYZ-234"],
            DroidData.key(["D"]): ["local": true, "provider": "custom", "id": "new3", "number": "CODE-34"],
        ]
        let data = DroidData(groups: [
            "media-library/metatube-matches": selections,
            "media-library/roots": ["folder:root1": ["name": "One", "metadata": ["order": "MetaTubeOnly"]]],
            "settings/providers": ["remote": ["value": false], "adult": ["value": true]],
            "settings/danmaku": ["scrolling": ["value": false], "top": ["value": true], "bottom": ["value": false],
                                 "auto_library_danmaku": ["value": true]]
        ])
        let plan = try data.plan(for: local, chosen: [.library, .settings], index: nil, known: files)
        let result = try plan.applying(to: local)
        let library = result.state.library
        #expect(library.corrections["A"]?.match == "embedded/JavBus/234")
        #expect(library.corrections["B"]?.match == "rules/javbus/234")
        #expect(library.corrections["C"]?.match == "metaTube/JavBus/234")
        #expect(library.corrections["D"]?.match == "rules/custom/new3")
        #expect(library.policies["root1"]?.providers == [.embedded, .rules])
        #expect(library.policies["root1"]?.category == .restricted)
        #expect(!result.keys.adultEnabled && result.keys.enabledRules.isEmpty)
        #expect(result.state.settings.visibility == CommentVisibility(scrolling: false, top: true, bottom: false))
        #expect(!result.state.settings.loadDanmaku)
        #expect(try data.plan(for: result, chosen: [.settings, .library], index: nil, known: files).count == 0)
    }
}
extension DroidImportTests {
    @Test func deviceChoicesAreReviewedSeparatelyAndNeverAppliedAsPermissions() throws {
        let source = DroidData(groups: [
            "settings/device": [
                "lock":["enabled":false], "documents":["enabled":true],
                "backup":["enabled":true,"source":"Camera","target":"private-target-id","name":"Pictures"],
                "sync":["enabled":true,"scope":["connections","media-library","unknown","drive"]]
            ],
            "settings/schedule":[
                "start":["value":1380],"end":["value":120],"charging":["value":true],"wifi":["value":true]
            ],
            "settings/language":["language":["value":"zh-Hant,en-US"]],
            "settings/providers":["adult":["value":true]],
            "settings/danmaku":["auto_library_danmaku":["value":true]],
            "settings/cache":["preview_cache":["value":true], "preview_cache_max_mib":["value":512]],
            "settings/library":["library_nsfw_in_watching":["value":true]]
        ])
        let original = SyncContent(state: AccountState(), keys: ServiceKeys())
        let plan = try source.plan(for: original, chosen: [.settings], index: nil, known: [])
        #expect(plan.count == 0)
        #expect(plan.deviceReview.map(\.kind) == [.lock,.documents,.backup,.sync,.language,.previews,.comments,.sources,.hidden])
        let backup = try #require(plan.deviceReview.first(where: { $0.kind == .backup }))
        #expect(backup.details.contains("Camera → Pictures"))
        #expect(backup.details.contains("23:00 – 02:00"))
        #expect(!backup.details.joined().contains("private-target-id"))
        let sync = try #require(plan.deviceReview.first(where: { $0.kind == .sync }))
        #expect(sync.details == [SyncArea.drive.title, SyncArea.library.title, SyncArea.services.title])
        #expect(try plan.applying(to: original) == original)
        let unrelated = try source.plan(for: original, chosen: [.library], index: nil, known: [])
        #expect(unrelated.deviceReview.isEmpty)
    }

    @Test func malformedDeviceHintsAreNotPresentedAsGrants() {
        let source = DroidData(groups: [
            "settings/device":[
                "lock":["enabled":"true"],
                "backup":["enabled":false,"source":"file:///device/key","name":"target"]
            ],
            "settings/language":["language":["value":"en\nTest"]],
            "settings/schedule":["start":["value":1500],"end":["value":4]]
        ])
        #expect(source.deviceReview == [DroidDeviceReview(kind: .backup, enabled: false)])
    }
}
