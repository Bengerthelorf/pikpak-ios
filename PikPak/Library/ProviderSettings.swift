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
    @State private var verification: CatalogChallenge?
    @State private var challenges = [String: CatalogChallenge]()
    @State private var results = [String: String]()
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
                if MetadataServices.bundledTMDB.isEmpty {
                    SecureField("API Read Access Token", text: $draft.tmdb).autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(draft.tmdbEnabled == false)
                    Link("获取 TMDB 凭据", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
                } else if draft.tmdbEnabled != false {
                    LabeledContent("当前凭据") { Text("应用内置") }
                }
            } header: { Text("TMDB") } footer: {
                if MetadataServices.bundledTMDB.isEmpty {
                    Text("填写自己的 TMDB 读取令牌或 API 密钥。个人凭据保存在钥匙串中。")
                }
            }
            Section {
                Toggle("启用成人影片资料", isOn: $draft.adultEnabled)
            } footer: {
                Text("成人影片目录不会自动请求公开影视或弹幕服务。开启后仍需单独选择来源。")
            }
            if draft.adultEnabled {
                #if canImport(CMetaTube)
                Section("本机来源") {
                    NavigationLink {
                        EmbeddedSourceSettings(keys: $draft, initialQuery: sourceQuery)
                    } label: {
                        Label("本机 MetaTube", systemImage: "internaldrive")
                    }
                }
                #endif
                remoteServices
            }
            jsonSources
            Section {
                Toggle("并行查询来源", isOn: $draft.querySitesTogether)
                Picker("资料库并发数", selection: $draft.libraryLimit) {
                    ForEach(ServiceKeys.libraryLimits, id: \.self) { count in Text(String(count)).tag(count) }
                }
            } header: { Text("配对速度") } footer: {
                Text("并行查询会将同一片名或编号同时发给最多三个已启用的本机来源。关闭后按顺序查询。并发数限制整个影视库对 MetaTube 和本机来源的请求总数。")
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
        .onChange(of: draft.enabledRules) { _, _ in resetResults() }
        .onChange(of: draft.adultEnabled) { _, _ in resetResults() }
        .onChange(of: model.state.localRules) { _, _ in resetResults() }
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
        .sheet(item: $verification) { request in
            if let sessions = model.native?.matches.browser {
                CatalogVerificationSheet(request: request, sessions: sessions) {
                    test(rules.filter { $0.site == request.site })
                }
            }
        }
        .alert(L("无法完成操作"), isPresented: .error($message)) { Button("好") {} } message: { Text(message ?? "") }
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

    private var remoteServices: some View {
        Section("远端服务") {
            NavigationLink {
                Form {
                    Section {
                        TextField("MetaTube HTTPS 地址", text: $draft.metaTube).keyboardType(.URL)
                        SecureField("MetaTube 令牌（可选）", text: $draft.metaTubeToken)
                    } footer: {
                        if !validAddress { Text("请输入有效的 HTTPS 地址。").foregroundStyle(.red) }
                    }
                }
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .navigationTitle("远端 MetaTube").navigationBarTitleDisplayMode(.inline)
            } label: {
                LabeledContent("远端 MetaTube", value: MetadataServices.resource(draft.metaTube.trimmed)?.host ?? L("未配置"))
            }
            NavigationLink {
                Form { SecureField("ThePornDB 令牌", text: $draft.pornDBToken) }
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .navigationTitle("ThePornDB").navigationBarTitleDisplayMode(.inline)
            } label: {
                LabeledContent("ThePornDB", value: draft.pornDBToken.trimmed.isEmpty ? L("未配置") : L("已配置"))
            }
        }
    }

    private var jsonSources: some View {
        Section {
            ForEach(visibleRules) { rule in
                sourceRow(rule)
                if let challenge = challenges[rule.id] {
                    Button("在网页中验证", systemImage: "safari") { verification = challenge }
                        .disabled(busy)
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
        } header: { Text("本机 JSON 来源") } footer: {
            Text("启用的来源会收到片名或编号。长按可编辑或测试。修改规则后需重新开启。")
        }
    }

    private func sourceRow(_ rule: CatalogRule) -> some View {
        let key = rule.consentKey
        return Toggle(isOn: Binding(get: { draft.enabledRules.contains(key) }, set: { on in
            if on { draft.enabledRules.insert(key) } else { draft.enabledRules.remove(key) }
        })) {
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.name)
                Text(rule.base.host ?? "").font(.caption).foregroundStyle(.secondary)
                if let result = results[rule.id] { Text(result).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .contextMenu {
            Button("编辑", systemImage: "pencil") { editor = RuleDraft(text: rule.raw) }
            SwiftUI.ShareLink(item: rule.raw) { Label("导出 JSON", systemImage: "square.and.arrow.up") }
            if draft.enabledRules.contains(key), rule.sample != nil {
                Button("测试样本", systemImage: "checkmark.circle") { test([rule]) }.disabled(busy)
            }
            if model.state.localRules.contains(rule.raw) {
                Button("移除自定义规则", systemImage: "trash", role: .destructive) {
                    draft.enabledRules.remove(key)
                    model.state.localRules.removeAll { $0 == rule.raw }
                    model.native?.matches.cancel()
                }
            }
        }
    }

    private func resetResults() {
        sampleTest?.cancel()
        challenges.removeAll()
        results.removeAll()
    }

    private func test(_ selection: [CatalogRule]) {
        guard !busy, !selection.isEmpty else { return }
        busy = true
        for rule in selection {
            results[rule.id] = nil
            challenges[rule.id] = nil
        }
        sampleTest = Task {
            defer { busy = false; sampleTest = nil }
            for rule in selection {
                guard !Task.isCancelled, draft.enabledRules.contains(rule.consentKey),
                      !rule.restricted || draft.adultEnabled else { return }
                do {
                    try await rule.testSample(http: HTTPClient.shared)
                    try Task.checkCancellation()
                    results[rule.id] = L("测试通过")
                } catch {
                    guard !Task.isCancelled else { return }
                    results[rule.id] = error.localizedDescription
                    challenges[rule.id] = error as? CatalogChallenge
                }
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
            .alert("保存来源规则？",
                                isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }),
                                presenting: candidate) { value in
                Button("取消", role: .cancel) {}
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
