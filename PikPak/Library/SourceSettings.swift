import SwiftUI

struct SourceSettings: View {
    @ObservedObject var model: Workspace
    @State private var removing: CloudItem?
    @State private var confirm = false

    private var available: [CloudItem] {
        let roots = Set(model.libraryFolders.map(\.id))
        let discovered = model.index?.descendants(of: "") ?? []
        let folders = discovered.filter { $0.folder && !roots.contains($0.id) }
        return ([.root] + FileOrder.name.sorted(folders, descending: false)).filter { !roots.contains($0.id) }
    }

    var body: some View {
        if model.example {
            Form {
                Section {
                    if model.libraryFolders.isEmpty {
                        Text("选择云盘里的文件夹，自动整理电影和分集。").foregroundStyle(.secondary)
                    }
                    ForEach(model.libraryFolders) { folder in
                        HStack {
                            directory(folder)
                            Spacer()
                            Button("移除", role: .destructive) {
                                removing = folder
                                confirm = true
                            }.buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("已添加的目录")
                } footer: {
                    Text("从影视库移除目录会保留云盘中的文件。")
                }
                Section {
                    NavigationLink("显示的分类") { LibraryDisplaySettings(model: model) }
                }
                if !available.isEmpty {
                    Section("添加目录") {
                        ForEach(available) { folder in
                            Button {
                                model.addLibrary(folder, open: false)
                            } label: {
                                HStack {
                                    directory(folder)
                                    Spacer()
                                    Image(systemName: "plus.circle")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("影视库目录")
            .alert("从影视库移除目录？", isPresented: $confirm) {
                Button("取消", role: .cancel) { removing = nil }
                Button("移除目录", role: .destructive) {
                    if let removing { model.removeLibrary(removing) }
                    removing = nil
                }
            } message: { Text(removing?.name ?? "") }
        }
        #if os(iOS)
        if !model.example { LibrarySources(model: model) }
        #endif
    }

    private func directory(_ folder: CloudItem) -> some View {
        let count = model.index?.descendants(of: folder.id).filter { $0.kind == .video }.count ?? 0
        return VStack(alignment: .leading, spacing: 3) {
            Label(folder.name, systemImage: "folder").lineLimit(1)
            let path = (model.index?.path(folder) ?? []).map(\.name).joined(separator: " / ")
            Text((path.isEmpty ? "" : path + " · ") + String(count) + " " + L("个视频"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minHeight: 44, alignment: .leading)
    }
}

#if os(iOS)
private struct LibrarySources: View {
    @ObservedObject var model: Workspace
    @State private var adding = false
    @State private var remove: CloudItem?
    @State private var asking = false
    @State private var matching = false

    var body: some View {
        Form {
            Section("已添加的目录") {
                ForEach(model.libraryFolders) { folder in
                    NavigationLink {
                        FolderMetadataSettings(model: model, folder: folder)
                    } label: {
                        Label(folder.name, systemImage: "folder")
                    }.swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("移除", role: .destructive) { remove = folder; asking = true }
                    }
                }
                Button("添加目录", systemImage: "plus") { adding = true }
            }
            Section {
                NavigationLink("显示的分类") { LibraryDisplaySettings(model: model) }
                Toggle("自动更新目录", isOn: $model.state.settings.autoRefresh)
                if let service = model.native {
                    NavigationLink("追更提醒") { FollowSettings(model: model, controller: service.follows) }
                }
                Button("立即更新") { model.ensureIndex() }
                if let date = model.index?.snapshot.lastSync {
                    LabeledContent("上次更新", value: date.formatted(date: .abbreviated, time: .shortened))
                }
                LibraryProgress(model: model)
            }
            Section {
                NavigationLink("资料来源") { ProviderSettings(model: model) }
                Picker("资料语言", selection: $model.state.settings.libraryLanguage) {
                    Text("简体中文").tag("zh-CN")
                    Text("繁體中文").tag("zh-TW")
                    Text("English").tag("en-US")
                    Text("日本語").tag("ja-JP")
                }
                .onChange(of: model.state.settings.libraryLanguage) { _, _ in
                    model.native?.matches.cancel()
                    model.native?.matches.automatic()
                }
                Toggle("自动配对", isOn: $model.state.settings.automaticMatches)
                    .onChange(of: model.state.settings.automaticMatches) { _, on in
                        if on { model.native?.matches.automatic() } else { model.native?.matches.cancel() }
                    }
                Button("配对未匹配的作品") { matching = true }.disabled(model.matchStatus != nil)
            } footer: {
                Text("配对时会将解析后的片名、年份或作品编号发送到目录选定的服务。未分类和跳过的作品不会自动查询。")
            }
            Section {
                Link("The Movie Database", destination: URL(string: "https://www.themoviedb.org/")!)
                Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("影视库目录")
        .sheet(isPresented: $adding) {
            NavigationStack {
                DriveChooser(model: model, filter: .folder(L("添加目录"))) { folder in
                    model.addLibrary(folder)
                    adding = false
                }
            }
        }
        .alert("从影视库移除目录？", isPresented: $asking, presenting: remove) { item in
            Button("取消", role: .cancel) {}
            Button("移除目录", role: .destructive) {
                model.removeLibrary(item)
            }
        } message: { item in Text(item.name + "\n" + L("云盘中的文件会保留。")) }
        .confirmationDialog("查询已启用的资料来源？", isPresented: $matching, titleVisibility: .visible) {
            Button("开始配对") { model.native?.matches.automatic(force: true) }
        }
    }
}

private struct FolderMetadataSettings: View {
    @ObservedObject var model: Workspace
    let folder: CloudItem
    @State private var draft = FolderPolicy()
    @State private var exclude = false
    @State private var initialized = false
    @Environment(\.dismiss) private var dismiss
    private var adult: Bool { model.native?.keys.adultEnabled == true }
    var body: some View {
        Form {
            Section("目录配对") {
                Toggle("参与自动配对", isOn: $draft.automatic)
                Picker("分类", selection: $draft.category) {
                    Text("自动").tag(Shelf?.none)
                    ForEach(Shelf.allCases.filter { $0 != .restricted || adult }) { Text($0.title).tag(Optional($0)) }
                }
            }
            Section {
                ForEach(draft.providers) { value in
                    HStack {
                        Text(value.title)
                        Spacer()
                        if model.native?.matches.api.available(value) != true { Text("未配置").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .onMove { draft.providers.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { draft.providers.remove(atOffsets: $0) }
                Menu("添加资料来源") {
                    ForEach(MetadataProvider.allCases.filter { $0 != .personal && !draft.providers.contains($0) && ($0 != .embedded || EmbeddedProviders.linked) }) { value in
                        Button(value.title) { draft.providers.append(value) }
                    }
                }
            } header: { Text("查询顺序") } footer: {
                Text("按列表顺序查询，配对成功后停止。成人影片仅使用单独授权的来源。")
            }
            Section("排除的子目录") {
                ForEach(draft.excluded.sorted(), id: \.self) { id in
                    HStack {
                        Text(model.file(id)?.name ?? id)
                        Spacer()
                        Button("移除", systemImage: "minus.circle", role: .destructive) { draft.excluded.remove(id) }.labelStyle(.iconOnly)
                    }
                }
                Button("排除子目录") { exclude = true }
            }
        }
        .navigationTitle(folder.name)
        .onAppear {
            guard !initialized else { return }
            draft = model.state.library.policies[folder.id] ?? FolderPolicy()
            initialized = true
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    model.native?.matches.cancel()
                    model.state.library.policies[folder.id] = draft
                    model.native?.updateLibrary()
                    dismiss()
                }
            }
        }
        .sheet(isPresented: $exclude) {
            NavigationStack {
                DriveChooser(model: model, start: folder, filter: .subfolder(of: folder.id), blocked: draft.excluded) { excluded in
                    draft.excluded.insert(excluded.id)
                    exclude = false
                }
            }
        }
    }
}
#endif
