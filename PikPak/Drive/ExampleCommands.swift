import Foundation
import SwiftUI

/// The same detail page is used in demo mode on a device and in the Cloud
/// preview. Only the operation target changes. These edits have no client.
struct ExampleCommands: View {
    @ObservedObject var model: Workspace
    let item: CloudItem
    let trashed: Bool
    @State private var newName = ""
    @State private var rename = false
    @State private var remove = false
    @State private var moving = false
    @State private var copying = false
    @State private var failure = ""

    private var destinations: [CloudItem] {
        guard let index = model.index else { return [.root] }
        let folders = index.descendants(of: "", excluding: [item.id]).filter(\.folder)
        return ([.root] + FileOrder.name.sorted(folders, descending: false)).filter { copying || $0.id != item.parent }
    }

    var body: some View {
        Group {
            if trashed {
                Button("恢复", systemImage: "arrow.uturn.backward") {
                    let parent = model.index?.snapshot.rows[item.parent]?.folder == true ? item.parent : ""
                    update(name: item.name, parent: parent)
                }
            } else {
                Button("分享", systemImage: "square.and.arrow.up") { model.createShare([item]) }
                Button("重命名", systemImage: "pencil") { newName = item.name; rename = true }
                Button("移动", systemImage: "folder") { copying = false; moving = true }
                Button("拷贝", systemImage: "doc.on.doc") { copying = true; moving = true }
                Button("查看所在目录", systemImage: "folder.badge.questionmark") {
                    model.path = (model.index?.path(item) ?? []).map(Place.folder)
                }
                Button("移到回收站", systemImage: "trash", role: .destructive) { remove = true }
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
        }
        .alert("重命名", isPresented: $rename) {
            TextField("名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("完成") { update(name: newName.trimmed, parent: item.parent) }
                .disabled(!newName.trimmed.isSafeName || newName.trimmed == item.name)
        }
        .alert("移到回收站？", isPresented: $remove) {
            Button("取消", role: .cancel) {}
            Button("移到回收站", role: .destructive) { discard() }
        }
        .sheet(isPresented: $moving) {
            NavigationStack {
                List {
                    ForEach(destinations) { folder in
                        Button {
                            moving = false
                            update(name: item.name, parent: folder.id, copy: copying)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(folder.name, systemImage: "folder")
                                if let route = model.index?.path(folder), !route.isEmpty {
                                    Text(route.map(\.name).joined(separator: " / "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .navigationTitle(copying ? L("拷贝到") : L("移动到"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { moving = false } }
                }
            }
        }
    }

    private func update(name: String, parent: String, copy: Bool = false) {
        guard model.example, name.isSafeName, let index = model.index else { return }
        failure = ""
        var final = name
        func taken(_ name: String) -> Bool {
            model.folders[parent]?.contains { (copy || $0.id != item.id) && $0.name.lowercased() == name.lowercased() } == true
        }
        if copy {
            var count = 1
            let stem = item.folder ? item.name : item.stem
            while taken(final) {
                count += 1
                final = stem + " (\(count))" + name.dropFirst(stem.count)
            }
        } else if taken(final) {
            failure = PikError.duplicate.localizedDescription
            return
        }
        if copy {
            var ids = [item.parent: parent]
            let nested = item.folder ? index.descendants(of: item.id) : []
            for original in [item] + nested {
                guard let destination = ids[original.parent] else { continue }
                let id = UUID().uuidString
                ids[original.id] = id
                let file = CloudItem(id: id, name: item.id == original.id ? final : original.name, parent: destination,
                                     folder: original.folder, bytes: original.bytes, modified: .now, created: .now, hash: original.hash)
                model.folders[destination, default: []].append(file)
            }
        } else {
            var changed = item
            changed.name = final
            changed.parent = parent
            changed.modified = .now
            model.folders[item.parent]?.removeAll { $0.id == item.id }
            model.trash.removeAll { $0.id == item.id }
            model.folders[parent, default: []].append(changed)
            if let i = model.libraryFolders.firstIndex(where: { $0.id == item.id }) { model.libraryFolders[i] = changed }
            if let i = model.history.firstIndex(where: { $0.id == item.id }) { model.history[i].name = final }
            if changed.folder { model.state.navigation.remember(changed) }
        }
        if let folder = index.snapshot.rows[parent] { model.state.navigation.remember(folder, destination: true) }
        model.rebuildExample()
        if trashed || parent != item.parent || copy { leave() }
    }

    private func discard() {
        guard model.example else { return }
        model.folders[item.parent]?.removeAll { $0.id == item.id }
        model.trash.insert(item, at: 0)
        model.forgetFolders([item.id])
        model.rebuildExample()
        leave()
    }

    private func leave() {
        if case .detail(let current) = model.path.last, current.id == item.id { model.path.removeLast() }
    }
}
