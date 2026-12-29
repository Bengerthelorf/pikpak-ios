#if !arch(wasm32)
import Foundation

/// The list and the diagram use the same expansion state. Lay out leaves first,
/// then center every parent between the extreme centers of its children.
struct DirectoryMap: Sendable {
    struct Node: Identifiable, Sendable {
        let file: CloudItem
        let parent: Int?
        let depth: Int
        let expandable: Bool
        var row: Double = 0
        var id: String { file.id }
    }

    var nodes: [Node]
    var columns: Int
    var rows: Int
    var truncated: Bool

    init(index: DriveIndex, base: CloudItem, expanded: Set<String>, capacity: Int = 500) {
        var entries = [Node]()
        var stack: [(CloudItem, Int?, Int)] = [(base, nil, 0)]
        var depth = 0
        var hidden = false
        while entries.count < capacity, let (file, parent, level) = stack.popLast() {
            let children = (index.children[file.id] ?? []).filter(\.folder)
            let id = entries.count
            let entry = Node(file: file, parent: parent, depth: level, expandable: !children.isEmpty)
            entries.append(entry)
            depth = max(depth, level)
            guard expanded.contains(file.id) else { continue }
            let room = capacity - entries.count
            if children.count > room { hidden = true }
            let ordered = FileOrder.name.sorted(children, descending: false).prefix(room)
            stack.append(contentsOf: ordered.reversed().map { ($0, id, level + 1) })
        }

        var span = [Int: (Int, Int)]()
        for (i, entry) in entries.enumerated() {
            guard let parent = entry.parent else { continue }
            span[parent] = (span[parent]?.0 ?? i, i)
        }
        var leaf = 0
        for i in entries.indices where span[i] == nil {
            entries[i].row = Double(leaf)
            leaf += 1
        }
        for i in entries.indices.reversed() {
            if let (first, last) = span[i] {
                entries[i].row = (entries[first].row + entries[last].row) / 2
            }
        }
        nodes = entries
        rows = leaf
        columns = entries.isEmpty ? 0 : depth + 1
        truncated = hidden || !stack.isEmpty
    }
}
#endif
