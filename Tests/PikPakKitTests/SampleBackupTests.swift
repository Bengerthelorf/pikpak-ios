import Testing
@testable import PikPakKit

struct SampleBackupTests {
    @Test func backupOnlyRecordsOptedInSections() {
        var source = AccountState()
        source.settings.quality = 720
        source.annotations["trip"] = Annotation(note: "saved")
        source.library.selectedSeasons = ["north": 2]
        source.notes.commentDelay["pine"] = 1.5
        var store = SampleBackup()
        store.record(source, selecting: [.drive, .settings, .services])
        #expect(store.stored == [.drive, .settings])
        source.settings.quality = 2160
        store.record(source, selecting: [.library, .playback, .sources])
        #expect(store.stored == Set(SampleBackup.supported))
        var fresh = AccountState()
        fresh.settings.quality = 480
        fresh.annotations["fresh"] = Annotation(note: "unsaved")
        let settings = store.restoring([.settings, .library], over: fresh)
        #expect(settings.settings.quality == 720)
        #expect(settings.library.selectedSeasons["north"] == 2)
        #expect(settings.notes.commentDelay.isEmpty)
        #expect(settings.annotations == fresh.annotations)
        let other = store.restoring([.drive, .playback], over: fresh)
        #expect(other.settings.quality == 480 && other.library.selectedSeasons.isEmpty)
        #expect(other.annotations == source.annotations)
        #expect(other.notes == source.notes)
    }

    @Test func restoringEmptyBackupIsANoOpAndPersonalStateStaysOnDevice() {
        var store = SampleBackup()
        var value = AccountState()
        value.settings.appearance = .dark
        value.queue = [CloudItem(id: "movie", name: "Film.mp4")]
        value.history.entries = [HistoryEntry(id: "movie", name: "Film.mp4", seconds: 3, duration: 66)]
        let all = Set(SyncArea.allCases)
        #expect(store.restoring(all, over: value) == value)
        store.record(value, selecting: all)
        let restored = store.restoring(all, over: AccountState())
        #expect(restored.history.entries.isEmpty && restored.queue.isEmpty)
        #expect(restored.settings.appearance == .dark)
    }

    @Test func sampleThrottleCannotSpeedUpASmallFileOrOverflow() {
        let size: Int64 = 1_000_000_000
        #expect(SampleCloud.downloadStep(total: size, bytesPerSecond: 0) == size / 6)
        #expect(SampleCloud.downloadStep(total: size, bytesPerSecond: 1 << 20) <= Int64(0.78 * 1_048_576))
        #expect(SampleCloud.downloadStep(total: 3, bytesPerSecond: 10 << 20) == 1)
        #expect(SampleCloud.downloadStep(total: 0, bytesPerSecond: Int.max) == 1)
    }
}
