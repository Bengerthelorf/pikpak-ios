import Foundation

struct DriveStatistics: Sendable {
    struct Usage: Sendable, Identifiable {
        let kind: FileKind
        var count = 0
        var bytes: Int64 = 0
        var id: FileKind { kind }
    }
    struct Day: Sendable, Identifiable {
        let date: Date
        let count: Int
        var id: Date { date }
    }
    var usage: [Usage]
    var largest: [CloudItem]
    var days: [Day]
    var folders: Int
    var count: Int
    var bytes: Int64
    var maxCount: Int

    init(index: DriveIndex, now: Date = .now, calendar: Calendar = .current) {
        var amounts = [FileKind: Usage]()
        var recent = [Int64: Int]()
        var files = [CloudItem]()
        #if arch(wasm32)
        // Calendar day arithmetic is a subset in the preview. Integer UTC
        // day ordinals avoid using fractional Date values as lookup keys.
        func key(_ value: Date) -> Int64 { Int64((value.timeIntervalSince1970 / 86400).rounded(.down)) }
        let today = now
        #else
        func key(_ value: Date) -> Int64 { Int64(calendar.startOfDay(for: value).timeIntervalSince1970) }
        let today = calendar.startOfDay(for: now)
        #endif
        // Index totals have already checked the sum for overflow.
        let total = index.totals[""] ?? FolderTotal()
        folders = total.folders
        count = total.files
        bytes = total.bytes
        for file in index.snapshot.rows.values where !file.folder {
            if let date = file.created { recent[key(date), default: 0] += 1 }
            let kind = file.kind
            var value = amounts[kind] ?? Usage(kind: kind)
            value.count += 1
            value.bytes += file.bytes ?? 0
            amounts[kind] = value
            if (file.bytes ?? 0) > 0 { files.append(file) }
        }
        usage = amounts.values.sorted { ($0.bytes, $0.kind.rawValue) > ($1.bytes, $1.kind.rawValue) }
        largest = Array(files.sorted { ($0.bytes ?? 0, $0.id) > ($1.bytes ?? 0, $1.id) }.prefix(40))
        days = (-181...0).compactMap { offset in
            #if arch(wasm32)
            let date = today.addingTimeInterval(Double(offset) * 86400)
            #else
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            #endif
            return Day(date: date, count: recent[key(date)] ?? 0)
        }
        maxCount = days.map(\.count).max() ?? 0
    }
}

#if !arch(wasm32)
extension DriveStatistics {
    /// Day positions use the same local calendar as the index. Crossing daylight
    /// saving time can produce a day of 23 or 25 hours.
    func activityDay(on date: Date?, calendar: Calendar = .current) -> Day? {
        guard let date else { return days.last }
        return days.first(where: { calendar.isDate($0.date, inSameDayAs: date) }) ?? days.last
    }

    func activityDay(week: Int, row: Int) -> Day? {
        guard (0..<7).contains(row), (0..<((days.count + 6) / 7)).contains(week) else { return nil }
        let index = week * 7 + row
        return days.indices.contains(index) ? days[index] : nil
    }

    /// At the start of the visible window a complete seven-day count cannot
    /// be computed from this activity index.
    func weekTotal(through day: Day) -> Int? {
        guard let end = days.firstIndex(where: { $0.id == day.id }), end >= 6 else { return nil }
        return days[(end - 6)...end].reduce(0) { $0 + $1.count }
    }
}
#endif
