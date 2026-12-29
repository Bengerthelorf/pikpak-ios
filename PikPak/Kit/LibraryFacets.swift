import Foundation

enum LibraryOrder: String, Identifiable, CaseIterable, Sendable {
    case standard = "default", title, year, added, rating, actor, tag
    var id: Self { self }
    var label: String {
        switch self {
        case .standard: L("默认排序")
        case .title: L("片名")
        case .year: L("上映年份")
        case .added: L("添加时间")
        case .rating: L("评分")
        case .actor: L("演员")
        case .tag: L("类型")
        }
    }
    var initialDescending: Bool { self == .year || self == .added || self == .rating }

    private func compare<Value: Comparable>(_ first: Value?, _ second: Value?, reversed: Bool) -> ComparisonResult {
        switch (first, second) {
        case (.none, .some): return .orderedDescending
        case (.some, .none): return .orderedAscending
        case (let a?, let b?) where a != b: return (a < b) != reversed ? .orderedAscending : .orderedDescending
        default: return .orderedSame
        }
    }

    private struct Entry {
        let work: Work
        let text: String?
        let added: Date?
    }

    /// Compute dates and primary credits only once per title. Missing
    /// metadata always sorts last, with a stable title tie-breaker.
    func sorted(_ works: [Work], descending: Bool) -> [Work] {
        guard self != .standard else { return descending ? Array(works.reversed()) : works }
        let keys = works.map { work -> Entry in
            var text: String?
            if self == .actor { text = work.metadata?.cast.first?.name.trimmed.nonempty }
            if self == .tag {
                text = work.genres.compactMap { $0.trimmed.nonempty }
                    .min { $0.localizedStandardCompare($1) == .orderedAscending }
            }
            return Entry(work: work, text: text, added: self == .added ? work.dateAdded : nil)
        }
        return keys.sorted { lhs, rhs in
            let a = lhs.work
            let b = rhs.work
            let result: ComparisonResult
            switch self {
            case .title, .standard: result = .orderedSame
            case .year: result = compare(a.year, b.year, reversed: descending)
            case .added: result = compare(lhs.added, rhs.added, reversed: descending)
            case .rating:
                let left = a.metadata?.rating.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let right = b.metadata?.rating.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                result = compare(left, right, reversed: descending)
            case .actor, .tag:
                if let left = lhs.text, let right = rhs.text {
                    result = descending ? right.localizedStandardCompare(left) : left.localizedStandardCompare(right)
                } else { result = compare(lhs.text, rhs.text, reversed: descending) }
            }
            if result != .orderedSame { return result == .orderedAscending }
            let titles = a.title.localizedStandardCompare(b.title)
            if titles == .orderedSame { return a.id < b.id }
            return titles == (self == .title && descending ? .orderedDescending : .orderedAscending)
        }.map(\.work)
    }
}

private extension Work {
    var dateAdded: Date? { parts.compactMap { $0.file.created ?? $0.file.modified }.max() }
}

enum LibraryGrouping: String, Identifiable, CaseIterable, Sendable {
    case none, year, added, actor, tag
    var id: Self { self }
    var title: String {
        switch self {
        case .none: L("不分组")
        case .year: L("上映年份")
        case .added: L("添加月份")
        case .actor: L("演员")
        case .tag: L("类型")
        }
    }

    func sections(_ works: [Work], calendar: Calendar = .current, includeRestricted: Bool = false) -> [LibrarySection] {
        guard self != .none else { return [LibrarySection(id: 0, title: nil, works: works)] }
        var groups = [String: [Work]]()
        var labels = [String: String]()
        var other = [Work]()
        for work in works {
            let names: [String]
            switch self {
            case .year: names = work.year.map { [String($0)] } ?? []
            case .added:
                if let day = work.dateAdded {
                    let parts = calendar.dateComponents([.year, .month], from: day)
                    if let year = parts.year, let month = parts.month {
                        let label = String(year) + "-" + (month < 10 ? "0" : "") + String(month)
                        names = [label]
                    } else { names = [] }
                } else { names = [] }
            case .actor: names = work.category == .restricted && !includeRestricted ? [] : work.metadata?.cast.map(\.name) ?? []
            case .tag: names = work.category == .restricted && !includeRestricted ? [] : work.genres
            case .none: names = []
            }
            var seen = Set<String>()
            for name in names {
                let key = LibraryFacets.key(name)
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                groups[key, default: []].append(work)
                if labels[key] == nil { labels[key] = name.trimmed }
            }
            if seen.isEmpty { other.append(work) }
        }
        let reverse = self == .year || self == .added
        let ordered = groups.keys.sorted {
            let result = $0.localizedStandardCompare($1)
            if result == .orderedSame { return $0 < $1 }
            return result == (reverse ? .orderedDescending : .orderedAscending)
        }
        var sections = ordered.enumerated().map { index, key in
            LibrarySection(id: index, title: labels[key], works: groups[key] ?? [])
        }
        if !other.isEmpty { sections.append(LibrarySection(id: sections.count, title: L("未标注"), works: other)) }
        return sections
    }
}

/// Selections stay in memory. They never enter a backup or another account.
struct LibraryFacets: Equatable, Sendable {
    var actor: String?
    var tags = Set<String>()
    var requireAll = false
    var active: Bool { actor != nil || !tags.isEmpty }

    static func key(_ name: String) -> String {
        name.trimmed.precomposedStringWithCanonicalMapping.lowercased()
    }

    func matches(_ work: Work, includeRestricted: Bool = false) -> Bool {
        if work.category == .restricted && !includeRestricted && active { return false }
        if let actor, work.metadata?.cast.contains(where: { Self.key($0.name) == actor }) != true { return false }
        guard !tags.isEmpty else { return true }
        let keys = Set(work.genres.map(Self.key))
        return requireAll ? tags.isSubset(of: keys) : !keys.isDisjoint(with: tags)
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        var count: Int
        var portrait: URL?
    }

    static func options(_ works: [Work], people: Bool, includeRestricted: Bool = false) -> [Entry] {
        var entries = [String: Entry]()
        for work in works where work.category != .restricted || includeRestricted {
            var seen = Set<String>()
            func note(_ name: String, portrait: URL?) {
                let key = Self.key(name)
                guard !key.isEmpty, seen.insert(key).inserted else { return }
                var entry = entries[key] ?? Entry(id: key, title: name.trimmed, count: 0)
                entry.count += 1
                entry.portrait = entry.portrait ?? portrait
                entries[key] = entry
            }
            if people {
                for person in work.metadata?.cast ?? [] { note(person.name, portrait: person.portrait) }
            } else {
                for genre in work.genres { note(genre, portrait: nil) }
            }
        }
        return entries.values.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            let rank = $0.title.localizedStandardCompare($1.title)
            return rank == .orderedSame ? $0.id < $1.id : rank == .orderedAscending
        }
    }
}
extension AppPreferences {
    var browseOrder: LibraryOrder {
        get { LibraryOrder(rawValue: librarySort) ?? .standard }
        set {
            librarySort = newValue.rawValue
            browsing.libraryDescending = nil
        }
    }
    var orderDescending: Bool {
        get { browsing.libraryDescending ?? browseOrder.initialDescending }
        set { browsing.libraryDescending = newValue }
    }
    var libraryGrouping: LibraryGrouping {
        get { browsing.groupBy.flatMap(LibraryGrouping.init(rawValue:)) ?? .none }
        set { browsing.groupBy = newValue == .none ? nil : newValue.rawValue }
    }
}

#if !arch(wasm32)
extension LibraryOrder: Codable {}
extension LibraryGrouping: Codable {}
#endif
