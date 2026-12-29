import SwiftUI

struct LibraryPage: View {
    @ObservedObject var model: Workspace
    #if arch(wasm32)
    @State private var artworkReady = false
    #endif
    @State private var query = ""
    @State private var category: Shelf?
    @State private var genre: String?
    @State private var favoriteOnly = false
    @State private var history = false
    @State private var searchVisible = false
    @State private var facets = LibraryFacets()
    @State private var showFacets = false
    @State private var clip: CloudItem?
    @State private var pendingPlayback: CloudItem?
    @State private var showFilters = false
    @State private var directories = false
    @State private var temporary: ShelfRule?
    @State private var shuffleRanks = [String: Int]()
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var restored = false
    @Namespace private var posters
    #endif

    private var columns: [GridItem] {
        #if os(iOS)
        [GridItem(.adaptive(minimum: 100, maximum: 165), spacing: 12)]
        #else
        Array(repeating: GridItem(.flexible(), spacing: 12), count: sizeClass == .regular ? 5 : 3)
        #endif
    }

    private var genres: [String] {
        let visibility = model.libraryVisibility
        return Array(Set(model.catalog.works.filter {
            visibility.includes($0.category) && $0.category != .restricted
        }.flatMap(\.genres))).sorted()
    }

    private var active: ShelfRule? {
        let id = model.state.settings.lastCollection
        let value = temporary ?? (ShelfRule.presets + model.state.library.customRules).first { $0.id == id }
        if let kind = value?.category {
            guard model.libraryVisibility.offers(kind) else { return nil }
            if temporary == nil && model.libraryVisibility.initial(kind) == nil { return nil }
        }
        return value
    }

    private func choose(_ item: ShelfRule?) {
        let save = item?.title.trimmed.isEmpty == false && item?.category != .restricted
        model.state.settings.lastCollection = save ? item?.id : nil
        temporary = save ? nil : item
        category = nil
        facets = LibraryFacets()
        genre = nil
        favoriteOnly = false
        query = ""
        shuffleRanks = [:]
    }

    private var selectingPrivate: Bool { (active?.category ?? category) == .restricted }
    private var grouping: LibraryGrouping { shuffleRanks.isEmpty ? model.state.settings.libraryGrouping : .none }

    private var scope: [Work] {
        let term = query.trimmed
        let rule = active
        let category = rule?.category ?? self.category
        let visibility = model.libraryVisibility
        let base = model.catalog.works.filter { work in
            guard visibility.includes(work.category, selecting: category) else { return false }
            if favoriteOnly && !model.favoriteIDs.contains(work.id) { return false }
            if let genre, !work.genres.contains(genre) { return false }
            if term.isEmpty || work.title.localizedStandardContains(term) { return true }
            if work.metadata?.original?.localizedStandardContains(term) == true { return true }
            if work.metadata?.cast.contains(where: { $0.name.localizedStandardContains(term) }) == true { return true }
            return work.parts.contains { $0.file.name.localizedStandardContains(term) }
        }
        return rule?.filter(base, history: model.history, annotations: model.state.annotations) ?? base
    }

    private var filtered: [Work] {
        let allowed = selectingPrivate
        let list = facets.active ? scope.filter { facets.matches($0, includeRestricted: allowed) } : scope
        if !shuffleRanks.isEmpty {
            return list.sorted { (shuffleRanks[$0.id] ?? Int.max, $0.id) < (shuffleRanks[$1.id] ?? Int.max, $1.id) }
        }
        let settings = model.state.settings
        return settings.browseOrder.sorted(list, descending: settings.orderDescending)
    }

    private var heading: String {
        if !query.isEmpty { return L("搜索结果") }
        if facets.active { return L("已筛选") }
        if let rule = active { return rule.title.nonempty ?? L("已筛选") }
        if favoriteOnly { return L("收藏的作品") }
        return genre ?? category?.title ?? L("全部作品")
    }

    private var asList: Bool {
        #if os(iOS)
        if typeSize.isAccessibilitySize { return true }
        #endif
        return model.state.settings.browsing.libraryList
    }

    private var libraryHeader: some View {
        VStack(alignment: .leading, spacing: 22) {
            #if !os(iOS)
            if searchVisible {
                TextField("搜索片名或演员", text: $query).padding(12)
                    .background(Color.secondary.opacity(0.10), in: Capsule()).padding(.horizontal, 20)
            }
            #endif
            if query.isEmpty && category == nil && genre == nil && !favoriteOnly && active == nil && !facets.active {
                let rows = model.continuingRows
                if !rows.isEmpty {
                    RecentsShelf(model: model, title: L("继续观看"), entries: rows) { history = true }
                }
            }
            #if os(iOS)
            LibraryProgress(model: model)
            #endif
            HStack(spacing: 4) {
                filters
                Spacer()
                if active != nil || facets.active || genre != nil || category != nil || favoriteOnly {
                    Button("清除筛选", systemImage: "xmark.circle.fill") { choose(nil) }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                #if os(iOS)
                if !typeSize.isAccessibilitySize { layoutButton }
                #else
                layoutButton
                #endif
                sortMenu
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
        }
    }

    private var layoutButton: some View {
        Button { model.state.settings.browsing.libraryList.toggle() } label: {
            Image(systemName: asList ? "square.grid.2x2" : "list.bullet").frame(width: 44, height: 44)
        }
        .accessibilityLabel(asList ? L("图标视图") : L("列表视图"))
        .accessibilityIdentifier("library-layout")
    }

    @ViewBuilder private func content(_ works: [Work]) -> some View {
        let indexed = model.state.settings.browseOrder == .title && grouping == .none &&
            shuffleRanks.isEmpty && works.count > 20
        if !works.isEmpty && (asList || indexed || grouping != .none) {
            #if os(iOS)
            IndexedLibrary(works: works, indexed: indexed, asList: asList, heading: libraryHeader,
                           row: { work in titleRow(work) }, poster: { work, group in poster(work, group: group) },
                           grouping: grouping, descending: model.state.settings.orderDescending, includeRestricted: selectingPrivate)
            #else
            List {
                libraryHeader
                if grouping == .none {
                    ForEach(works) { work in titleRow(work) }
                } else {
                    ForEach(grouping.sections(works, includeRestricted: selectingPrivate)) { section in
                        Section(section.title ?? "") {
                            ForEach(section.works) { work in titleRow(work) }
                        }
                    }
                }
            }.listStyle(.plain)
            #endif
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    libraryHeader
                    if works.isEmpty { empty.padding(.horizontal, 20) }
                    else {
                        #if arch(wasm32)
                        if artworkReady {
                            grid(works)
                        } else {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                                .task {
                                    try? await Task.sleep(for: .milliseconds(145))
                                    if !Task.isCancelled { artworkReady = true }
                                }
                        }
                        #else
                        grid(works)
                        #endif
                    }
                }
                .padding(.vertical, 12)
                .padding(.bottom, 40)
            }
        }
    }

    private func grid(_ works: [Work]) -> some View {
        LazyVGrid(columns: columns, spacing: 20) {
            ForEach(works) { work in poster(work) }
        }.padding(.horizontal, 20)
    }

    var body: some View {
        let works = filtered
        content(works)
        .navigationTitle("影视库")
        .sheet(isPresented: $directories) {
            NavigationStack {
                SourceSettings(model: model)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { directories = false } }
                    }
            }
        }
        .sheet(isPresented: $showFilters) {
            LibraryFilterSheet(model: model, active: active, apply: choose)
        }
        .sheet(isPresented: $showFacets) {
            LibraryFacetsSheet(works: scope, includeRestricted: selectingPrivate,
                               apply: { facets = $0 }, draft: facets)
        }
        .libraryPreview(model: model, file: $clip, pending: $pendingPlayback)
        .navigationDestination(isPresented: $history) { ContinuingList(model: model) }
        #if os(iOS) && DEBUG
        .navigationDestination(isPresented: $model.openExampleTitle) {
            if model.isolatedExample, let title = model.catalog.work(for: "e2") {
                LibrarySelection(model: model, original: title)
            }
        }
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                #if os(iOS)
                Button("筛选", systemImage: "line.3.horizontal.decrease.circle") { showFilters = true }
                if model.example {
                    Button("管理目录", systemImage: "folder.badge.gearshape") { directories = true }
                } else {
                    Button("管理目录", systemImage: "folder.badge.gearshape") { model.present(.sources) }
                    Button("添加目录", systemImage: "plus") { model.present(.folders(.pickSource)) }
                }
                #else
                Button("目录", systemImage: "folder") { directories = true }
                Button("筛选") { showFilters = true }
                Button("搜索", systemImage: "magnifyingglass") {
                    searchVisible.toggle()
                    if !searchVisible { query = "" }
                }
                #endif
            }
        }
        #if os(iOS)
        .searchable(text: $query, prompt: "搜索片名、文件或演员")
        .onAppear {
            guard !restored else { return }
            restored = true
            let saved = model.state.settings.lastCategory
            category = model.libraryVisibility.initial(saved)
        }
        .onChange(of: model.libraryVisibility) { _, visibility in
            facets = LibraryFacets()
            if let kind = category ?? temporary?.category, !visibility.offers(kind) { choose(nil) }
            else if let genre, !genres.contains(genre) { self.genre = nil }
        }
        .onChange(of: category) { _, value in model.state.settings.lastCategory = value == .restricted ? nil : value }
        .refreshable { await model.syncIndex() }
        #endif
    }

    private var filters: some View {
        Menu {
            Button("全部作品") { choose(nil) }
            Button("演员与类型", systemImage: "person.2") { showFacets = true }
            Button("收藏的作品", systemImage: "heart") { choose(nil); favoriteOnly = true }
            Divider()
            ForEach(Shelf.allCases.filter { shelf in model.libraryVisibility.offers(shelf) && model.catalog.works.contains { $0.category == shelf } }) { shelf in
                Button(shelf.title) { choose(nil); category = shelf }
            }
            if !genres.isEmpty {
                Menu("按类型浏览") {
                    ForEach(genres, id: \.self) { value in
                        Button(value) { choose(nil); genre = value }
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(heading).font(.title2.bold()).lineLimit(1).foregroundStyle(.primary)
                Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
            }.frame(minHeight: 40)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("shelf")
    }

    private var sortMenu: some View {
        LibrarySortMenu(model: model, ranks: $shuffleRanks) {
            let includePrivate = selectingPrivate
            let candidates = filtered.filter { includePrivate || $0.category != .restricted }
            clip = candidates.randomElement()?.next(history: model.history, choices: model.choices)?.file
        }
    }

    private func titleRow(_ work: Work) -> some View {
        NavigationLink {
            LibrarySelection(model: model, original: work, restrictVersions: active != nil)
        } label: {
            HStack(spacing: 14) {
                if let part = work.parts.first {
                    Artwork(file: part.file, url: work.posterURL, example: model.example, radius: 7, width: 54, height: 78)
                        .frame(width: 54, height: 78)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(work.title).font(.headline).lineLimit(3)
                    Text(([work.label] + Array(work.genres.prefix(2))).joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    if let next = work.next(history: model.history, choices: model.choices),
                       let played = model.history.first(where: { $0.id == next.id && $0.resume > 0 }) {
                        ProgressView(value: played.fraction).accessibilityLabel("播放进度")
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("title-" + work.id)
        #if os(iOS)
        .contextMenu { actions(work) }
        #endif
    }

    private func poster(_ work: Work, group: Int? = nil) -> some View {
        let source = group.map { String($0) + ":" + work.id } ?? work.id
        return NavigationLink {
            let detail = LibrarySelection(model: model, original: work, restrictVersions: active != nil)
            #if os(iOS)
            if reduceMotion { detail }
            else { detail.navigationTransition(.zoom(sourceID: source, in: posters)) }
            #else
            detail
            #endif
        } label: {
            if let part = work.parts.first {
                VStack(alignment: .leading, spacing: 5) {
                    Artwork(file: part.file, url: work.posterURL, example: model.example, radius: 12)
                        .aspectRatio(0.70, contentMode: .fit)
                    Text(work.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(work.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .id(source)
        .accessibilityIdentifier("poster-" + work.id)
        #if os(iOS)
        .matchedTransitionSource(id: source, in: posters)
        .contextMenu { actions(work) }
        #endif
    }

    #if os(iOS)
    @ViewBuilder private func actions(_ work: Work) -> some View {
        if let entry = work.next(history: model.history, choices: model.choices) {
            Button("播放", systemImage: "play.fill") { model.play(entry.file) }
            Button("预览 12 秒", systemImage: "play.rectangle") { clip = entry.file }
            Button("查看所在目录", systemImage: "folder") { model.locateLibraryFile(entry.file) }
            Button("显示简介", systemImage: "info.circle") {
                model.area = .drive
                model.path.append(.detail(entry.file))
            }
        }
        Button(model.favoriteIDs.contains(work.id) ? L("取消收藏") : L("收藏"), systemImage: "heart") { model.toggleWork(work.id) }
        if !model.example && work.metadata?.provider != .personal {
            Button("配对与海报", systemImage: "photo") { model.present(.metadata(work)) }
        }
    }
    #endif

    private var empty: some View {
        VStack(spacing: 15) {
            Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
            Text(model.libraryFolders.isEmpty ? L("添加影视目录") : L("没有符合条件的作品")).font(.title3.bold())
            if model.state.settings.browsing.hiddenCategories?.isEmpty == false && !model.libraryFolders.isEmpty {
                NavigationLink("显示的分类") { LibraryDisplaySettings(model: model) }
            }
            if model.libraryFolders.isEmpty {
                Text("选择云盘里的文件夹，自动整理电影和分集。").font(.subheadline).foregroundStyle(.secondary)
                Button("添加目录") {
                    #if os(iOS)
                    if model.native != nil { model.present(.folders(.pickSource)); return }
                    #endif
                    directories = true
                }.primaryActionStyle()
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 70)
    }
}

extension Workspace {
    func locateLibraryFile(_ item: CloudItem) {
        #if os(iOS)
        if let native { native.locate(item); return }
        #endif
        path = (index?.path(item) ?? []).map(Place.folder)
        area = .drive
    }

    func toggleWork(_ id: String) {
        if !favoriteIDs.insert(id).inserted { favoriteIDs.remove(id) }
    }
}
