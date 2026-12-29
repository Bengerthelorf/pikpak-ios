#if os(iOS)
import SwiftUI

struct EditWork: View {
    @ObservedObject var model: Workspace
    let work: Work
    @State private var query = ""
    @State private var provider: MetadataProvider = .tmdb
    @State private var results = [Metadata]()
    @State private var selected: Metadata?
    @State private var name = ""
    @State private var category: Shelf?
    @State private var poster: URL?
    @State private var backdrop: URL?
    @State private var skipped = false
    @State private var searchTask: Task<Void, Never>?
    @State private var loading = false
    @State private var updated = false
    @State private var failure: String?
    @State private var challenge: CatalogChallenge?
    @State private var verifying: CatalogChallenge?
    @State private var retryResult: Metadata?
    @State private var initialized = false
    @Environment(\.dismiss) private var dismiss

    private var targetCategory: Shelf {
        work.category == .restricted ? .restricted : (category ?? work.category)
    }

    private var sources: [MetadataProvider] {
        _ = model.providerRevision
        guard let api = model.native?.matches.api else { return [] }
        return MetadataProvider.allCases.filter { api.allows($0, for: targetCategory) }
    }

    var body: some View {
        Form {
            Section {
                TextField("显示名称", text: $name)
                Picker("分类", selection: $category) {
                    Text("自动").tag(Shelf?.none)
                    ForEach(Shelf.allCases.filter { $0 != .restricted || model.native?.keys.adultEnabled == true }) {
                        Text($0.title).tag(Optional($0))
                    }
                }
                Toggle("跳过自动配对", isOn: $skipped)
            }
            search
            if let selected {
                Section {
                    Text(selected.title).font(.headline)
                    if let summary = selected.summary { Text(summary).lineLimit(5).font(.subheadline) }
                    Button("解除配对", role: .destructive) {
                        self.selected = nil
                        updated = true
                        skipped = true
                        poster = nil
                        backdrop = nil
                    }
                } header: { Text("已选资料") }
                if !selected.posters.isEmpty {
                    Section("更换海报") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 134))]) {
                            ForEach(selected.posters, id: \.self) { url in
                                Button { poster = url } label: {
                                    CachedImage(url: url).aspectRatio(0.68, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(alignment: .bottomTrailing) {
                                            if url == (poster ?? selected.posters.first) {
                                                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .blue).font(.title2).padding(5)
                                            }
                                        }
                                }.buttonStyle(.plain).accessibilityLabel("选择海报")
                            }
                        }
                        if poster != nil { Button("使用默认海报") { poster = nil } }
                    }
                }
                if selected.provider == .tmdb && targetCategory != .restricted {
                    let images = (selected.stills + selected.posters).unique { $0 }
                    if !images.isEmpty {
                        Section("详情主图") {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 230))]) {
                                ForEach(images, id: \.self) { url in
                                    Button { backdrop = url } label: {
                                        CachedImage(url: url).aspectRatio(1.68, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 9))
                                            .overlay(alignment: .bottomTrailing) {
                                                if url == (backdrop ?? selected.stills.first ?? poster ?? selected.posters.first) {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .symbolRenderingMode(.palette).foregroundStyle(.white, .blue)
                                                        .font(.title2).padding(5)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("选择主图")
                                }
                            }
                            if backdrop != nil { Button("恢复默认主图") { backdrop = nil } }
                        }
                    }
                }
            }
            Section("季集修正") {
                ForEach(work.parts) { part in
                    NavigationLink(part.file.name) { EditEpisode(model: model, part: part) }
                }
            }
        }
        .navigationTitle("编辑作品")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(loading) } }
        .onAppear {
            if !initialized {
                let value = work.parts.first.flatMap { model.state.library.corrections[$0.id] }
                name = value?.title ?? ""
                query = work.metadata?.code ?? work.title
                selected = work.metadata
                category = value?.category
                poster = work.poster
                backdrop = work.backdrop
                skipped = work.skipped
                provider = sources.first ?? .tmdb
                initialized = true
            }
        }
        .onDisappear { searchTask?.cancel() }
        .sheet(item: $verifying) { request in
            if let sessions = model.native?.matches.browser {
                CatalogVerificationSheet(request: request, sessions: sessions) { lookup(retryResult) }
            }
        }
    }

    private var search: some View {
        Section {
            NavigationLink("配置资料来源") { ProviderSettings(model: model) }
            if !sources.isEmpty {
                Picker("查询来源", selection: $provider) {
                    ForEach(sources) { Text($0.title).tag($0) }
                }
                TextField("片名或作品编号", text: $query)
                    .autocorrectionDisabled().onSubmit { lookup(nil) }
                Button("搜索") { lookup(nil) }.disabled(query.trimmed.isEmpty || loading)
                if loading { ProgressView() }
                ForEach(results) { result in
                    Button { lookup(result) } label: {
                        HStack(spacing: 10) {
                            if let image = result.posters.first {
                                CachedImage(url: image, pixels: 200).frame(width: 45, height: 66)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.title).lineLimit(2)
                                Text([result.year.map(String.init), result.category.title, result.code].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }.buttonStyle(.plain).disabled(loading)
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
                if let challenge {
                    Button("在网页中验证", systemImage: "safari") { verifying = challenge }
                }
            }
        } header: { Text("修正配对") } footer: {
            Text("搜索词只发送给所选来源。检查内容后点保存应用到本作品的各个片源。")
        }
        .onChange(of: targetCategory) { _, _ in resetSearch() }
        .onChange(of: provider) { _, _ in resetSearch() }
        .onChange(of: query) { _, _ in resetSearch() }
        .onChange(of: model.providerRevision) { _, _ in resetSearch() }
        .onChange(of: sources) { _, new in
            if !new.contains(provider) { provider = new.first ?? .tmdb }
        }
    }

    private func resetSearch() {
        searchTask?.cancel()
        results = []
        failure = nil
        challenge = nil
        retryResult = nil
    }

    private func lookup(_ result: Metadata?) {
        guard let api = model.native?.matches.api.forCategory(targetCategory), !loading,
              api.allows(result?.provider ?? provider, for: targetCategory) else { return }
        failure = nil
        challenge = nil
        loading = true
        searchTask = Task {
            defer { loading = false }
            do {
                if let result {
                    let chosen = try await api.detail(result)
                    try Task.checkCancellation()
                    selected = chosen
                    name = ""
                    category = nil
                    updated = true
                    skipped = false
                    poster = nil
                    backdrop = nil
                    results = []
                } else {
                    let matches = try await api.search(query, using: provider)
                    try Task.checkCancellation()
                    results = matches
                    if results.isEmpty { failure = L("没有匹配结果") }
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
                challenge = error as? CatalogChallenge
                retryResult = result
            }
        }
    }

    private func save() {
        model.native?.matches.cancel()
        if updated { model.native?.matches.assign(selected, to: work, in: model) }
        for part in work.parts {
            var binding = model.state.library.corrections[part.id] ?? LibraryBinding()
            binding.title = name.trimmed.nonempty
            binding.category = category
            binding.poster = poster
            binding.backdrop = backdrop
            binding.skipped = skipped
            model.state.library.corrections[part.id] = binding
        }
        model.native?.updateLibrary()
        dismiss()
    }
}

private struct EditEpisode: View {
    @ObservedObject var model: Workspace
    let part: MediaPart
    @State private var season = ""
    @State private var episode = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            Text(part.file.name)
            Section("季集修正") {
                TextField("季", text: $season).keyboardType(.numberPad)
                TextField("集", text: $episode).keyboardType(.numberPad)
            }
            Button("恢复自动识别") { season = ""; episode = "" }
        }
        .navigationTitle("编辑分集")
        .onAppear {
            let value = model.state.library.corrections[part.id]
            season = value?.season.map(String.init) ?? ""
            episode = value?.episode.map(String.init) ?? ""
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    var value = model.state.library.corrections[part.id] ?? LibraryBinding()
                    value.season = Int(season)
                    value.episode = Int(episode)
                    model.state.library.corrections[part.id] = value
                    model.native?.rebuildCatalog()
                    dismiss()
                }.disabled(!valid(season) || !valid(episode))
            }
        }
    }

    private func valid(_ text: String) -> Bool { text.isEmpty || (0...9999).contains(Int(text) ?? -1) }
}
#endif
