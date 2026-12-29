#if os(iOS)
import SwiftUI

struct DestinationScreen: View {
    @ObservedObject var model: Workspace
    let action: FolderAction
    var body: some View {
        DriveChooser(model: model, filter: .folder(action.title), blocked: action.blocked) { item in
            model.presented = nil
            switch action {
            case .pickSource: model.addLibrary(item)
            case .move(let files): model.native?.perform(.move(item.id), files: files)
            case .copy(let files): model.native?.perform(.copy(item.id), files: files)
            }
        }
    }
}

struct DriveChooser: View {
    enum Filter: Equatable, Sendable {
        case folder(String), subtitle, comments, subfolder(of: String)
        func includes(_ file: CloudItem) -> Bool {
            if file.folder { return true }
            switch self {
            case .subtitle: return file.kind == .subtitle
            case .comments: return file.fileExtension == "xml"
            case .folder, .subfolder: return false
            }
        }
    }
    @ObservedObject var model: Workspace
    var start: CloudItem = .root
    let filter: Filter
    var blocked = Set<String>()
    let choose: (CloudItem) -> Void
    @State private var loading = false
    @State private var search = ""
    @State private var newFolder = ""
    @State private var adding = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    @State private var items = [CloudItem]()
    @State private var selectionTask: Task<Void, Never>?
    @State private var checking = false
    @State private var ready = false
    private struct Query: Equatable, Sendable {
        let revision: Int
        let search: String
        let blocked: Set<String>
        let filter: Filter

        func sorted(_ rows: [CloudItem]) async throws -> [CloudItem] {
            let matches = try rows.filter { item in
                try Task.checkCancellation()
                return !blocked.contains(item.id) && filter.includes(item) &&
                    (search.isEmpty || item.name.localizedStandardContains(search))
            }
            return try FileOrder.name.sortedCancellable(matches)
        }
    }

    private var query: Query {
        Query(revision: model.rowsRevision, search: search, blocked: blocked, filter: filter)
    }

    private var shortcuts: [CloudItem] {
        guard start.id.isEmpty, search.isEmpty else { return [] }
        switch filter {
        case .folder, .subfolder:
            let memory = model.state.navigation
            return (memory.pinned + memory.targets + memory.visited).unique(by: \.id)
                .compactMap { $0.destination(in: model.index, excluding: blocked) }
        default:
            return []
        }
    }

    var body: some View {
        let shortcuts = self.shortcuts
        List {
            if !shortcuts.isEmpty {
                Section("常用位置") {
                    ForEach(shortcuts.prefix(6)) { item in
                        NavigationLink {
                            DriveChooser(model: model, start: item, filter: filter, blocked: blocked, choose: choose)
                        } label: {
                            VStack(alignment: .leading) {
                                Label(item.name, systemImage: "folder")
                                if let parents = model.index?.path(item), !parents.isEmpty {
                                    Text(parents.map(\.name).joined(separator: " / "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                            }
                        }
                    }
                }
            }
            Section {
            ForEach(items) { item in
                if item.folder {
                    NavigationLink {
                        DriveChooser(model: model, start: item, filter: filter, blocked: blocked, choose: choose)
                    } label: { row(item) }
                } else {
                    Button { choose(item) } label: { row(item) }.buttonStyle(.plain)
                }
            }
            }
            if items.isEmpty && shortcuts.isEmpty && !loading && ready {
                ContentUnavailableView("没有可选项目", systemImage: "folder")
            }
        }
        .overlay { if (loading || !ready) && items.isEmpty { ProgressView() } }
        .navigationTitle(start.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索当前目录")
        .safeAreaInset(edge: .bottom) {
            switch filter {
            case .folder(let label): chooseFolder(label)
            case .subfolder(let root): chooseFolder(L("选取"), inside: root)
            case .subtitle, .comments: EmptyView()
            }
        }
        .toolbar {
            if case .folder = filter {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新建文件夹", systemImage: "folder.badge.plus") { newFolder = ""; adding = true }
                }
            }
        }
        .task(id: query) {
            let current = query
            do {
                if !current.search.isEmpty { try await Task.sleep(for: .milliseconds(140)) }
                let matches = try await current.sorted(model.rows(.folder(start)))
                try Task.checkCancellation()
                guard current == query else { return }
                items = matches
                ready = true
            } catch is CancellationError { }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .task(id: start.id) { await load(ifNeeded: true) }
        .onDisappear { selectionTask?.cancel() }
        .refreshable { await load() }
        .alert("新建文件夹", isPresented: $adding) {
            TextField("名称", text: $newFolder)
            Button("创建") {
                Task {
                    do {
                        try await model.native?.client.makeFolder(newFolder, in: start.id)
                        await load()
                    } catch { self.error = error.localizedDescription }
                }
            }.disabled(!newFolder.trimmed.isSafeName)
            Button("取消", role: .cancel) {}
        }
        .alert(L("无法完成操作"), isPresented: .error($error)) { Button("好") {} } message: { Text(error ?? "") }
    }

    private func row(_ item: CloudItem) -> some View {
        HStack(spacing: 12) {
            FileIcon(file: item, large: false).frame(width: 46, height: 38)
            Text(item.name).lineLimit(2)
        }
    }

    private func chooseFolder(_ text: String, inside root: String? = nil) -> some View {
        let scope = FolderSelectionScope(blocked: blocked, requiredAncestor: root)
        return Button {
            guard !checking, !loading, scope.selectable(start) else { return }
            guard root != nil || !blocked.isEmpty, !start.id.isEmpty, let client = model.native?.client else {
                choose(start)
                return
            }
            // The cached route may have changed on another device. Verify it before committing.
            checking = true
            selectionTask = Task {
                defer { checking = false }
                do {
                    let parents = try await client.path(to: start)
                    try Task.checkCancellation()
                    guard scope.accepts(start, parents: parents) else {
                        self.error = root == nil ? PikError.invalidInput.localizedDescription : L("请选择当前影视库目录下的子目录。")
                        return
                    }
                    choose(start)
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        } label: {
            HStack {
                if checking { ProgressView() }
                Text(text)
            }.frame(maxWidth: .infinity)
        }
        .disabled(checking || loading || !scope.selectable(start))
        .primaryActionStyle().controlSize(.large)
        .padding().background(.bar)
    }

    private func load(ifNeeded: Bool = false) async {
        guard model.native != nil else { return }
        loading = true
        defer { loading = false }
        await model.refresh(.folder(start), silent: true, ifNeeded: ifNeeded, onFailure: { error = $0.localizedDescription })
    }
}

struct DirectoryTree: View {
    @ObservedObject var model: Workspace
    var base: CloudItem
    @State private var expanded = Set<String>()
    @State private var diagram = false
    @State private var search = ""
    private struct Node: Identifiable {
        var file: CloudItem
        var indent: Int
        var id: String { file.id }
    }

    private var nodes: [Node] {
        guard let index = model.index else { return [] }
        if !search.isEmpty {
            return index.descendants(of: base.id).filter { $0.folder && $0.name.localizedStandardContains(search) }
                .map { Node(file: $0, indent: 0) }.sorted { $0.file.name.localizedStandardCompare($1.file.name) == .orderedAscending }
        }
        var remaining = [Node(file: base, indent: 0)]
        var nodes = [Node]()
        while let next = remaining.popLast() {
            nodes.append(next)
            if !expanded.contains(next.id) { continue }
            let subfolders = index.children[next.id]?.filter(\.folder) ?? []
            remaining += FileOrder.name.sorted(subfolders, descending: true)
                .map { Node(file: $0, indent: next.indent + 1) }
        }
        return nodes
    }

    private func open(_ folder: CloudItem) {
        model.presented = nil
        model.path = (model.index?.path(folder) ?? []).map(Place.folder)
        if !folder.id.isEmpty { model.path.append(.folder(folder)) }
        model.area = .drive
    }

    var body: some View {
        Group {
            if diagram, search.isEmpty, let index = model.index {
                DirectoryDiagram(map: DirectoryMap(index: index, base: base, expanded: expanded, capacity: 250),
                                 totals: index.totals, expanded: $expanded, open: open)
            } else { list }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(diagram ? L("列表视图") : L("思维导图"),
                       systemImage: diagram ? "list.bullet" : "point.3.connected.trianglepath.dotted") {
                    diagram.toggle()
                }.disabled(!search.isEmpty || model.index == nil)
            }
        }
        .navigationTitle("目录树")
        .searchable(text: $search, prompt: "查找文件夹")
        .task {
            expanded.insert(base.id)
            if model.index == nil { await model.syncIndex() }
        }
    }

    private var list: some View {
        List {
            if let count = model.indexProgress { ProgressView(L("正在更新索引") + " · \(count)") }
            ForEach(nodes) { node in
                HStack(spacing: 10) {
                    if search.isEmpty {
                        let hasChild = model.index?.children[node.id]?.contains(where: \.folder) == true
                        Button {
                            if !expanded.insert(node.id).inserted { expanded.remove(node.id) }
                        } label: {
                            Image(systemName: expanded.contains(node.id) ? "chevron.down" : "chevron.right")
                                .font(.footnote.weight(.medium)).frame(width: 38, height: 40)
                        }.buttonStyle(.plain).opacity(hasChild ? 1 : 0).disabled(!hasChild)
                            .accessibilityLabel(expanded.contains(node.id) ? L("收起") : L("展开"))
                    }
                    Button { open(node.file) } label: {
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                            Text(node.file.name).lineLimit(2)
                            Spacer()
                            if let size = model.index?.totals[node.id]?.bytes {
                                Text(Display.bytes(size)).font(.caption).foregroundStyle(.secondary)
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.padding(.leading, CGFloat(min(node.indent, 6) * 14))
            }
        }
        .refreshable { await model.syncIndex() }
    }
}
#endif
