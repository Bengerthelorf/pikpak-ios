import SwiftUI

private struct VersionChoice: Identifiable, Sendable {
    let file: CloudItem
    let value: VersionIdentity
    let saved: VersionIdentity?
    var id: String { file.id }

    static func rows(_ items: [CloudItem], catalog: Catalog, bindings: [String: LibraryBinding]) throws -> [Self] {
        var result = [Self]()
        for item in items where item.kind == .video {
            try Task.checkCancellation()
            let identity = catalog.identity(for: item, bindings: bindings)
            result.append(Self(file: item, value: identity, saved: bindings[item.id]?.identity))
        }
        return result
    }
}

struct VersionEditor: View {
    @ObservedObject var model: Workspace
    let file: CloudItem
    @State private var draft = VersionDraft()
    @State private var baseline: VersionIdentity?
    @State private var previous: VersionIdentity?
    @State private var siblings = [VersionChoice]()
    @State private var candidate: VersionChoice?
    @State private var failure: String?
    @State private var facts: String?
    @State private var reading = false
    @State private var initialized = false
    @State private var choosing = false

    private var alternatives: [VersionChoice] {
        siblings.filter { $0.value == baseline }
    }

    var body: some View {
        Form {
            Section {
                Label(file.name, systemImage: "film")
                if let bytes = file.bytes { LabeledContent("大小", value: Display.bytes(bytes)) }
                if let facts { Text(facts).font(.subheadline).foregroundStyle(.secondary) }
                else if reading { ProgressView() }
                else { Button("查看原始视频信息") { readFacts() } }
            } footer: {
                Text(previous == nil ? L("来自文件名或影视库") : L("已手动识别"))
            }
            fields
            actions
            if !alternatives.isEmpty {
                Section("同一内容的其他版本") {
                    ForEach(alternatives) { row in
                        Button {
                            close()
                            model.play(row.file)
                        } label: {
                            Label(row.file.name, systemImage: "play.circle")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .navigationTitle("片名与版本")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { initialize() }
        .task(id: file.id) { await loadSiblings() }
        .navigationDestination(isPresented: $choosing) {
            VersionChooser(rows: siblings) { row in
                choosing = false
                candidate = row
            }
        }
        .alert("绑定为同一版本？", isPresented: Binding(get: { candidate != nil },
                                                  set: { if !$0 { candidate = nil } })) {
            Button("绑定") {
                guard let row = candidate else { return }
                guard model.state.library.corrections[row.id]?.identity == row.saved else {
                    failure = PikError.stale.localizedDescription
                    return
                }
                save(row.value)
            }
            Button("取消", role: .cancel) { candidate = nil }
        } message: {
            if let row = candidate { Text(file.name + "\n→ " + row.file.name + "\n" + row.value.label) }
        }
    }

    private var fields: some View {
        Section {
            TextField("片名", text: $draft.title)
            Picker("类型", selection: $draft.kind) {
                ForEach(PartKind.allCases) { type in Text(type.title).tag(type) }
            }
            numeric("年份", text: $draft.year)
            if draft.kind.acceptsSeason { numeric("季数", text: $draft.season) }
            if draft.kind.acceptsEpisode { numeric("集数", text: $draft.episode) }
            if draft.kind == .collection { numeric("结束集数", text: $draft.last) }
        } header: {
            Text("识别信息")
        } footer: {
            if draft.identity == nil {
                Text("请输入片名。年份范围为 1800 至 2200，季数为 1 至 999，单集需填写 0 至 999 的集数。结束集数须大于起始集数。")
            } else {
                Text("仅调整片名和版本归类，云盘中的原文件保持不变。")
            }
        }
    }

    private func numeric(_ key: String, text: Binding<String>) -> some View {
        HStack {
            Text(L(key))
            Spacer()
            TextField(L(key), text: text)
                #if os(iOS)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                #endif
                .frame(maxWidth: 108)
        }
    }

    private var actions: some View {
        Section {
            Button("保存识别信息") { if let value = draft.identity { save(value) } }
                .disabled(draft.identity == nil || !initialized || draft.identity == previous)
            if !siblings.isEmpty {
                Button("绑定到其他版本", systemImage: "link") { choosing = true }
            }
            if !alternatives.isEmpty, let baseline {
                Button("单独列出此版本") { save(baseline.separated(fileID: file.id)) }
            }
            if previous != nil {
                Button("恢复自动识别") { save(nil) }
            }
        }
    }

    private func initialize() {
        guard !initialized else { return }
        initialized = true
        let bindings = model.state.library.corrections
        previous = bindings[file.id]?.identity
        let value = model.catalog.identity(for: file, bindings: bindings)
        baseline = value
        draft = VersionDraft(value)
    }

    private func loadSiblings() async {
        let bindings = model.state.library.corrections
        let catalog = model.catalog
        var rows = model.folders[file.parent] ?? model.index?.children[file.parent] ?? []
        do {
            #if os(iOS)
            if rows.isEmpty, let services = model.native {
                rows = try await services.client.files(.folder(file.parent))
            }
            #endif
            let files = FileOrder.name.sorted(rows.filter { $0.id != file.id && $0.parent == file.parent }, descending: false)
            #if os(iOS)
            let task = Task.detached { try VersionChoice.rows(files, catalog: catalog, bindings: bindings) }
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            #else
            let result = try VersionChoice.rows(files, catalog: catalog, bindings: bindings)
            #endif
            try Task.checkCancellation()
            siblings = result
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func save(_ value: VersionIdentity?) {
        do {
            if let current = model.file(file.id), current.parent != file.parent || current.kind != .video {
                throw PikError.stale
            }
            try model.state.library.setIdentity(value, for: file, expected: previous)
            if model.example { model.rebuildExample() }
            #if os(iOS)
            updateLibrary()
            #endif
            close()
        } catch { failure = error.localizedDescription }
    }

    #if os(iOS)
    private func updateLibrary() {
        if let services = model.native {
            if model.libraryFolders.isEmpty { services.persist() }
            else { services.updateLibrary() }
        }
    }
    #endif

    private func close() {
        if model.example { model.sampleRequest = nil }
        #if os(iOS)
        model.presented = nil
        #endif
    }

    private func readFacts() {
        if model.example {
            let part = model.catalog.work(for: file.id)?.parts.first { $0.id == file.id }
            facts = [part?.height.map { "\($0)p" }, part?.codec].compactMap { $0 }.joined(separator: " · ").nonempty
                ?? L("未提供原始视频信息。")
            return
        }
        #if os(iOS)
        guard let services = model.native, !reading else { return }
        reading = true
        services.run { service, _ in
            defer { reading = false }
            do {
                let details = try await service.client.details(file.id)
                try Task.checkCancellation()
                facts = details.originalDescription ?? L("未提供原始视频信息。")
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        #endif
    }
}

private struct VersionChooser: View {
    let rows: [VersionChoice]
    let choose: (VersionChoice) -> Void
    @State private var term = ""

    private var matches: [VersionChoice] {
        let text = term.trimmed.lowercased()
        guard !text.isEmpty else { return rows }
        return rows.filter { ($0.file.name + " " + $0.value.title).lowercased().contains(text) }
    }

    var body: some View {
        List {
            #if arch(wasm32)
            TextField("片名或文件名", text: $term)
            #endif
            ForEach(matches) { row in
                Button { choose(row) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.file.name).lineLimit(2)
                        Text(row.value.title + " · " + row.value.label)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!row.value.valid)
            }
        }
        .navigationTitle("绑定到其他版本")
        #if os(iOS)
        .searchable(text: $term, prompt: "片名或文件名")
        #endif
    }
}
