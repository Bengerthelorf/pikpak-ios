import Foundation
import Testing
@testable import PikPakKit

struct TransferGroupTests {
    private func job(_ name: String, _ phase: TransferStage, direction: TransferJob.Direction = .download) -> TransferJob {
        TransferJob(direction: direction, item: CloudItem(id: name, name: name + ".mp4"), stage: phase, total: 100)
    }

    @Test func visibleQueuePreservesDispatchOrderAndFiltersAllSections() {
        let rows = [job("New", .queued), job("One", .downloading), job("Fresh", .complete), job("Review", .failed),
                    job("OnHold", .paused), job("Two", .uploading, direction: .upload), job("Older", .queued)]
        let all = TransferGroup.sections(rows)
        #expect(all.map(\.id) == [.active, .queued, .paused, .failed, .complete])
        #expect(all.flatMap(\.jobs).map(\.item.id) == ["One", "Two", "Older", "New", "OnHold", "Review", "Fresh"])
        #expect(TransferGroup.sections(rows, query: "   on ").flatMap(\.jobs).map(\.item.id) == ["One", "OnHold"])
        #expect(TransferGroup.sections(rows, query: " XYZ ").isEmpty)
    }

    @Test func changingPhaseMovesOneRecordWithoutChangingIdentity() {
        var row = job("same", .queued)
        let id = row.id
        for state in [TransferStage.queued, .preparing, .downloading, .paused, .queued, .verifying, .finishing, .complete] {
            row.stage = state
            let groups = TransferGroup.sections([row])
            #expect(groups.count == 1)
            #expect(groups.first?.jobs.first?.id == id)
            #expect(groups.first?.jobs.first?.actionLabel == row.actionLabel)
        }
        #expect(row.actionLabel != job("other", .complete, direction: .upload).actionLabel)
    }

    @Test func progressAndSpeedExcludeInvalidValues() {
        var row = job("Movie", .downloading)
        row.bytes = 10
        row.speed = 2.5
        #expect(row.eta == "0:36")
        #expect(row.byteRate == 2)
        for speed in [0.0, -1.0, Double.infinity, .nan, .greatestFiniteMagnitude] {
            row.speed = speed
            #expect(row.byteRate == nil && row.eta == nil)
        }
        row.speed = 4.0
        row.bytes = -10
        #expect(row.fraction == 0)
        row.bytes = 250
        #expect(row.eta == nil && row.fraction == 1)
        row.stage = .paused
        #expect(row.byteRate == nil)
        row.stage = .complete
        #expect(row.fraction == 1 && row.byteRate == nil)
    }
}
