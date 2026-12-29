#if os(iOS)
import SwiftUI

struct SyncSettings: View {
    @ObservedObject var model: Workspace
    @ObservedObject var manager: SyncManager
    @State private var usePassword = true
    @State private var password = ""
    @State private var confirmation = ""
    @State private var plain = false
    @State private var disconnect = false
    @State private var allowKeys = false
    private var selection: Set<SyncArea> { model.syncState.selected }
    private var wantsPassword: Bool { manager.mode == .encrypted || (manager.mode == .absent && usePassword) }
    private var valid: Bool {
        if selection.isEmpty { return false }
        if !wantsPassword { return true }
        if manager.mode == .absent { return password.count >= 10 && password == confirmation }
        return !password.isEmpty
    }

    var body: some View {
        Form {
            if manager.busy {
                Section {
                    ProgressView(manager.message ?? L("正在同步"))
                    Button("取消", role: .cancel) { manager.cancel() }
                }
            }
            if let outcome = manager.outcome {
                Section { Text(outcome).foregroundStyle(.secondary) }
            }
            if let error = manager.error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            Group {
                if manager.connected { status } else { setup }
                scope
                if manager.connected {
                    Section {
                        NavigationLink("冲突与历史版本") { HistoryScreen(model: model, manager: manager) }
                        Button("断开同步", role: .destructive) { disconnect = true }
                    }
                }
                Section {
                    NavigationLink("从 pikpak-droid 导入") { DroidImportScreen(model: model) }
                } footer: {
                    Text("iOS 备份保存在自己的云盘根目录 .pikpak-ios 中。导入 Android 备份只读取 .pikpak-droid 内的内容。")
                }
                Section {
                    Button("清理云端备份", role: .destructive) { manager.reviewRemoval() }
                } footer: {
                    Text("先检查当前账号的 iOS 备份目录。确认之后才会移到回收站。")
                }
            }.disabled(manager.busy)
        }
        .navigationTitle("同步")
        .onChange(of: model.syncState.automatic) { manager.scheduleIfNeeded() }
        .onChange(of: model.syncState.selected) { manager.scheduleIfNeeded() }
        .onChange(of: manager.connected) { password = ""; confirmation = "" }
        .onDisappear { password = ""; confirmation = "" }
        .confirmationDialog("使用明文备份？", isPresented: $plain, titleVisibility: .visible) {
            Button("使用明文备份") { manager.connect(password: nil) }
        } message: {
            Text("能访问云盘的人可以直接读取备份。明文模式不备份服务地址与令牌。")
        }
        .confirmationDialog("同步服务地址与令牌？", isPresented: $allowKeys, titleVisibility: .visible) {
            Button("加入加密备份") { model.syncState.selected.insert(.services) }
        } message: {
            Text("将包含自填的影视资料和弹幕服务凭据。不会包含 PikPak 账号密码、登录会话或设备授权。")
        }
        .confirmationDialog("将 iOS 备份移到回收站？", isPresented: Binding(
            get: { manager.removal != nil }, set: { if !$0 { manager.removal = nil } }
        ), titleVisibility: .visible, presenting: manager.removal) { plan in
            Button("移到回收站", role: .destructive) { manager.trash(plan) }
            Button("取消", role: .cancel) { manager.removal = nil }
        } message: { plan in
            Text(removalMessage(plan))
        }
        .confirmationDialog("断开这台设备的同步？", isPresented: $disconnect, titleVisibility: .visible) {
            Button("断开同步", role: .destructive) { manager.disconnect() }
        } message: {
            Text("会移除本机保存的备份密钥，云盘中的备份将保留。下次连接加密备份需要再次输入同步密码。")
        }
    }

    private func removalMessage(_ plan: BackupRemoval) -> String {
        let mode = plan.encrypted ? L("加密备份") : L("明文备份")
        let versions = L("历史版本") + " " + String(plan.versions)
        let size = plan.bytes.map { " · " + Display.bytes($0) } ?? ""
        return "/.pikpak-ios/\n" + mode + " · " + versions + size + "\n" +
            L("将停止这台设备的自动同步，并移除本机备份密钥。所有云端版本和冲突副本都会移到回收站。设备上的资料和 Android 备份会保留。")
    }

    private var setup: some View {
        Section {
            if let mode = manager.mode {
                switch mode {
                case .absent:
                    Toggle("加密备份", isOn: $usePassword)
                case .plain: Label("已有明文备份", systemImage: "lock.open")
                case .encrypted: Label("已有加密备份", systemImage: "lock")
                }
                if wantsPassword {
                    SecureField("同步密码", text: $password)
                        .textContentType(mode == .absent ? .newPassword : .password)
                    if mode == .absent { SecureField("再次输入密码", text: $confirmation).textContentType(.newPassword) }
                }
                Button(mode == .absent ? L("创建并同步") : L("连接并同步")) {
                    if wantsPassword { manager.connect(password: password) }
                    else { plain = true }
                }.disabled(!valid)
            } else {
                Button("检查云盘中的备份") { manager.inspect() }
            }
        } header: { Text("连接备份") } footer: {
            if manager.mode == .absent && wantsPassword {
                Text("设置至少 10 个字符的密码并妥善保管。密码无法找回，换机时需要用它解锁备份。")
            } else {
                Text("连接时会合并所选内容。发生冲突时保留先同步到云盘的版本，并保存另一份供恢复。")
            }
        }
    }

    private var status: some View {
        Section {
            Label(manager.encrypted ? L("加密备份") : L("明文备份"), systemImage: manager.encrypted ? "lock.icloud" : "icloud")
            Toggle("自动同步", isOn: $model.syncState.automatic).disabled(selection.isEmpty)
            if let time = model.syncState.lastSync {
                LabeledContent("上次同步", value: time.formatted(date: .abbreviated, time: .shortened))
            }
            if model.syncState.lastConflicts > 0 {
                LabeledContent("上次冲突数", value: String(model.syncState.lastConflicts))
            }
            Button("立即同步") { manager.synchronize() }.disabled(selection.isEmpty)
        } footer: {
            Text("启用后，在打开应用或修改所选内容时自动同步。视频播放进度单独由 PikPak 保存。")
        }
    }
    private var scope: some View {
        Section {
            ForEach(SyncArea.allCases) { area in
                Toggle(isOn: Binding(get: { selection.contains(area) }, set: { enabled in
                    if !enabled {
                        model.syncState.selected.remove(area)
                        if selection.isEmpty { model.syncState.automatic = false }
                    } else if area == .services { allowKeys = true }
                    else { model.syncState.selected.insert(area) }
                })) {
                    Label(area.title, systemImage: area.symbol)
                }.disabled(area == .services && (!manager.connected || !manager.encrypted))
            }
        } header: { Text("同步范围") } footer: {
            Text("取消选择不会移除已备份的内容。服务地址与令牌仅能在连接加密备份后开启。")
        }
    }
}

private struct HistoryScreen: View {
    @ObservedObject var model: Workspace
    @ObservedObject var manager: SyncManager
    @State private var pending: BackupHistory?
    @State private var conflictsOnly = false
    private var entries: [BackupHistory] {
        manager.history.filter { model.syncState.selected.contains($0.area) && (!conflictsOnly || $0.isConflict) }
    }
    var body: some View {
        List {
            Toggle("只看冲突副本", isOn: $conflictsOnly)
            if manager.busy { ProgressView(manager.message ?? L("正在同步")) }
            if let error = manager.error { Text(error).foregroundStyle(.red) }
            if entries.isEmpty && !manager.busy {
                ContentUnavailableView("没有可恢复的版本", systemImage: "clock.arrow.circlepath")
            }
            ForEach(entries) { entry in
                Button {
                    pending = entry
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: entry.area.symbol).foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.area.title)
                            if let date = entry.file.created ?? entry.file.modified {
                                Text(date.formatted(date: .abbreviated, time: .standard))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if entry.isConflict { Text("冲突副本").font(.caption).foregroundStyle(.orange) }
                    }
                }.buttonStyle(.plain).disabled(manager.busy)
            }
        }
        .navigationTitle("冲突与历史版本")
        .onAppear { manager.loadHistory() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新", systemImage: "arrow.clockwise") { manager.loadHistory() }.disabled(manager.busy)
            }
        }
        .confirmationDialog("恢复所选版本？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { entry in
            Button("恢复并同步") { manager.synchronize(restore: entry) }
        } message: { entry in
            Text(entry.area.title + "\n" + L("会恢复该版本中的条目，保留之后新增的其他条目，并将结果同步到云盘。"))
        }
    }
}
#endif
