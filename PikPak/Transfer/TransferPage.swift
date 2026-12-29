import SwiftUI

struct TransferPage: View {
    @ObservedObject var model: Workspace
    @State private var search = ""
    @State private var inspecting: TransferJob?
    @State private var requested: TransferJob?
    private var mode: Int { model.transferMode }
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif

    @ViewBuilder private var transferPicker: some View {
        let options = Picker("传输类型", selection: $model.transferMode) {
            Text("本机").tag(0)
            Text("云下载").tag(1)
            Text("离线库").tag(2)
        }
        #if os(iOS)
        if typeSize.isAccessibilitySize { options.pickerStyle(.menu) }
        else { options.pickerStyle(.segmented) }
        #else
        options.pickerStyle(.segmented)
        #endif
    }

    @ViewBuilder private var transfers: some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            List { transferRows }
                .safeAreaBar(edge: .top) {
                    transferPicker.frame(maxWidth: 520).padding(.horizontal).padding(.vertical, 6)
                }
        } else {
            insetTransfers
        }
        #else
        insetTransfers
        #endif
    }

    private var insetTransfers: some View {
        #if os(iOS)
        List { transferRows }
            .safeAreaInset(edge: .top, spacing: 0) {
                transferPicker.frame(maxWidth: 520).padding(.horizontal).padding(.vertical, 6)
                    .frame(maxWidth: .infinity).background(.bar)
            }
        #else
        VStack(spacing: 0) {
            transferPicker.frame(maxWidth: 520).padding(.horizontal).padding(.vertical, 6)
            List { transferRows }
        }
        #endif
    }

    @ViewBuilder private var transferRows: some View {
        if mode == 0 {
            #if os(iOS)
            if !model.folderScans.isEmpty {
                Section("正在添加文件夹") {
                    ForEach(model.folderScans) { scan in
                        FolderScanRow(model: model, scan: scan)
                    }
                }
            }
            #endif
            let sections = TransferGroup.sections(model.jobs, query: search)
            if sections.isEmpty {
                Text(search.trimmed.isEmpty ? L("没有传输任务") : L("未找到匹配的文件")).foregroundStyle(.secondary)
            }
            ForEach(sections) { group in
                Section {
                    #if arch(wasm32)
                    if group.id == .queued && group.jobs.count > 1 {
                        Menu("移到队首") {
                            ForEach(group.jobs) { queued in
                                Button(queued.item.name) { model.prioritize(queued) }
                            }
                        }
                    }
                    #endif
                    ForEach(group.jobs) { job in
                        TransferAction(model: model, job: job, inspect: { inspecting = job })
                    }
                } header: { Text(group.id.title + " · " + String(group.jobs.count)) }
            }
        } else if mode == 2 {
            OfflineContents(model: model, path: [], search: search)
        } else {
            if model.example {
                SampleTaskSection(model: model)
            } else {
                #if os(iOS)
                CloudTaskSection(model: model)
                #endif
            }
        }
    }

    var body: some View {
        transfers
        .navigationTitle("传输")
        .sheet(item: $inspecting, onDismiss: {
            defer { requested = nil }
            if let requested, let latest = model.jobs.first(where: { $0.id == requested.id && $0.stage == .complete }) {
                model.change(latest)
            }
        }) { item in
            TransferDetails(model: model, item: item) { open in
                requested = open ? item : nil
                inspecting = nil
            }
        }
        .task(id: model.example && model.jobs.contains(where: { $0.stage == .queued || $0.stage.active })) {
            if model.example { await model.simulateTransfers() }
        }
        #if os(iOS)
        .modifier(TransferSearch(enabled: mode != 1, text: $search))
        .onChange(of: mode) { search = "" }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.example {
                    Button("云下载", systemImage: "plus") { model.newTask() }
                } else {
                    Menu {
                        Button("云下载", systemImage: "icloud.and.arrow.down") { model.newTask() }
                        Button("上传照片或视频", systemImage: "photo.on.rectangle") { model.uploadPhotos(to: "") }
                        Button("上传文件", systemImage: "arrow.up.doc") { model.importFiles(parent: "", folder: false) }
                        Button("上传文件夹", systemImage: "folder") { model.importFiles(parent: "", folder: true) }
                        Button("打开 ZIP 或种子文件", systemImage: "doc.zipper") { model.picker = .local; model.importing = true }
                        if mode == 0 {
                            Divider()
                            Button("全部暂停") {
                                model.folderScans.filter { !$0.paused }.forEach { model.native?.transfers.setScan($0.id, paused: true) }
                                model.jobs.filter { $0.stage.active || $0.stage == .queued }.forEach { model.native?.transfers.pause($0.id) }
                            }
                            Button("继续已暂停的传输") {
                                model.folderScans.filter { $0.paused }.forEach { model.native?.transfers.setScan($0.id, paused: false) }
                                model.jobs.filter { $0.stage == .paused }.forEach { model.native?.transfers.retry($0.id) }
                            }
                            Button("重试失败的任务") {
                                model.jobs.filter { $0.stage == .failed }.forEach { model.native?.transfers.retry($0.id) }
                            }
                            Button("清除已完成的上传记录") {
                                model.jobs.filter { $0.stage == .complete && $0.direction == .upload }.forEach { model.native?.transfers.remove($0.id) }
                            }
                        }
                    } label: { Image(systemName: "plus") }.accessibilityLabel("添加传输")
                }
            }
        }
        #else
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("添加传输", systemImage: "plus") { model.newTask() }
            }
        }
        #endif
    }
}

struct TransferRow: View {
    var job: TransferJob
    var held = false
    var accessory = true
    private var pending: Bool { job.stage == .queued || job.stage.active }
    private var status: String {
        var parts = [held ? L("播放缓冲中，稍后继续下载") : job.stage.title]
        if !accessory { parts.insert(job.direction == .download ? L("下载") : L("上传"), at: 0) }
        if job.stage.active || job.stage == .paused || (job.stage == .queued && job.bytes > 0) { parts.append(Display.bytes(job.bytes) + " / " + Display.bytes(job.total)) }
        else { parts.append(Display.bytes(job.total)) }
        if let speed = job.byteRate { parts.append(Display.bytes(speed) + "/s") }
        if let eta = job.eta { parts.append(L("剩余") + " " + eta) }
        return parts.joined(separator: " · ")
    }
    private var glyph: String {
        if accessory { return job.direction == .download ? "arrow.down.circle.fill" : "arrow.up.circle.fill" }
        switch job.stage {
        case .complete: return "checkmark.circle.fill"
        case .paused: return "play.circle.fill"
        case .failed: return "arrow.clockwise.circle"
        default: return "pause.circle.fill"
        }
    }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: glyph).font(.title2)
                .foregroundStyle(!accessory && job.stage == .complete ? Color.green : Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(job.item.name).lineLimit(2)
                if job.stage.active { ProgressView(value: job.fraction) }
                Text(status).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let message = job.message { Text(message).font(.caption).foregroundStyle(.red) }
            }
            Spacer()
            if accessory {
                Image(systemName: job.stage == .complete ? "checkmark.circle.fill" : pending ? "pause.circle" : "play.circle")
                    .foregroundStyle(job.stage == .complete ? Color.green : Color.blue)
            }
        }.padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

extension Workspace {
    #if os(iOS)
    func requestRemoval(_ job: TransferJob) {
        let offline = job.direction == .download && job.stage == .complete
        confirmation = Confirmation(title: offline ? L("移除离线文件？") : L("移除传输任务？"),
                                    message: job.item.name + "\n" + L("云盘中的文件会保留。"), action: L("移除")) { [weak self] in
            if let native = self?.native { native.transfers.remove(job.id) }
            else { self?.jobs.removeAll { $0.id == job.id } }
        }
    }
    #endif

    func prioritize(_ job: TransferJob) {
        #if os(iOS)
        if let native { native.transfers.prioritize(job.id); return }
        #endif
        guard let i = jobs.firstIndex(where: { $0.id == job.id && $0.stage == .queued }) else { return }
        let next = jobs.remove(at: i)
        jobs.append(next)
    }

    func change(_ job: TransferJob) {
        #if os(iOS)
        if let native { native.change(job); return }
        #endif
        if job.stage == .complete {
            if !job.item.kind.playable { area = .drive }
            open(job.item)
            return
        }
        if let row = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[row].stage = job.stage == .queued || job.stage.active ? .paused : .queued
            jobs[row].speed = 0
        }
    }
}
