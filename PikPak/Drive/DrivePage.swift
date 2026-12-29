import SwiftUI
import Foundation

struct DriveDestination: View {
    @ObservedObject var model: Workspace
    let place: Place

    var body: some View {
        switch place {
        case .detail(let file): ItemDetails(model: model, file: file)
        case .shares: SharesPage(model: model)
        default: DrivePage(model: model, place: place)
        }
    }
}

struct DrivePage: View {
    @ObservedObject var model: Workspace
    let place: Place
    @State private var tabID: UUID?
    #if os(iOS)
    @State private var snapshot: DirectoryRows?
    @State private var anchor: String?
    @State private var visibleRows = VisibleFileRows()
    #elseif arch(wasm32)
    @State private var rootReady = false
    @State private var recentsReady = false
    #endif
    @State private var query = ""
    @State private var searchVisible = false
    @State private var scope = DriveSearchScope.directory
    @State private var location: FolderShortcut?
    @State private var showingFolder = false
    @State private var newName = ""
    @State private var selecting = false
    @State private var filter = FileQuery()
    @State private var filtersVisible = false
    @State private var selected: Set<String> = []
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var columns: [GridItem] {
        #if os(iOS)
        [GridItem(.adaptive(minimum: 98, maximum: 154), spacing: 12)]
        #else
        Array(repeating: GridItem(.flexible(), spacing: 12), count: sizeClass == .regular ? 4 : 3)
        #endif
    }

    private var loadingRoot: Bool {
        #if os(iOS)
        snapshot?.request.listing != destination.listing || snapshot == nil
        #elseif arch(wasm32)
        root && !rootReady
        #else
        false
        #endif
    }

    private var hasSidebar: Bool { sizeClass == .regular }
    private var root: Bool { place.folder?.id == "" }
    private var searching: Bool { !query.trimmed.isEmpty || filter != FileQuery() || location != nil }
    private var usingIndex: Bool { searching && scope != .directory }
    private var searchFolder: CloudItem { location?.item ?? place.folder ?? .root }
    private var request: SavedDriveSearch {
        var value = filter
        value.term = query.trimmed
        return SavedDriveSearch(name: "", scope: scope, location: FolderShortcut(searchFolder), query: value)
    }

    private func apply(_ search: SavedDriveSearch) {
        filter = search.query
        filter.term = ""
        query = search.query.term
        scope = search.scope
        location = search.scope != .cloud && search.location.id != place.folder?.id && place.folder != nil ? search.location : nil
        if !query.isEmpty { searchVisible = true }
        if !searching { scope = .directory }
        selected = []
        selecting = false
    }

    private func clear() {
        query = ""
        filter = FileQuery()
        scope = .directory
        location = nil
        selected.removeAll()
    }

    private var tabFilter: DirectoryFilter {
        DirectoryFilter(term: query, criteria: filter, scope: scope, location: location)
    }

    private var isCurrentFolder: Bool {
        guard let folder = place.folder else { return false }
        return (model.path.last ?? .folder(.root)).folder?.id == folder.id
    }

    private func restoreTab() {
        guard isCurrentFolder else { return }
        if tabID != model.driveTabs.active {
            // A newly constructed page already has the default filter.
            // Avoid publishing seven no-op state changes on first appearance.
            if tabID == nil && model.currentFilter == nil && model.firstVisible == nil {
                tabID = model.driveTabs.active
                return
            }
            let saved = model.currentFilter ?? DirectoryFilter()
            tabID = model.driveTabs.active
            filter = saved.criteria
            scope = saved.scope
            query = saved.term
            location = saved.location
            searchVisible = !saved.term.isEmpty
            selected.removeAll()
            selecting = false
            #if os(iOS)
            anchor = model.firstVisible
            if usingIndex, model.index == nil { model.ensureIndex() }
            #endif
        } else {
            model.currentFilter = tabFilter
            #if os(iOS)
            model.firstVisible = anchor
            #endif
        }
    }

    #if os(iOS)
    private var destination: Place { location.map { Place.folder($0.item) } ?? place }
    private var displayRequest: DirectoryRows.Request {
        DirectoryRows.Request(revision: model.rowsRevision, listing: destination.listing, filter: tabFilter,
                              layout: DirectoryLayout(grid: model.grid, sort: model.order, descending: model.descending,
                                                      grouping: model.grouping),
                              foldersFirst: model.state.settings.foldersFirst, statistics: model.state.settings.browsing.folderStats)
    }

    private func prepare(_ request: DirectoryRows.Request) async {
        guard snapshot?.request != request else { return }
        do {
            if !request.filter.term.isEmpty, snapshot?.request.filter.term != request.filter.term {
                try await Task.sleep(for: .milliseconds(140))
            }
            try Task.checkCancellation()
            guard request == displayRequest else { return }
            let next = try await DirectoryRows.prepare(request, items: usingIndex ? [] : model.rows(destination),
                                                       index: model.index, annotations: model.state.annotations)
            try Task.checkCancellation()
            if displayRequest == request { snapshot = next }
        } catch is CancellationError { }
        catch { if !Task.isCancelled { model.native?.report(error) } }
    }

    private var files: [CloudItem] {
        guard let snapshot, snapshot.request.listing == destination.listing else { return [] }
        return snapshot.files
    }
    #else
    private var files: [CloudItem] {
        let term = query.trimmed
        let base: [CloudItem]
        if searching && scope == .cloud {
            base = Array(model.index?.snapshot.rows.values ?? [:].values)
        } else if searching && scope == .descendants {
            base = model.index?.descendants(of: searchFolder.id) ?? []
        } else if let location {
            base = model.rows(.folder(location.item))
        } else { base = model.rows(place) }
        let list = base.filter { file in
            guard filter.includes(file) else { return false }
            if term.isEmpty || file.name.localizedStandardContains(term) { return true }
            guard let note = model.state.annotations[file.id] else { return false }
            return note.note.localizedStandardContains(term) || note.tags.contains { $0.localizedStandardContains(term) }
        }
        let foldersFirst = model.state.settings.foldersFirst
        if place == .recent { return list }
        return model.order.sorted(list, descending: model.descending, foldersFirst: foldersFirst, index: model.state.settings.browsing.folderStats ? model.index : nil)
    }

    #endif

    var body: some View {
        let files = self.files
        driveContent(files)
        .navigationTitle(place.title)
        #if arch(wasm32)
        // The subset lays out offscreen tiles synchronously. Let navigation,
        // recent artwork and the grid each reach the screen separately.
        .task {
            guard root && !rootReady else { return }
            if !recentsReady {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                recentsReady = true
            }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { rootReady = true }
        }
        #endif
        #if os(iOS)
        .onAppear { restoreTab() }
        .task(id: destination) {
            if model.example { model.load(destination) }
            else { await model.refresh(destination, ifNeeded: true) }
        }
        .task(id: displayRequest) { await prepare(displayRequest) }
        #else
        .onAppear { model.load(place); restoreTab() }
        #endif
        .onChange(of: model.driveTabs.active) { _, _ in restoreTab() }
        .onChange(of: tabFilter) { _, value in
            if isCurrentFolder && tabID == model.driveTabs.active { model.currentFilter = value }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if root && !hasSidebar {
                    Menu {
                        Button("收藏", systemImage: "star") { model.path.append(.starred) }
                        Button("最近打开", systemImage: "clock") { model.path.append(.recent) }
                        Button("分享", systemImage: "person.2") { model.path.append(.shares) }
                        Button("回收站", systemImage: "trash") { model.path.append(.trash) }
                        shortcuts
                        #if os(iOS)
                        if !model.example {
                            Button("操作记录", systemImage: "clock.arrow.circlepath") { model.present(.operations) }
                        }
                        #endif
                        Button("空间分析", systemImage: "chart.pie") { model.showSpace() }
                    } label: { Image(systemName: "sidebar.left") }
                    .accessibilityLabel("位置")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if selecting {
                    Button("完成") { selecting = false; selected.removeAll() }
                } else {
                    #if !os(iOS)
                    Button("搜索", systemImage: "magnifyingglass") {
                        searchVisible.toggle()
                        if !searchVisible { clear() }
                    }
                    #endif
                    if place.folder != nil {
                        if model.driveTabs.pages.count > 1 && !hasSidebar {
                            #if arch(wasm32)
                            Button { model.showingTabs = true } label: {
                                Text(String(model.driveTabs.pages.count)).font(.caption.weight(.semibold))
                                    .frame(width: 19, height: 19)
                                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(lineWidth: 1.4) }
                            }.accessibilityLabel("文件夹标签页")
                            #else
                            Button("文件夹标签页", systemImage: "square.on.square") { model.showingTabs = true }
                                .accessibilityIdentifier("drive-tabs")
                            #endif
                        }
                        addMenu
                    }
                    optionsMenu
                }
            }
        }
        .alert("新建文件夹", isPresented: $showingFolder) {
            TextField("名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("创建") { model.newFolder(newName, in: place.folder?.id ?? "") }.disabled(newName.trimmed.isEmpty)
        }
        .sheet(isPresented: $filtersVisible) {
            SearchFilters(model: model, current: request, apply: apply, locations: place.folder != nil)
        }
        #if os(iOS)
        .onChange(of: anchor) { _, updated in
            if model.grid && isCurrentFolder && tabID == model.driveTabs.active { model.firstVisible = updated }
        }
        .onChange(of: model.grid) { _, grid in
            if grid && isCurrentFolder { anchor = model.firstVisible }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索文件或文件夹")
        .onChange(of: usingIndex) { _, all in if all { model.ensureIndex() } }
        .refreshable {
            if usingIndex { await model.syncIndex() }
            else if let location { await model.refresh(.folder(location.item)) }
            else { await model.refresh(place) }
        }
        .navigationBarTitleDisplayMode(root ? .large : .inline)
        .toolbarTitleMenu { routeMenu }
        .toolbar(selecting && !model.example ? .hidden : .automatic, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if selecting && !model.example { SelectionActions(model: model, files: files.filter { selected.contains($0.id) },
                                             place: place, selected: $selected, selecting: $selecting) }
        }
        #endif
    }

    private func heading(_ files: [CloudItem]) -> some View {
        HStack(spacing: 8) {
            if selecting {
                Button(selected.count == files.count ? L("取消全选") : L("全选")) {
                    selected = selected.count == files.count ? [] : Set(files.map(\.id))
                }
                Text("\(selected.count)").foregroundStyle(.secondary)
                if model.example {
                    Spacer()
                    if selected.count == 1, let item = files.first(where: { selected.contains($0.id) }) {
                        Button("简介") {
                            selecting = false
                            selected.removeAll()
                            model.path.append(.detail(item))
                        }
                    }
                    if place != .trash {
                        Button("分享") {
                            model.createShare(files.filter { selected.contains($0.id) })
                            selecting = false
                            selected.removeAll()
                        }.disabled(selected.isEmpty)
                        Button("下载") { model.download(files.filter { selected.contains($0.id) }); selecting = false; selected.removeAll() }
                            .disabled(selected.isEmpty)
                    }
                }
            } else {
                Text(!searching ? (root ? L("我的文件") : L("项目")) : L("搜索结果"))
                    .font(.title2.bold())
                Text("\(files.count)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.grid.toggle()
            } label: {
                Image(systemName: model.grid ? "list.bullet" : "square.grid.2x2")
                    .font(.body.weight(.medium)).frame(width: 44, height: 44)
            }
            .accessibilityLabel(model.grid ? L("列表视图") : L("图标视图"))
            .accessibilityIdentifier("drive-layout")
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .padding(.bottom, -12)
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索文件或文件夹", text: $query)
            if !query.isEmpty { Button("清除", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly) }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10), in: Capsule())
        .padding(.horizontal, 20)
    }

    @ViewBuilder private func driveContent(_ files: [CloudItem]) -> some View {
        if model.grid {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    overview(files)
                    if loadingRoot { ProgressView().frame(maxWidth: .infinity, minHeight: 80) }
                    else if files.isEmpty { emptyState }
                    else { fileGrid(files) }
                    olderHistory
                }
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            #if os(iOS)
            .scrollPosition(id: $anchor, anchor: .top)
            #endif
        } else {
            #if os(iOS)
            ScrollViewReader { reader in
                List(selection: selecting ? $selected : nil) { listContent(files) }
                    .listStyle(.plain)
                    .environment(\.editMode, .constant(selecting ? .active : .inactive))
                    .onChange(of: files.isEmpty, initial: true) { _, empty in
                        guard !empty, let target = isCurrentFolder ? model.firstVisible : anchor,
                              files.contains(where: { $0.id == target }) else { return }
                        reader.scrollTo(target, anchor: .top)
                    }
            }
            #else
            List { listContent(files) }.listStyle(.plain)
            #endif
        }
    }

    @ViewBuilder private func overview(_ files: [CloudItem]) -> some View {
        #if !os(iOS)
        if searchVisible { searchField }
        #endif
        if root && !searching && !selecting && !model.recentRows.isEmpty {
            #if arch(wasm32)
            if recentsReady {
                RecentsShelf(model: model, title: L("最近打开")) { model.path.append(.recent) }
            } else {
                Color.clear.frame(height: 179).accessibilityHidden(true)
            }
            #else
            RecentsShelf(model: model, title: L("最近打开")) { model.path.append(.recent) }
            #endif
        }
        if searching && place.folder != nil {
            Picker("搜索范围", selection: $scope) {
                Text("当前目录").tag(DriveSearchScope.directory)
                if !searchFolder.id.isEmpty { Text("含子目录").tag(DriveSearchScope.descendants) }
                Text("整个云盘").tag(DriveSearchScope.cloud)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
        }
        if filter != FileQuery() || location != nil {
            HStack {
                if let location, scope != .cloud {
                    Label(location.name, systemImage: "folder").lineLimit(1)
                }
                Spacer()
                Button("清除筛选", systemImage: "xmark.circle.fill") { clear() }
            }
            .font(.subheadline).padding(.horizontal, 20)
        }
        #if os(iOS)
        if usingIndex, let count = model.indexProgress { ProgressView(L("正在更新索引") + " · " + String(count)).padding(.horizontal) }
        #endif
        heading(files)
    }

    @ViewBuilder private var olderHistory: some View {
        #if os(iOS)
        if place == .recent, !model.historyCursor.isEmpty, model.state.settings.syncProgress {
            Button {
                model.native?.run { _, model in try await model.loadHistory(next: true) }
            } label: {
                if model.readingHistory { ProgressView() } else { Text("载入更早的记录") }
            }.disabled(model.readingHistory)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        #else
        EmptyView()
        #endif
    }

    private func fileGrid(_ items: [CloudItem]) -> some View {
        #if os(iOS)
        let grouped = snapshot?.groups ?? (keys: [String](), items: [String: [CloudItem]]())
        #else
        let grouped = model.grouping.sections(items, index: model.state.settings.browsing.folderStats ? model.index : nil)
        #endif
        return ForEach(grouped.keys, id: \.self) { key in
            if !key.isEmpty { Text(key).font(.headline).foregroundStyle(.secondary).padding(.horizontal, 20) }
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(grouped.items[key] ?? []) { item in fileButton(item, tile: true) }
            }
            #if os(iOS)
            .scrollTargetLayout()
            #endif
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func listContent(_ files: [CloudItem]) -> some View {
        VStack(alignment: .leading, spacing: 18) { overview(files) }
            .padding(.vertical, 10)
            .buttonStyle(.borderless)
            #if os(iOS)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .selectionDisabled()
            #endif
        if loadingRoot { ProgressView() }
        else if files.isEmpty { emptyState }
        else {
            #if os(iOS)
            let groups = snapshot?.groups ?? (keys: [String](), items: [String: [CloudItem]]())
            let order = snapshot?.ranks ?? [:]
            #else
            let groups = model.grouping.sections(files, index: model.state.settings.browsing.folderStats ? model.index : nil)
            #endif
            ForEach(groups.keys, id: \.self) { name in
                Section {
                    ForEach(groups.items[name] ?? []) { item in
                        #if os(iOS)
                        nativeRow(item)
                            .tag(item.id)
                            .onAppear {
                                visibleRows.positions[item.id] = order[item.id]
                                savePosition()
                            }
                            .onChange(of: order[item.id]) { _, rank in
                                visibleRows.positions[item.id] = rank
                                savePosition()
                            }
                            .onDisappear {
                                visibleRows.positions[item.id] = nil
                                savePosition()
                            }
                        #else
                        fileButton(item, tile: false)
                        #endif
                    }
                } header: {
                    if !name.isEmpty { Text(name) }
                }
            }
        }
        olderHistory
    }

    #if os(iOS)
    // Keep a small, unobserved map. Updating the first visible row must not
    // re-sort every file in a large directory during a scroll gesture.
    private final class VisibleFileRows {
        var positions: [String: Int] = [:]
    }

    private func savePosition() {
        guard !model.grid, isCurrentFolder, tabID == model.driveTabs.active,
              let first = visibleRows.positions.min(by: { $0.value < $1.value }) else { return }
        model.firstVisible = first.value == 0 ? nil : first.key
    }

    private func nativeRow(_ item: CloudItem) -> some View {
        let disclosure = !selecting && (item.folder || place == .trash)
        let row = FileCell(model: model, file: item, tile: false, selection: nil, showDisclosure: false)
        return Group {
            if selecting { row }
            else if disclosure {
                NavigationLink(value: place == .trash ? Place.detail(item) : Place.folder(item)) { row }
            } else {
                Button { model.open(item) } label: { row.foregroundStyle(.primary) }
            }
        }
        .accessibilityIdentifier("file-" + item.id)
        .modifier(DriveDragControls(model: model, item: item, selection: selected, enabled: place.folder != nil))
        .contextMenu { fileMenu(item) }
    }

    @ViewBuilder private func fileMenu(_ item: CloudItem) -> some View {
        Button("选择", systemImage: "checkmark.circle") { selecting = true; selected = [item.id] }
        FileCommands(model: model, item: item, inTrash: place == .trash)
    }
    #endif

    private func fileButton(_ item: CloudItem, tile: Bool) -> some View {
        Button {
            if selecting {
                if !selected.insert(item.id).inserted { selected.remove(item.id) }
            } else if place == .trash {
                model.path.append(.detail(item))
            } else { model.open(item) }
        } label: {
            FileCell(model: model, file: item, tile: tile, selection: selecting ? selected.contains(item.id) : nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("file-" + item.id)
        #if os(iOS)
        .modifier(DriveDragControls(model: model, item: item, selection: selected, enabled: place.folder != nil))
        .contextMenu { fileMenu(item) }
        #else
        .onLongPressGesture { model.path.append(.detail(item)) }
        #endif
    }

    @ViewBuilder private var emptyState: some View {
        if model.loading {
            HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 60)
        } else {
            VStack(spacing: 12) {
                Image(systemName: !searching ? "folder" : "magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
                Text(!searching ? L("这里还没有文件") : L("未找到匹配的文件")).font(.headline)
                if !searching && place.folder != nil {
                    Button("新建文件夹") { newName = ""; showingFolder = true }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
        }
    }

    private var addMenu: some View {
        Menu {
            Button("新建文件夹", systemImage: "folder.badge.plus") { newName = ""; showingFolder = true }
            Button("云下载", systemImage: "icloud.and.arrow.down") { model.newTask(parent: place.folder?.id) }
            Button("打开分享", systemImage: "link") { model.openShare() }
            #if os(iOS)
            if !model.example {
                Button("上传照片或视频", systemImage: "photo.on.rectangle") { model.uploadPhotos(to: place.folder?.id ?? "") }
                Button("上传文件", systemImage: "arrow.up.doc") { model.importFiles(parent: place.folder?.id ?? "", folder: false) }
                Button("上传文件夹", systemImage: "folder") { model.importFiles(parent: place.folder?.id ?? "", folder: true) }
                Button("打开 ZIP 或种子文件", systemImage: "doc.zipper") { model.picker = .local; model.importing = true }
            }
            #endif
        } label: { Image(systemName: "plus") }
        .accessibilityLabel("添加")
    }

    private var optionsMenu: some View {
        Menu {
            Button("选择", systemImage: "checkmark.circle") { selecting = true }
            Button(model.grid ? L("列表视图") : L("图标视图"), systemImage: model.grid ? "list.bullet" : "square.grid.2x2") {
                model.grid.toggle()
            }
            Divider()
            Menu("排序") {
                ForEach(FileOrder.allCases) { field in
                    Button {
                        if field == model.order { model.descending.toggle() }
                        else { model.order = field; model.descending = field == .modified || field == .created }
                    } label: {
                        if field == model.order {
                            Label(field.title, systemImage: model.descending ? "arrow.down" : "arrow.up")
                        } else { Text(field.title) }
                    }
                }
            }
            Menu("分组") {
                ForEach(FileGrouping.allCases) { value in Button(value.title) { model.grouping = value } }
            }
            if place.folder != nil {
                Divider()
                Button("文件夹标签页", systemImage: "rectangle.stack") { model.showingTabs = true }
                Button("新建标签页", systemImage: "plus.square.on.square") { model.newTab() }
                    .disabled(!model.driveTabs.canOpen)
                    #if os(iOS)
                    .keyboardShortcut("t")
                    #endif
            }
            if let folder = place.folder, !root {
                Button("加入影视库", systemImage: "film") { model.addLibrary(folder) }
            }
            Button("筛选", systemImage: "line.3.horizontal.decrease.circle") { filtersVisible = true }
            if place.folder != nil && !model.state.navigation.searches.isEmpty {
                Menu("已存搜索") {
                    ForEach(model.state.navigation.searches) { saved in Button(saved.name) { apply(saved) } }
                }
            }
            #if os(iOS)
            if place.folder != nil {
                Button("播放本机视频", systemImage: "play.rectangle") {
                    model.picker = .trial
                    model.importing = true
                }.disabled(model.pendingTrial != nil)
            }
            if place == .trash { Button("清空回收站", role: .destructive) { model.confirmEmptyTrash() } }
            if place == .recent && !model.recentRows.isEmpty {
                Button("清除本机记录", role: .destructive) {
                    model.confirmation = Confirmation(title: L("清除本机记录？"), message: L("云端播放进度会保留。"), action: L("清除")) {
                        model.removeHistory(Set(model.recentRows.map(\.id)))
                    }
                }
            }
            if let folder = place.folder { Button("目录树", systemImage: "list.bullet.indent") { model.showTree(folder) } }
            #endif
        } label: { Image(systemName: "ellipsis") }
        .accessibilityLabel("更多")
    }

    @ViewBuilder private var shortcuts: some View {
        let memory = model.state.navigation
        if !memory.pinned.isEmpty {
            Divider()
            ForEach(memory.pinned) { folder in
                Button(folder.name, systemImage: "pin") { model.jump(folder) }
            }
        }
        if !memory.visited.isEmpty {
            Menu("最近访问的文件夹") {
                ForEach(memory.visited) { folder in Button(folder.name) { model.jump(folder) } }
                Button("清除访问记录", role: .destructive) { model.state.navigation.clearHistory() }
            }
        }
    }

    @ViewBuilder private var routeMenu: some View {
        Button("云盘", systemImage: "folder") { model.path = [] }
        ForEach(Array(model.path.indices), id: \.self) { index in
            if let folder = model.path[index].folder {
                Button(folder.name) { model.path = Array(model.path.prefix(index + 1)) }
            }
        }
    }
}
