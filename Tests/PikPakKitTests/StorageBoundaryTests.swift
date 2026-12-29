import Foundation
import Testing
@testable import PikPakKit

/// App-only codecs must remain compatible when the in-memory preview
/// drops the serialization code. Check both raw values and complete records.
struct StorageBoundaryTests {
    private let time = Date(timeIntervalSinceReferenceDate: 123_456)

    @Test func transferQueueStillReadsPersistedFileAndStageNames() throws {
        let file = CloudItem(id: "ep", name: "Episode.mp4", parent: "season", bytes: 900)
        let job = TransferJob(direction: .download, item: file, folderPath: ["Show", "Season 1"],
                              created: time, stage: .paused, bytes: 500, total: 900)
        let data = try JSONEncoder().encode(job)
        let json = try JSON(data: data)
        #expect(json["stage"].text == "paused")
        #expect(json["direction"].text == "download")
        #expect(json["item"]["id"].text == file.id)
        #expect(try JSONDecoder().decode(TransferJob.self, from: data) == job)
        #expect(try JSONDecoder().decode(CaptionLanguage.self, from: Data(#""Traditional""#.utf8)) == .traditional)
    }

    @Test func sessionPlaybackPreferencesAndSyncSelectionSurviveRelaunch() throws {
        var state = AccountState()
        state.settings.appearance = .dark
        state.settings.captions.language = .traditional
        state.settings.browsing.quotas = [.storage, .daily]
        state.library.selectedSeasons["show"] = 2
        state.library.selectedSource["show:2.1"] = "video"
        state.history.entries = [HistoryEntry(id: "video", name: "S02E01.mp4", seconds: 720, duration: 2800,
                                              updated: time)]
        state.queue = [CloudItem(id: "next", name: "S02E02.mp4")]
        let data = try JSONEncoder().encode(state)
        let json = try JSON(data: data)
        #expect(json["settings"]["appearance"].text == "dark")
        #expect(json["settings"]["captionOptions"]["language"].text == "Traditional")
        #expect(json["settings"]["browseOptions"]["quotas"].list.map(\.text) == ["Storage", "DownloadDaily"])
        #expect(try JSONDecoder().decode(AccountState.self, from: data) == state)
        let sync = SyncConfiguration(selected: [.settings, .library, .playback], automatic: true, lastSync: time)
        #expect(try JSONDecoder().decode(SyncConfiguration.self, from: JSONEncoder().encode(sync)) == sync)
    }

    @Test func serviceAndSampleResourcesExposeTheSameState() throws {
        var demo = SampleCloud()
        let preview = try demo.preview(SampleCloud.resource)
        let real = try ResourceListing(["resources": [["name": "Sunrise.mov", "file_size": 125600000]]])
        #expect(real.rows.map(\.path) == preview.rows.map(\.path))
        #expect(real.rows.map(\.bytes) == preview.rows.map(\.bytes))
        try demo.enqueue([SampleCloud.resource], name: "", parent: "", existing: [])
        for progress in 0...10 {
            let item = try #require(demo.tasks.first)
            let phase = progress == 10 ? "PHASE_TYPE_COMPLETE" : "PHASE_TYPE_RUNNING"
            let response = try CloudTask(["id": JSON(item.id), "file_id": JSON(item.id),
                                         "name": "Sunrise.mov", "progress": .int(Int64(progress * 10)),
                                         "file_size": 125600000, "phase": JSON(phase)])
            #expect(item.fileID == response.fileID && item.name == response.name && item.size == response.size)
            #expect(item.progress == response.progress && item.running == response.running)
            #expect(item.complete == response.complete && item.state == response.state)
            _ = demo.advance()
        }
    }
}
