import SwiftUI
import Foundation

#if os(iOS)

struct CloudTaskSection: View {
    @ObservedObject var model: Workspace
    @State private var tasks = [CloudTask]()
    @State private var loading = false
    @State private var error: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Section {
            Button("新建云下载", systemImage: "plus") { model.newTask() }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { model.cloudRevision += 1 }
            }
            if loading { ProgressView() }
            else if tasks.isEmpty && error == nil {
                ContentUnavailableView("暂无云下载任务", systemImage: "icloud.and.arrow.down")
            }
            ForEach(tasks) { task in
                Button { model.present(.task(task)) } label: { CloudTaskRow(task: task) }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除记录", systemImage: "trash", role: .destructive) { model.requestTaskDeletion(task, files: false) }
                        if task.failed { Button("重试") { model.retryTask(task) }.tint(.blue) }
                    }
            }
        }
        .task(id: "\(model.cloudRevision)-\(phase)-\(model.area.rawValue)") {
            guard phase == .active && model.area == .transfers else { return }
            repeat {
                await reload()
                guard error == nil, tasks.contains(where: \.running), !Task.isCancelled else { break }
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            } while !Task.isCancelled
        }
    }

    private func reload() async {
        guard let client = model.native?.client else { return }
        loading = tasks.isEmpty
        defer { loading = false }
        do {
            let value = try await client.tasks()
            try Task.checkCancellation()
            tasks = value
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

#endif

struct CloudTaskRow: View {
    let task: CloudTask
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(task.name).lineLimit(2)
            if !task.complete { ProgressView(value: task.progress) }
            HStack {
                Text(task.state).foregroundStyle(task.failed ? Color.red : Color.secondary)
                if let size = task.size { Text(Display.bytes(size)) }
                Spacer()
                #if os(iOS)
                Text(task.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                #else
                Text(String(Int((task.progress * 100).rounded())) + "%").monospacedDigit()
                #endif
            }.font(.caption).foregroundStyle(.secondary)
            if !task.message.isEmpty { Text(task.message).font(.footnote).foregroundStyle(.secondary) }
        }.padding(.vertical, 4)
    }
}

#if os(iOS)
struct CloudTaskDetails: View {
    @ObservedObject var model: Workspace
    @State var task: CloudTask
    @State private var parts = [CloudTask]()
    @State private var failure: String?

    var body: some View {
        List {
            CloudTaskRow(task: task)
            if let date = task.created {
                LabeledContent("创建日期", value: date.formatted(date: .abbreviated, time: .shortened))
            }
            if task.failed { Button("重试") { model.retryTask(task) } }
            if let file = task.fileID, task.complete {
                Button("查看所在目录") {
                    model.native?.run { services, _ in
                        let details = try await services.client.details(file)
                        services.locate(details.item)
                    }
                }
            }
            if !parts.isEmpty {
                Section("包含的文件") { ForEach(parts) { CloudTaskRow(task: $0) } }
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            Section {
                Button("仅删除任务记录", role: .destructive) { model.requestTaskDeletion(task, files: false) }
                Button("删除任务和云端文件", role: .destructive) { model.requestTaskDeletion(task, files: true) }
            }
        }
        .navigationTitle("任务详情")
        .task(id: model.cloudRevision) { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        guard let client = model.native?.client else { return }
        do {
            task = try await client.task(task.id)
            parts = try await client.taskContents(task.id)
            failure = nil
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

extension Workspace {
    func requestTaskDeletion(_ task: CloudTask, files: Bool) {
        confirmation = Confirmation(title: files ? L("同时删除云端文件？") : L("删除任务记录？"),
                                    message: task.name, action: L("删除")) { [weak self] in
            self?.native?.run(L("正在删除任务")) { service, model in
                try await service.client.deleteTasks([task.id], deleteFiles: files)
                model.presented = nil
                model.cloudRevision += 1
                if files { service.didChangeFiles() }
            }
        }
    }

    func retryTask(_ task: CloudTask) {
        native?.run(L("正在重试")) { service, model in
            try await service.client.retryTask(task.id)
            model.cloudRevision += 1
        }
    }
}

#endif

struct TaskComposer: View {
    @ObservedObject var model: Workspace
    @State private var text: String
    @State private var name = ""
    @State private var target: CloudItem?
    @State private var showPicker = false
    @State private var preview: ResourceListing?
    @State private var busy = false
    @State private var failure: String?
    @State private var completed = 0
    @State private var ambiguous = false

    let onSubmitted: ((String) -> Void)?
    init(model: Workspace, parent: String?, initial: String, onSubmitted: ((String) -> Void)? = nil) {
        self.onSubmitted = onSubmitted
        self.model = model
        _text = State(initialValue: initial)
        let folder = parent.map { $0.isEmpty ? CloudItem.root : model.file($0) ?? CloudItem(id: $0, name: L("当前目录"), folder: true) }
        _target = State(initialValue: folder)
    }

    private var links: [String] {
        Incoming.links(String(text.prefix(32768))).filter { !Incoming.isShare($0) }.unique { $0 }
    }

    var body: some View {
        Form {
            Section("资源链接") {
                if model.example {
                    Button("填入示例链接") { text = SampleCloud.resource }
                }
                #if os(iOS)
                TextField("粘贴磁力或 HTTP 链接", text: $text, axis: .vertical)
                    .autocorrectionDisabled().textInputAutocapitalization(.never).lineLimit(4...9)
                #else
                TextField("粘贴磁力或 HTTP 链接", text: $text)
                #endif
                if links.count == 1 {
                    TextField("文件名（可选）", text: $name)
                    Button("预览资源") { inspect() }
                } else if !links.isEmpty { LabeledContent("任务数", value: "\(links.count)") }
            }
            Section {
                Button { showPicker = true } label: {
                    LabeledContent("保存到", value: target?.name ?? L("默认下载目录"))
                }
                if target != nil { Button("使用默认下载目录") { target = nil } }
            }
            if model.example {
                Text("仅演示任务进度，不会访问链接或下载实际文件。").font(.footnote).foregroundStyle(.secondary)
            }
            if let listing = preview {
                Section("资源内容") {
                    ForEach(listing.rows) { ResourceRow(resource: $0) }
                    if listing.incomplete { Text("服务端仅返回部分内容。").foregroundStyle(.secondary) }
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            if busy { ProgressView() }
            if completed > 0 { LabeledContent("已提交", value: String(completed)) }
            if ambiguous {
                Button("查看任务列表") { finish() }
            } else {
                Button("创建云下载") { submit() }
                    .disabled(links.isEmpty || links.count > 100 || text.count > 32768)
            }
        }
        .disabled(busy)
        #if os(iOS)
        .interactiveDismissDisabled(busy)
        #endif
        .navigationTitle("新建云下载")
        .onChange(of: text) { _, _ in preview = nil; ambiguous = false }
        .sheet(isPresented: $showPicker) {
            NavigationStack {
                CloudDestination(model: model, title: L("选取")) { folder in
                    target = folder
                    showPicker = false
                }
            }
        }
    }

    private func inspect() {
        guard let link = links.first else { return }
        if model.example {
            failure = nil
            do { preview = try model.sampleCloud.preview(link) }
            catch { failure = error.localizedDescription }
            return
        }
        #if os(iOS)
        guard let client = model.native?.client else { return }
        errorReset()
        Task {
            defer { busy = false }
            do { preview = try await client.resourcePreview(link) }
            catch { failure = error.localizedDescription }
        }
        #endif
    }
    private func errorReset() { busy = true; failure = nil; preview = nil }
    private func submit() {
        guard !busy else { return }
        if model.example {
            do {
                try model.scheduleSample(links, name: name, parent: target?.id)
                finish()
            } catch { failure = error.localizedDescription }
            return
        }
        #if os(iOS)
        guard let client = model.native?.client else { return }
        var remaining = links
        let final = remaining.count == 1 ? name : ""
        errorReset()
        Task {
            defer { busy = false }
            do {
                while let link = remaining.first {
                    try await client.offline(link, parent: target?.id, name: final)
                    onSubmitted?(link)
                    completed += 1
                    remaining.removeFirst()
                }
                finish()
            } catch {
                text = remaining.joined(separator: "\n")
                failure = error.localizedDescription
                if error as? PikError == .pending { ambiguous = true }
            }
        }
        #endif
    }
    private func finish() {
        if model.example { model.sampleRequest = nil }
        #if os(iOS)
        if !model.example {
            model.presented = nil
            model.cloudRevision += 1
        }
        #endif
        model.area = .transfers
        model.transferMode = 1
    }
}

struct ResourceRow: View {
    let resource: ResourceEntry
    var body: some View {
        HStack {
            Image(systemName: resource.folder ? "folder" : "doc").foregroundStyle(.secondary)
            Text(resource.path).font(.subheadline).lineLimit(3)
            Spacer()
            if let size = resource.bytes { Text(Display.bytes(size)).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
struct SampleTaskSection: View {
    @ObservedObject var model: Workspace
    var body: some View {
        Section {
            Button("新建云下载", systemImage: "plus") { model.newTask() }
            if model.sampleCloud.tasks.isEmpty {
                Text("没有云下载任务").foregroundStyle(.secondary)
            }
            ForEach(model.sampleCloud.tasks) { task in
                Button {
                    model.sampleRequest = SampleRequest(.status(task.id))
                } label: {
                    CloudTaskRow(task: task).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}

struct SampleTaskDetails: View {
    @ObservedObject var model: Workspace
    let task: CloudTask
    @State private var deleting = false

    var body: some View {
        List {
            CloudTaskRow(task: task)
            if task.complete, let item = model.index?.snapshot.rows[task.id] {
                Button("查看所在目录") {
                    model.sampleRequest = nil
                    model.path = (model.index?.path(item) ?? []).map(Place.folder)
                    model.area = .drive
                }
            }
            Button("仅删除任务记录", role: .destructive) { deleting = true }
        }
        .navigationTitle("任务详情")
        .alert("删除任务记录？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                model.sampleRequest = nil
                model.sampleCloud.removeTask(task.id)
            }
        } message: { Text(task.name) }
    }
}
