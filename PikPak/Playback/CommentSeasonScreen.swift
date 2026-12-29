import SwiftUI

/// The person explicitly starts a title-only lookup and reviews the episode
/// map before saving it. No filenames, folder paths, or credentials are shown.
struct CommentSeasonScreen: View {
    @ObservedObject var model: Workspace
    let work: Work
    let season: Int

    @State private var title = ""
    @State private var initialized = false
    @State private var busy = false
    @State private var request: UUID?
    @State private var lastRequest: UUID?
    @State private var submitted = ""
    @State private var results = [CommentSeason]()
    @State private var resultsService: String?
    @State private var error: String?
    @State private var selection: CommentSeason?
    @State private var removing = false

    private var parts: [MediaPart] {
        work.playback(history: model.history, choices: model.choices, inSeason: season).ordered
    }
    private var serviceID: String? {
        if model.example { return "sample" }
        #if os(iOS)
        if let keys = model.native?.keys { return try? CommentService(keys: keys).identifier }
        #endif
        return nil
    }
    private var host: String {
        #if os(iOS)
        if let keys = model.native?.keys, let service = try? CommentService(keys: keys) {
            return service.endpoint.host ?? ""
        }
        #endif
        return ""
    }
    private var seasonName: String {
        season == 0 ? L("特别篇") : L("第 %@ 季").replacingOccurrences(of: "%@", with: String(season))
    }

    var body: some View {
        Form {
            if work.category.canSearchComments, let serviceID {
                let bound = model.state.notes.commentSeason(service: serviceID, work: work.id, season: season)
                Section {
                    if let bound {
                        LabeledContent("已绑定", value: bound.title)
                        if removing {
                            Button("确认解除绑定", role: .destructive) {
                                model.state.notes.bindComments(nil, service: serviceID, work: work.id, season: season)
                                removing = false
                                selection = nil
                            }
                            Button("取消") { removing = false }
                        } else {
                            Button("解除本季绑定", role: .destructive) { removing = true }
                        }
                    }
                    TextField("片名", text: $title)
                    Button("查找整季弹幕") {
                        submitted = title.trimmed
                        resultsService = serviceID
                        request = UUID()
                        removing = false
                    }
                    .disabled(title.trimmed.isEmpty || title.trimmed.count > 200 || busy)
                } header: { Text(seasonName) } footer: {
                    if model.example { Text("示例空间仅使用本机的剧集资料。") }
                    else { Text(L("只将你确认的片名发送到") + " " + host) }
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.secondary) }
                if serviceID == resultsService, results.count > 1 {
                    Section("选择匹配结果") {
                        ForEach(results) { match in
                            Button {
                                selection = match
                            } label: {
                                HStack {
                                    Text(match.title)
                                    Spacer()
                                    if selection?.id == match.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                }
                if let selected = (serviceID == resultsService ? selection : nil) ?? bound {
                    if selected != bound, results.count == 1, selected.title != submitted {
                        LabeledContent("匹配结果", value: selected.title)
                    }
                    if selected != bound, parts.count > 5 { save(selected, to: serviceID) }
                    preview(selected)
                    if selected != bound, parts.count <= 5 { save(selected, to: serviceID) }
                }
            } else {
                #if os(iOS)
                NavigationLink("配置弹幕服务") { CommentsConfiguration(model: model) }
                #endif
            }
        }
        .navigationTitle("按季绑定弹幕")
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if work.category.canSearchComments { title = work.title }
        }
        .task(id: request) { await search() }
    }

    private func save(_ selected: CommentSeason, to serviceID: String) -> some View {
        Button("绑定到本季") {
            model.state.notes.bindComments(selected, service: serviceID, work: work.id, season: season)
            removing = false
            selection = nil
            results = []
        }
    }

    private func preview(_ source: CommentSeason) -> some View {
        Section {
            ForEach(parts) { part in
                LabeledContent(part.episodeLabel, value: source.episode(for: part).map { "#" + $0 } ?? L("未匹配"))
            }
        } header: {
            Text("匹配预览")
        } footer: {
            Text("只绑定集号明确且唯一的结果。保留手动选定的单集弹幕。")
        }
    }

    private func search() async {
        guard let request, request != lastRequest, work.category.canSearchComments,
              let serviceID, serviceID == resultsService else { return }
        lastRequest = request
        busy = true
        results = []
        selection = nil
        error = nil
        defer { busy = false }
        let available = parts
        if model.example {
            if submitted == work.title, let sample = CommentSeason.sample(available, title: work.title) {
                results = [sample]
            }
        } else {
            #if os(iOS)
            guard let keys = model.native?.keys else { return }
            do {
                let api = try CommentService(keys: keys)
                let rows = try await api.search(submitted)
                try Task.checkCancellation()
                let number = season
                let task = Task.detached(priority: .userInitiated) {
                    CommentSeason.matches(rows, season: number).filter { match in
                        available.contains { match.episode(for: $0) != nil }
                    }
                }
                let values = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, self.serviceID == serviceID else { return }
                results = values
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
                return
            }
            #endif
        }
        if results.count == 1 { selection = results.first }
        if results.isEmpty { error = L("没有匹配的剧集") }
    }
}
