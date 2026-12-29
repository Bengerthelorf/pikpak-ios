#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct FolderBackupSettings: View {
    @ObservedObject var model: Workspace
    @ObservedObject var controller: BackupController
    @EnvironmentObject private var accounts: Accounts
    @State private var choosingSource = false
    @State private var choosingTarget = false
    @State private var choosingAlbum = false
    private var isAlbum: Bool { controller.source?.album != nil }
    @State private var enable = false
    @State private var review = false
    @State private var forget = false
    @State private var error: String?

    private func setting<T>(_ path: WritableKeyPath<BackupSchedule, T>) -> Binding<T> {
        Binding(get: { controller.plan[keyPath: path] }, set: { value in
            var plan = controller.plan
            plan[keyPath: path] = value
            controller.set(plan)
        })
    }

    private func clock(_ path: WritableKeyPath<BackupSchedule, Int>) -> Binding<Date> {
        let minutes = setting(path)
        return Binding(get: {
            let m = minutes.wrappedValue
            return Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 15, hour: m / 60, minute: m % 60)) ?? .now
        }, set: { minutes.wrappedValue = BackupSchedule.minute($0) })
    }

    var body: some View {
        Form {
            Section {
                if let source = controller.source {
                    LabeledContent(isAlbum ? L("相簿") : L("本机文件夹"), value: source.name)
                }
                Button("选取文件夹", systemImage: "folder") { choosingSource = true }
                Button("选取相簿", systemImage: "photo.on.rectangle") { choosingAlbum = true }
                Button { choosingTarget = true } label: {
                    LabeledContent("云盘目标", value: controller.plan.targetName.nonempty ?? L("选取文件夹"))
                }
                Toggle(isAlbum ? L("自动备份相簿") : L("自动备份文件夹"), isOn: Binding(get: { controller.plan.enabled }, set: { on in
                    if on { enable = true } else { setting(\.enabled).wrappedValue = false }
                }))
                .disabled(!controller.plan.enabled && (!controller.ready || accounts.requiresUnlock))
            } footer: {
                if isAlbum {
                    Text("仅上传所选相簿中已在本机的原始照片、视频和实况照片的视频部分。原件可能含位置与编辑前内容。跳过隐藏、重名或超过 256 MiB 的文件。不会下载 iCloud 原件或删除照片。")
                } else {
                    Text("只备份所选文件夹第一层的本地普通文件，跳过隐藏文件和超过 256 MiB 的文件。不会覆盖云盘同名文件，也不会删除原件。")
                }
            }
            .disabled(controller.busy)

            Section {
                Toggle("仅在无线局域网下", isOn: setting(\.wifi))
                Toggle("仅在接通电源时", isOn: setting(\.charging))
                DatePicker("开始时间", selection: clock(\.start), displayedComponents: .hourAndMinute)
                DatePicker("结束时间", selection: clock(\.end), displayedComponents: .hourAndMinute)
            } footer: {
                Text("起止时间相同表示全天。iOS 决定实际运行时间，可能错过时段。每次最多检查 1,000 个文件、上传 10 个。手动运行可忽略时段，仍遵循网络和电源限制。")
            }
            .disabled(controller.busy)

            Section {
                if controller.busy {
                    ProgressView("正在检查文件")
                    Button("停止备份", role: .destructive) { controller.cancel() }
                } else {
                    Button("立即备份") { Task { await controller.run(manual: true) } }
                        .disabled(!controller.plan.enabled || accounts.requiresUnlock)
                }
                if accounts.requiresUnlock {
                    Text("应用锁开启时，自动备份暂停。").foregroundStyle(.secondary)
                } else if controller.plan.enabled {
                    LabeledContent("后台任务", value: controller.scheduled ? L("已提交给系统") : L("未安排"))
                }
                if let message = controller.error { Text(message).foregroundStyle(.red) }
            }
            if let report = controller.report { result(report) }
            if controller.pending > 0 {
                Section {
                    Button("重新检查待核对项目") { review = true }
                } footer: {
                    Text("部分上传结果未知。请先在云盘确认。重新检查会解除暂停，下次备份只会上传目标中没有同名项目的文件。")
                }
                .disabled(controller.busy)
            }
            if controller.source != nil {
                Button("移除备份设置", role: .destructive) { forget = true }
                    .disabled(controller.busy)
            }
        }
        .navigationTitle("文件夹备份")
        .fileImporter(isPresented: $choosingSource, allowedContentTypes: [.folder]) { result in
            do { controller.pick(try result.get()) }
            catch { self.error = error.localizedDescription }
        }
        .sheet(isPresented: $choosingAlbum) { AlbumSelection(controller: controller) }
        .sheet(isPresented: $choosingTarget) {
            NavigationStack {
                DriveChooser(model: model, filter: .folder(L("选择备份位置"))) { item in
                    var plan = controller.plan
                    plan.target = item.id
                    plan.targetName = item.id.isEmpty ? L("云盘") : item.name
                    controller.set(plan)
                    choosingTarget = false
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { choosingTarget = false } }
                }
            }
        }
        .confirmationDialog(isAlbum ? L("允许自动上传这个相簿的原始文件？") : L("允许自动上传这个文件夹？"), isPresented: $enable, titleVisibility: .visible) {
            Button(isAlbum ? L("开启相簿备份") : L("开启文件夹备份")) { setting(\.enabled).wrappedValue = true }
        } message: {
            Text([controller.source?.name, "→", model.native?.username, controller.plan.targetName].compactMap { $0 }.joined(separator: " "))
        }
        .confirmationDialog("已核对云盘中的文件？", isPresented: $review, titleVisibility: .visible) {
            Button("允许重新检查") { controller.review() }
        }
        .alert("移除备份设置？", isPresented: $forget) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { controller.forget() }
        } message: {
            Text("会清除本机的备份来源和记录，已上传的文件会保留。可在系统设置中管理照片权限。")
        }
        .alert("无法完成操作", isPresented: .error($error)) { Button("好") {} } message: { Text(error ?? "") }
    }

    private func result(_ report: BackupReport) -> some View {
        Section(controller.busy ? L("本次备份") : L("上次备份")) {
            LabeledContent("时间", value: report.date.formatted(date: .abbreviated, time: .shortened))
            if !controller.busy { LabeledContent("状态", value: report.reason.title) }
            LabeledContent("已上传", value: String(report.sent))
            LabeledContent("未更改", value: String(report.unchanged))
            LabeledContent("同名冲突", value: String(report.conflicts))
            LabeledContent("已跳过", value: String(report.skipped))
            LabeledContent("延后处理", value: String(report.deferred))
            LabeledContent("待核对", value: String(report.review))
        }
    }
}

private extension BackupReason {
    var title: String {
        switch self {
        case .disabled: L("已停用")
        case .locked: L("账号已锁定")
        case .outsideWindow: L("等待备份时段")
        case .needsPower: L("等待接通电源")
        case .needsWiFi: L("等待可用的无线局域网")
        case .offline: L("等待联网")
        case .noAccess: L("请重新选取文件夹")
        case .cancelled: L("已停止")
        case .failed: L("未完成，请检查账号和目标目录。")
        case .scanned: L("已检查")
        }
    }
}
#endif
