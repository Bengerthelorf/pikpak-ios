import Foundation
import Testing
@testable import PikPakKit

struct ActivityTests {
    @Test func activityAndDuplicates() throws {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let day = time.addingTimeInterval(-86400)
        let folder = CloudItem(id: "dir", name: "dir", folder: true)
        let rows = [folder, CloudItem(id: "a", name: "clip.mov", parent: "dir", bytes: 100, created: day, hash: "A"),
                    CloudItem(id: "b", name: "version.mov", bytes: 100, created: time, hash: "A"),
                    CloudItem(id: "c", name: "photo.jpg", bytes: 80, created: time, hash: "B"),
                    CloudItem(id: "d", name: "another.jpg", bytes: 80, created: nil, hash: nil)]
        let index = try DriveIndex(IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }),
                                              cursor: nil, fullSync: time, lastSync: time))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.gmt
        let stats = DriveStatistics(index: index, now: time, calendar: calendar)
        #expect(stats.days.count == 182)
        #expect(stats.days.last?.count == 2)
        #expect(stats.maxCount == 2)
        #expect(stats.usage.first?.kind == .video)
        #expect(stats.folders == 1 && stats.count == 4 && stats.bytes == 360)
        #expect(index.duplicates(in: "").map { $0.map(\.id) } == [["a","b"]])
    }

    @Test func localDayAndWeekSelectionSurviveDaylightSavingTime() throws {
        for date in [(2026, 3, 10), (2026, 11, 4)] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
            let now = try #require(calendar.date(from: DateComponents(year: date.0, month: date.1, day: date.2, hour: 16)))
            let rows: [CloudItem] = try (0...9).map { offset in
                let created = try #require(calendar.date(byAdding: .day, value: -offset, to: now))
                return CloudItem(id: "file" + String(offset), name: "Clip.mp4", bytes: 7, created: created)
            }
            let snapshot = IndexSnapshot(rows: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }),
                                         cursor: nil, fullSync: now, lastSync: now)
            let stats = DriveStatistics(index: try DriveIndex(snapshot), now: now, calendar: calendar)
            let today = try #require(stats.activityDay(on: nil, calendar: calendar))
            #expect(stats.weekTotal(through: today) == 7)
            #expect(stats.activityDay(week: 25, row: 6)?.date == today.date)
            for (i, day) in stats.days.enumerated() {
                #expect(stats.activityDay(week: i / 7, row: i % 7)?.id == day.id)
                #expect(stats.activityDay(on: day.date.addingTimeInterval(18 * 3600), calendar: calendar)?.id == day.id)
                if i < 6 { #expect(stats.weekTotal(through: day) == nil) }
            }
            let earlier = try #require(stats.activityDay(on: rows[8].created, calendar: calendar))
            #expect(earlier.count == 1 && stats.weekTotal(through: earlier) == 2)
            #expect(stats.activityDay(week: -1, row: 6) == nil)
            #expect(stats.activityDay(week: Int.max, row: 0) == nil)
            #expect(stats.activityDay(week: 12, row: 7) == nil)
            #expect(stats.activityDay(week: 26, row: 0) == nil)
        }
    }
}
