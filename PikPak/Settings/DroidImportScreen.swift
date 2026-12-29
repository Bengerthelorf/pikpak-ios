#if os(iOS)
import SwiftUI

struct DroidImportScreen: View {
    @ObservedObject var model: Workspace
    @State private var mode: VaultMode?
    @State private var password = ""
    @State private var selected = SyncConfiguration().selected
    @State private var plan: DroidPlan?
    @State private var confirm = false
    @State private var includeKeys = false
    @State private var working: Task<Void, Never>?
    @State private var problem: String?
    @State private var done: Int?
    @State private var review = [DroidDeviceReview]()
    @State private var editing: DroidDeviceReview?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let problem {
                Section { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
            }
            if working != nil {
                Section {
                    ProgressView()
                    Button("取消", role: .cancel) { stop() }
                }
            }
            Group {
                if let done {
                    Section {
                        Label("已导入本机", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        LabeledContent("已更新条目", value: String(done))
                        Button("完成") { dismiss() }
                    } footer: {
                        Text("自动同步已关闭。检查导入的内容后，可在同步设置中重新启用。")
                    }
                    suggestions(review, editable: true)
                } else if let plan {
                    proposal(plan)
                } else {
                    choose
                }
            }.disabled(working != nil)
        }
        .navigationTitle("从 Android 导入")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            if editing == nil { stop(); password = ""; plan = nil; review = [] }
        }
        .sheet(item: $editing) { item in
            if let services = model.native {
                NavigationStack {
                    deviceSettings(item, services: services)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { editing = nil }
                            }
                        }
                }
            }
        }
        .confirmationDialog("要导入服务地址与令牌吗？", isPresented: $includeKeys, titleVisibility: .visible) {
            Button("包含服务地址与令牌") { selected.insert(.services) }
        } message: {
            Text("请确认云盘备份来自自己的设备。地址与令牌会保存到本机钥匙串，明文备份中的这些信息可被直接读取。")
        }
        .confirmationDialog("将所列更改应用到本机？", isPresented: $confirm, titleVisibility: .visible) {
            Button("导入本机") { applyPlan() }
        } message: {
            Text("同一条目的本机值将被替换。此操作会关闭自动同步并保留云盘中的 Android 备份。")
        }
    }

    @ViewBuilder private var choose: some View {
        Section {
            switch mode {
            case .encrypted:
                Label("已找到加密备份", systemImage: "lock")
                SecureField("Android 同步密码", text: $password).textContentType(.password)
            case .plain:
                Label("已找到明文备份", systemImage: "lock.open")
            case .absent, nil:
                if mode == .absent { Text("当前云盘里没有 Android 备份。").foregroundStyle(.secondary) }
                Button("检查 Android 备份") { inspect() }
            }
        } footer: {
            Text("请先在 pikpak-droid 中完成同步。这里只读取当前账号 .pikpak-droid 目录中的最新数据，忽略已删除的记录。")
        }
        if mode == .plain || mode == .encrypted {
            Section("导入范围") {
                ForEach(SyncArea.allCases) { area in
                    Toggle(isOn: Binding(get: { selected.contains(area) }, set: { on in
                        if !on { selected.remove(area) }
                        else if area == .services { includeKeys = true }
                        else { selected.insert(area) }
                    })) {
                        Label(area.title, systemImage: area.symbol)
                    }
                }
            }
            if !selected.isDisjoint(with: [.playback, .library]) {
                Section {
                    if let progress = model.indexProgress {
                        LabeledContent("正在更新索引", value: String(progress))
                    } else {
                        if let index = model.index {
                            LabeledContent("索引中的项目", value: String(index.snapshot.rows.count))
                        }
                        Button("更新云盘索引") { start { _, model in await model.syncIndex() } }
                    }
                } footer: {
                    Text("播放书签和部分配对需要用文件标识匹配。首次使用时建议先更新索引。")
                }
            }
            Section {
                Button("预览更改") { previewChanges() }
                    .disabled(selected.isEmpty || (mode == .encrypted && password.isEmpty) || model.indexProgress != nil)
            }
        }
    }

    @ViewBuilder private func proposal(_ view: DroidPlan) -> some View {
        Section {
            if view.count == 0 { Text("没有需要更新的条目。") }
            ForEach(SyncArea.allCases) { area in
                if let change = view.changes[area] {
                    LabeledContent(area.title, value: String(change.records.count))
                }
            }
        } header: { Text("将更新的条目") } footer: {
            Text("只列出与本机不同的内容。不会删除本机独有的文件或设置。")
        }
        suggestions(view.deviceReview, editable: view.count == 0)
        if view.skipped > 0 {
            Section {
                LabeledContent("未匹配或不支持的条目", value: String(view.skipped))
            } footer: {
                Text("未匹配的书签或配对不会导入。可返回上一步更新索引，再检查一次。")
            }
        }
        Section {
            if view.count > 0 { Button("导入本机") { confirm = true } }
            Button("重新选择") { plan = nil; problem = nil }
        }
    }

    @ViewBuilder private func suggestions(_ entries: [DroidDeviceReview], editable: Bool) -> some View {
        if !entries.isEmpty {
            Section {
                ForEach(entries) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        if let enabled = item.enabled {
                            LabeledContent(item.kind.title, value: enabled ? L("已开启") : L("已关闭"))
                        } else { Text(item.kind.title) }
                        if !item.details.isEmpty {
                            Text(item.details.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                        }
                        if editable {
                            Button("查看本机设置") {
                                if item.kind == .sync { dismiss() }
                                else { editing = item }
                            }.buttonStyle(.borderless)
                        }
                    }
                }
            } header: {
                Text("原设备上的设置")
            } footer: {
                Text("这些选项仅供核对。导入不会自动改变本机授权、备份位置或联网选项。请在本机分别确认。")
            }
        }
    }

    @ViewBuilder private func deviceSettings(_ item: DroidDeviceReview, services: NativeServices) -> some View {
        switch item.kind {
        case .lock: PrivacySettings(model: model, service: services)
        case .documents: FilesSettings(model: model, publisher: services.files)
        case .backup: FolderBackupSettings(model: model, controller: services.folderBackup)
        case .previews: CacheOptions(model: model, warmer: services.warmer)
        case .language: AppearanceSettings(model: model)
        case .comments: CommentsConfiguration(model: model)
        case .sources: ProviderSettings(model: model)
        case .hidden:
            if model.restrictedEnabled { LibraryDisplaySettings(model: model) }
            else { ProviderSettings(model: model) }
        case .sync: EmptyView()
        }
    }

    private func inspect() {
        start { service, _ in mode = try await DroidArchive(drive: service.client).mode() }
    }

    private func previewChanges() {
        guard let mode else { return }
        let scope = selected
        let pass = mode == .encrypted ? password : nil
        start { service, model in
            defer { password = "" }
            let data = try await DroidArchive(drive: service.client).pull(expected: mode, password: pass, selected: scope)
            try Task.checkCancellation()
            guard !service.closed, service.accounts?.locked == false else { throw PikError.ownerChanged }
            let state = SyncContent(state: model.snapshot(), keys: service.keys)
            let index = model.index
            let files = model.folders.values.flatMap { $0 } + model.history.map(\.item)
            let task = Task.detached(priority: .userInitiated) {
                try data.plan(for: state, chosen: scope, index: index, known: files)
            }
            let next = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard !service.closed, service.accounts?.locked == false else { throw PikError.ownerChanged }
            plan = next
        }
    }

    private func applyPlan() {
        guard let plan, plan.count > 0 else { return }
        start { service, model in
            guard !service.backup.busy else { throw PikError.stale }
            let live = SyncContent(state: model.snapshot(), keys: service.keys)
            let content = try plan.applying(to: live)
            service.backup.cancel()
            model.syncState.automatic = false
            try service.backup.apply(content, services: service, model: model)
            try await service.flush()
            review = plan.deviceReview
            done = plan.count
            self.plan = nil
        }
    }

    private func start(_ action: @escaping @MainActor (NativeServices, Workspace) async throws -> Void) {
        guard let service = model.native, !service.closed, working == nil else { return }
        problem = nil
        working = Task {
            defer { if !Task.isCancelled { working = nil } }
            do { try await action(service, model) }
            catch {
                if !Task.isCancelled && !service.closed { problem = error.localizedDescription }
            }
        }
    }

    private func stop() { working?.cancel(); working = nil }
}
#endif
