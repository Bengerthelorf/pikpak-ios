#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct ProviderSettings: View {
    @ObservedObject var model: Workspace
    var selectedSource = ""
    @State private var sourceQuery = ""
    @State private var sampleTest: Task<Void, Never>?
    @State private var draft = ServiceKeys()
    @State private var editor: RuleDraft?
    @State private var message: String?
    @State private var importing = false
    @State private var requesting: CatalogRule?
    @State private var busy = false
    @State private var initialized = false
    @Environment(\.dismiss) private var dismiss

    private var rules: [CatalogRule] { model.native?.matches.rules ?? [] }
    private var visibleRules: [CatalogRule] {
        rules.filter { rule in
            (!rule.restricted || draft.adultEnabled) && (sourceQuery.trimmed.isEmpty ||
                [rule.id, rule.name, rule.base.host ?? ""].contains { $0.localizedStandardContains(sourceQuery.trimmed) })
        }
    }
    private var samples: [CatalogRule] {
        visibleRules.filter { draft.enabledRules.contains($0.consentKey) && $0.sample != nil && $0.expected != nil }
    }
    private struct RuleDraft: Identifiable {
        var id = UUID()
        var text: String
    }
    private var validAddress: Bool {
        draft.metaTube.trimmed.isEmpty || MetadataServices.resource(draft.metaTube) != nil
    }

    var body: some View {
        Form {
            Section {
                Toggle("启用 TMDB", isOn: Binding(
                    get: { draft.tmdbEnabled ?? true },
                    set: { draft.tmdbEnabled = $0 }
                ))
                if draft.tmdbEnabled != false && !MetadataServices.bundledTMDB.isEmpty {
                    LabeledContent("当前凭据") {
                        if draft.tmdb.trimmed.isEmpty { Text("应用内置") }
                        else { Text("个人凭据") }
                    }
                }
                SecureField("API Read Access Token", text: $draft.tmdb).autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .disabled(draft.tmdbEnabled == false)
                Link("获取 TMDB 凭据", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
            } header: { Text("TMDB") } footer: {
                if MetadataServices.bundledTMDB.isEmpty {
                    Text("填写自己的 TMDB 读取令牌或 API 密钥。个人凭据保存在钥匙串中。")
                } else {
                    Text("留空使用应用内置凭据。填写个人读取令牌或 API 密钥后优先使用个人凭据。")
                }
            }
            Section {
                Toggle("启用成人影片资料", isOn: $draft.adultEnabled)
                if draft.adultEnabled {
                    #if canImport(CMetaTube)
                    NavigationLink("本机 MetaTube") { EmbeddedSourceSettings(keys: $draft, initialQuery: sourceQuery) }
                    #endif
                    TextField("MetaTube HTTPS 地址", text: $draft.metaTube).keyboardType(.URL)
                    SecureField("MetaTube 令牌（可选）", text: $draft.metaTubeToken)
                    SecureField("ThePornDB 令牌", text: $draft.pornDBToken)
                    if !validAddress { Text("请输入有效的 HTTPS 地址。").foregroundStyle(.red) }
                }
            } footer: {
                Text("成人影片目录不会自动请求公开影视或弹幕服务。开启后仍需单独选择来源。")
            }.autocorrectionDisabled().textInputAutocapitalization(.never)
            Section {
                Toggle("并行查询来源", isOn: $draft.querySitesTogether)
                Picker("资料库并发数", selection: $draft.libraryLimit) {
                    ForEach(ServiceKeys.libraryLimits, id: \.self) { count in Text(String(count)).tag(count) }
                }
            } header: { Text("配对速度") } footer: {
                Text("并行查询会将同一片名或编号同时发给最多三个已启用的本机来源。关闭后按顺序查询。并发数限制整个影视库对 MetaTube 和本机来源的请求总数。")
            }
            Section {
                ForEach(visibleRules) { rule in
                    HStack {
                        Button { editor = RuleDraft(text: rule.raw) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(rule.name)
                                Text(rule.base.host ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                        Spacer()
                        Toggle(rule.name, isOn: Binding(get: { draft.enabledRules.contains(rule.consentKey) }, set: { on in
                            if on { requesting = rule } else { draft.enabledRules.remove(rule.consentKey) }
                        })).labelsHidden()
                    }
                    .contextMenu {
                        Button("编辑", systemImage: "pencil") { editor = RuleDraft(text: rule.raw) }
                        SwiftUI.ShareLink(item: rule.raw) { Label("导出 JSON", systemImage: "square.and.arrow.up") }
                        if draft.enabledRules.contains(rule.consentKey) && rule.sample != nil {
                            Button("测试样本", systemImage: "checkmark.circle") { test([rule]) }
                        }
                        if model.state.localRules.contains(rule.raw) {
                            Button("移除自定义规则", systemImage: "trash", role: .destructive) {
                                draft.enabledRules.remove(rule.consentKey)
                                model.state.localRules.removeAll { $0 == rule.raw }
                                model.native?.matches.cancel()
                            }
                        }
                    }
                }
                Button("添加 JSON 来源", systemImage: "plus") { editor = RuleDraft(text: "") }
                Button("从文件导入", systemImage: "doc") { importing = true }
                if busy {
                    HStack {
                        ProgressView()
                        Button("停止测试") { sampleTest?.cancel() }
                    }
                } else if !samples.isEmpty {
                    Button("测试已启用的来源") { test(samples) }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("本机来源") } footer: {
                Text("规则只描述请求与字段。更改内容后需重新授权。长按来源可使用规则中的样本测试，不会发送云盘文件名。")
            }
        }
        .navigationTitle("资料来源")
        .searchable(text: $sourceQuery, prompt: "搜索名称或域名")
        .onAppear {
            if !initialized {
                draft = model.native?.keys ?? ServiceKeys()
                sourceQuery = selectedSource
                initialized = true
            }
        }
        .onChange(of: draft.enabledRules) { _, _ in sampleTest?.cancel() }
        .onChange(of: draft.adultEnabled) { _, _ in sampleTest?.cancel() }
        .onDisappear { sampleTest?.cancel() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do {
                        draft.tmdb = draft.tmdb.trimmed
                        draft.metaTube = draft.metaTube.trimmed
                        draft.metaTubeToken = draft.metaTubeToken.trimmed
                        draft.pornDBToken = draft.pornDBToken.trimmed
                        if !draft.adultEnabled {
                            draft.enabledRules.subtract(rules.filter(\.restricted).map(\.consentKey))
                            draft.enabledRules.subtract((LocalSource.movies + [.portraits]).map(\.consentKey))
                        }
                        try model.native?.saveKeys(draft)
                        dismiss()
                    } catch { message = error.localizedDescription }
                }.disabled(!validAddress)
            }
        }
        .confirmationDialog("允许向此来源发送查询？",
                            isPresented: Binding(get: { requesting != nil }, set: { if !$0 { requesting = nil } }),
                            titleVisibility: .visible, presenting: requesting) { rule in
            Button("允许") { draft.enabledRules.insert(rule.consentKey) }
            Button("取消", role: .cancel) {}
        } message: { rule in Text(rule.base.absoluteString + "\n" + L("该站点将收到用于配对的片名或作品编号。")) }
        .sheet(item: $editor) { draft in
            RuleEditor(model: model, text: draft.text)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard try ContentID.length(url) <= 64 << 10 else { throw PikError.oversized }
                editor = RuleDraft(text: try String(contentsOf: url, encoding: .utf8))
            } catch { message = error.localizedDescription }
        }
    }

    private func test(_ selection: [CatalogRule]) {
        guard !busy, !selection.isEmpty else { return }
        busy = true
        message = nil
        sampleTest = Task {
            defer { busy = false; sampleTest = nil }
            var notes = [String]()
            for rule in selection {
                guard !Task.isCancelled, draft.enabledRules.contains(rule.consentKey),
                      !rule.restricted || draft.adultEnabled, let term = rule.sample, let expected = rule.expected else { return }
                do {
                    let results = try await rule.search(term, http: HTTPClient.shared)
                    try Task.checkCancellation()
                    guard let match = MetadataServices.unique(results, title: expected, year: nil) else { throw PikError.unavailable }
                    let record = try await rule.details(id: String(match.key.split(separator: "/").last ?? ""), http: HTTPClient.shared)
                    try Task.checkCancellation()
                    guard ScreenTitle.normalize(record.code ?? "") == ScreenTitle.normalize(expected) else { throw PikError.malformed }
                    notes.append(rule.name + " · " + L("测试通过"))
                } catch {
                    if Task.isCancelled { return }
                    notes.append(rule.name + " · " + error.localizedDescription)
                }
                message = notes.joined(separator: "\n")
            }
        }
    }
}

private struct RuleEditor: View {
    @ObservedObject var model: Workspace
    @State var text: String
    @State private var error: String?
    @State private var candidate: CatalogRule?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack {
                if let error { Text(error).foregroundStyle(.red) }
                TextEditor(text: $text).font(.footnote.monospaced()).autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Text("\(text.utf8.count) / 65536").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }.padding()
            .navigationTitle("编辑 JSON 规则").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("检查") {
                        do { candidate = try CatalogRule(text) }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            .confirmationDialog("保存来源规则？",
                                isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }),
                                titleVisibility: .visible, presenting: candidate) { value in
                Button("保存") {
                    var entries = model.state.localRules.filter { (try? CatalogRule($0).id) != value.id }
                    guard entries.count < 64 else { error = PikError.oversized.localizedDescription; return }
                    entries.append(value.raw)
                    model.state.localRules = entries
                    model.native?.matches.cancel()
                    dismiss()
                }
            } message: { rule in
                Text(rule.name + " · " + rule.id + "\n" + rule.base.absoluteString + "\n" + L("将替换相同 ID 的来源。"))
            }
        }
    }
}
#endif
