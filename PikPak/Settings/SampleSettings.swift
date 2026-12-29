import SwiftUI

struct SampleSync: View {
    @ObservedObject var model: Workspace
    @State private var confirming = false
    @State private var restored = false
    @State private var removing = false
    private var selected: Set<SyncArea> { model.syncState.selected }
    private var restorable: Set<SyncArea> { selected.intersection(model.sampleBackup.stored) }

    var body: some View {
        Form {
            Section {
                ForEach(SampleBackup.supported) { area in
                    Toggle(isOn: Binding(get: { selected.contains(area) }, set: { enabled in
                        if enabled { model.syncState.selected.insert(area) }
                        else { model.syncState.selected.remove(area) }
                        restored = false
                    })) {
                        Label(area.title, systemImage: area.symbol)
                    }
                }
            } header: {
                Text("同步范围")
            } footer: {
                Text("示例备份只保留在本次体验中。重新加载会清空备份。")
            }
            Section {
                Button("备份所选内容") {
                    let snapshot = model.snapshot()
                    model.sampleBackup.record(snapshot, selecting: selected)
                    restored = false
                }.disabled(selected.isEmpty)
                if !model.sampleBackup.stored.isEmpty {
                    LabeledContent("已备份", value: String(model.sampleBackup.stored.count) + " " + L("项"))
                    Button("恢复所选内容") { confirming = true }.disabled(restorable.isEmpty)
                    if restored { Label("已恢复", systemImage: "checkmark.circle") }
                    Button("清除示例备份", role: .destructive) { removing = true }
                }
            } footer: {
                Text("登录后可使用加密备份、自动同步、冲突管理和 Android 数据导入。")
            }
        }
        .navigationTitle("同步")
        .alert("清除示例备份？", isPresented: $removing) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                model.sampleBackup = SampleBackup()
                restored = false
            }
        } message: {
            Text("示例空间中的文件和设置会保留。")
        }
        .alert("恢复所选内容？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) {
                let value = model.sampleBackup.restoring(selected, over: model.snapshot())
                model.apply(value)
                restored = true
            }
        } message: {
            Text(SampleBackup.supported.filter { restorable.contains($0) }.map(\.title).joined(separator: "、"))
        }
    }
}

struct SampleStorage: View {
    @ObservedObject var model: Workspace
    @State private var removing: TransferJob?
    @State private var confirm = false
    private var saved: [TransferJob] {
        model.jobs.filter { $0.direction == .download && $0.stage == .complete }
    }

    var body: some View {
        Form {
            Section {
                TransferRatePicker(model: model)
            } footer: {
                Text("限速只影响示例下载。登录后可在此管理缓存、实时活动和传输通知。")
            }
            Section {
                LabeledContent("离线文件", value: Display.bytes(saved.reduce(Int64(0)) { $0 + max(0, $1.bytes) }))
                ForEach(saved) { job in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.item.name).lineLimit(2)
                            Text(Display.bytes(job.bytes)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("移除", role: .destructive) {
                            removing = job
                            confirm = true
                        }.buttonStyle(.borderless)
                    }
                }
                Button("打开离线库") {
                    model.transferMode = 2
                    model.area = .transfers
                }
            } header: {
                Text("离线库")
            } footer: {
                Text("云盘中的文件会保留。")
            }
        }
        .navigationTitle("下载与储存空间")
        .alert("移除离线文件？", isPresented: $confirm) {
            Button("取消", role: .cancel) { removing = nil }
            Button("移除", role: .destructive) {
                if let removing { model.jobs.removeAll { $0.id == removing.id && $0.stage == .complete } }
                removing = nil
            }
        } message: { Text(removing?.item.name ?? "") }
    }
}

struct SampleFollows: View {
    @ObservedObject var model: Workspace

    var body: some View {
        let records = model.sampleCloud.records(owned: false)
        Form {
            Section {
                if records.isEmpty { Text("还没有关注分享目录").foregroundStyle(.secondary) }
                ForEach(records) { record in
                    HStack {
                        Label(record.title, systemImage: "folder")
                        Spacer()
                        Button("取消关注") { model.sampleCloud.revoke(record.id, owned: false) }
                            .buttonStyle(.borderless)
                    }
                }
                if !model.sampleCloud.isFollowing(SampleCloud.sharedID) {
                    Button("关注示例分享") { model.sampleCloud.follow(SampleCloud.sharedID) }
                }
            } header: {
                Text("分享目录")
            } footer: {
                Text("可在分享中心查看关注的目录。示例空间不会发送系统通知。")
            }
        }.navigationTitle("追更提醒")
    }
}
