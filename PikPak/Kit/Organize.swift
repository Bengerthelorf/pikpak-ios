import Foundation

enum FileOrder: String, CaseIterable, Identifiable, Sendable {
    case name, modified, created, size, kind
    var id: Self { self }
    var title: String {
        switch self {
        case .name: L("名称")
        case .modified: L("修改日期")
        case .created: L("创建日期")
        case .size: L("大小")
        case .kind: L("种类")
        }
    }

    func sorted(_ items: [CloudItem], descending: Bool, foldersFirst: Bool = true, index: DriveIndex? = nil) -> [CloudItem] {
        // No throwing check in synchronous callers.
        sort(items, descending: descending, foldersFirst: foldersFirst, index: index, check: {})
    }

    #if !arch(wasm32)
    func sortedCancellable(_ items: [CloudItem], descending: Bool = false, foldersFirst: Bool = true, index: DriveIndex? = nil) throws -> [CloudItem] {
        try sort(items, descending: descending, foldersFirst: foldersFirst, index: index, check: Task.checkCancellation)
    }
    #endif

    private func sort(_ items: [CloudItem], descending: Bool, foldersFirst: Bool, index: DriveIndex?, check: () throws -> Void) rethrows -> [CloudItem] {
        func before(_ a: CloudItem, _ b: CloudItem) -> Bool {
            switch self {
            case .modified, .created:
                let aDate = self == .modified ? index?.totals[a.id]?.latest ?? a.modified : a.created
                let bDate = self == .modified ? index?.totals[b.id]?.latest ?? b.modified : b.created
                if aDate != bDate { return (aDate ?? .distantPast) < (bDate ?? .distantPast) }
            case .size:
                let x = a.folder ? index?.totals[a.id]?.bytes : a.bytes
                let y = b.folder ? index?.totals[b.id]?.bytes : b.bytes
                if x != y { return (x ?? -1) < (y ?? -1) }
            case .kind:
                if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
            case .name: break
            }
            #if arch(wasm32)
            return a.name == b.name ? a.id < b.id : a.name < b.name
            #else
            let comparison = a.name.localizedStandardCompare(b.name)
            return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
            #endif
        }
        var comparisons = 0
        return try items.sorted { a, b in
            comparisons &+= 1
            if comparisons & 255 == 0 { try check() }
            if foldersFirst && a.folder != b.folder { return a.folder }
            return descending ? before(b, a) : before(a, b)
        }
    }
}

enum FileGrouping: String, CaseIterable, Identifiable, Sendable {
    case none, kind, size, date
    var id: Self { self }
    var title: String {
        switch self {
        case .none: L("不分组")
        case .kind: L("种类")
        case .size: L("大小")
        case .date: L("日期")
        }
    }
    func sections(_ files: [CloudItem], index: DriveIndex?) -> (keys: [String], items: [String: [CloudItem]]) {
        if self == .none { return ([""], ["": files]) }
        var keys: [String] = []
        var items: [String: [CloudItem]] = [:]
        for file in files {
            let key = group(file, index: index)
            if items[key] == nil { keys.append(key) }
            items[key, default: []].append(file)
        }
        return (keys, items)
    }
    func group(_ file: CloudItem, index: DriveIndex?) -> String {
        switch self {
        case .none: return ""
        case .kind: return file.kind.title
        case .size:
            guard let size = file.folder ? index?.totals[file.id]?.bytes : file.bytes else { return L("未知大小") }
            switch size {
            case ..<1_000_000: return "< 1 MB"
            case ..<100_000_000: return "1 – 100 MB"
            case ..<1_000_000_000: return "100 MB – 1 GB"
            default: return "≥ 1 GB"
            }
        case .date:
            guard let date = file.modified else { return L("未知日期") }
            if Calendar.current.isDateInToday(date) { return L("今天") }
            if Calendar.current.isDateInYesterday(date) { return L("昨天") }
            return date.formatted(.dateTime.year().month(.wide))
        }
    }
}

struct RenamePlan: Sendable {
    enum Rule: String, CaseIterable, Identifiable, Sendable {
        case replace, expression, affix, sequence
        var id: Self { self }
        var title: String {
            switch self {
            case .replace: L("替换文本")
            case .expression: L("正则表达式")
            case .affix: L("添加文本")
            case .sequence: L("名称与序号")
            }
        }
    }
    struct Change: Identifiable, Equatable, Sendable {
        let id: String
        let before: String
        let after: String
    }
    let changes: [Change]
    let steps: [Change]
    let parent: String

    init(files: [CloudItem], listing: [CloudItem], rule: Rule, first: String, second: String,
         protectExtension: Bool = true) throws {
        guard let parent = files.first?.parent, files.allSatisfy({ $0.parent == parent }),
              Set(files.map(\.id)).count == files.count else { throw PikError.invalidInput }
        self.parent = parent
        let ids = Set(files.map(\.id))
        let current = listing.filter { $0.parent == parent }
        guard Set(current.filter { ids.contains($0.id) }.map(\.id)) == ids else { throw PikError.stale }
        func key(_ value: String) -> String { value.precomposedStringWithCanonicalMapping.lowercased() }
        let existing = Set(current.map { key($0.name) })
        var finalNames = Set(current.filter { !ids.contains($0.id) }.map { key($0.name) })
        if [.replace, .expression].contains(rule) && first.isEmpty { throw PikError.invalidInput }
        let regex = rule == .expression ? try NSRegularExpression(pattern: first) : nil
        var rows: [Change] = []
        for (offset, file) in files.enumerated() {
            guard current.contains(where: { $0.id == file.id && $0.name == file.name }) else { throw PikError.stale }
            let stem = protectExtension && !file.folder && !file.fileExtension.isEmpty ? file.stem : file.name
            let renamed: String
            switch rule {
            case .replace: renamed = stem.replacingOccurrences(of: first, with: second)
            case .expression:
                guard let regex else { throw PikError.invalidInput }
                renamed = regex.stringByReplacingMatches(in: stem, range: NSRange(stem.startIndex..., in: stem), withTemplate: second)
            case .affix: renamed = first + stem + second
            case .sequence:
                guard let number = Int(second), number >= 0, number <= Int.max - offset else { throw PikError.invalidInput }
                renamed = first + String(number + offset)
            }
            let name = renamed + file.name.dropFirst(stem.count)
            guard name.isSafeName, name.trimmed == name, !name.hasSuffix("."),
                  name.rangeOfCharacter(from: CharacterSet(charactersIn: ":*?\"<>|")) == nil else { throw PikError.unsafeFile }
            guard finalNames.insert(key(name)).inserted else { throw PikError.duplicate }
            if name != file.name { rows.append(Change(id: file.id, before: file.name, after: name)) }
        }
        changes = rows
        // A two-pass sequence is only needed for cycles, occupied targets and case-only changes.
        if rows.contains(where: { existing.contains(key($0.after)) }) {
            let parked = rows.map { Change(id: $0.id, before: $0.before, after: "rename-" + UUID().uuidString) }
            steps = parked + zip(rows, parked).map { Change(id: $0.0.id, before: $0.1.after, after: $0.0.after) }
        } else { steps = rows }
    }
}

#if !arch(wasm32)
extension FileOrder: Codable {}
extension FileGrouping: Codable {}
#endif
