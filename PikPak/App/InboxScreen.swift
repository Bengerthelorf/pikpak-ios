#if os(iOS)
import SwiftUI

extension NativeServices {
    func checkInbox(manual: Bool = false) {
        guard !closed, accounts?.locked == false, let model, let root = AppGroup.container else { return }
        do {
            let packets = try PendingImport.list(in: root, account: namespace)
            model.inboxCount = packets.count
            guard model.presented == nil, !model.showingPlayer, accounts?.loginPresented != true, !model.importing else { return }
            if manual { seenImports.removeAll() }
            guard let packet = packets.first(where: { !seenImports.contains($0.id) }) else { return }
            seenImports.insert(packet.id)
            model.present(.imports(packet))
        } catch {
            if manual { report(error) }
        }
    }
}

struct InboxScreen: View {
    @ObservedObject var model: Workspace
    @State private var pending: PendingImport
    @State private var selected = Set<UUID>()
    @State private var target = CloudItem.root
    @State private var picking = false
    @State private var discard = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    @State private var remaining = ""
    private var links: [String] { Incoming.links(pending.text).unique { $0 } }
    private var shares: [String] { links.filter(Incoming.isShare) }
    private var downloads: [String] { links.filter { !Incoming.isShare($0) } }
    private var hasText: Bool { !pending.text.isEmpty && links.isEmpty }

    init(model: Workspace, pending: PendingImport) {
        self.model = model
        _pending = State(initialValue: pending)
        _selected = State(initialValue: Set(pending.files.map(\.id)))
    }

    var body: some View {
        List {
            Section {
                LabeledContent("账号", value: model.account?.name ?? model.native?.username ?? "")
                LabeledContent("收到时间", value: pending.created.formatted(date: .abbreviated, time: .shortened))
            } footer: { Text("待导入的内容在本机保留 7 天。关闭后可在设置中继续处理。") }
            if !shares.isEmpty {
                Section("PikPak 分享") {
                    ForEach(shares, id: \.self) { link in
                        NavigationLink {
                            ReceiveShare(model: model, link: shares.count == 1 ? pending.text : link,
                                         onSaved: { process(link) })
                        } label: { Label(link, systemImage: "link").lineLimit(2) }
                    }
                }
            }
            if !downloads.isEmpty {
                Section {
                    NavigationLink {
                        TaskComposer(model: model, parent: nil, initial: downloads.joined(separator: "\n"),
                                     onSubmitted: { process($0) })
                    } label: {
                        LabeledContent("创建云下载", value: String(downloads.count))
                    }
                }
            }
            if !pending.files.isEmpty || hasText {
                Section("上传到云盘") {
                    if hasText { Text(pending.text).lineLimit(4) }
                    ForEach(pending.files) { file in
                        Button { toggle(file) } label: {
                            HStack {
                                Image(systemName: selected.contains(file.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(file.id) ? Color.accentColor : .secondary)
                                Text(file.name).lineLimit(2).foregroundStyle(.primary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Button { picking = true } label: { LabeledContent("保存到", value: target.name) }
                    Button("加入上传队列") { enqueue() }.disabled(!hasText && selected.isEmpty)
                }
            }
            if !remaining.isEmpty { ProgressView(remaining) }
            if let error { Text(error).foregroundStyle(.red) }
            Section {
                Button("稍后处理") { model.presented = nil }
                Button("丢弃暂存内容", role: .destructive) { discard = true }
            }
        }
        .disabled(operation != nil)
        .interactiveDismissDisabled(operation != nil)
        .navigationTitle("待导入")
        .alert("丢弃这批暂存内容？", isPresented: $discard) {
            Button("取消", role: .cancel) {}
            Button("丢弃", role: .destructive) {
                do {
                    if let root = AppGroup.container { try pending.discard(in: root) }
                    model.presented = nil
                } catch { self.error = error.localizedDescription }
            }
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                DriveChooser(model: model, filter: .folder(L("选取"))) { folder in
                    target = folder
                    picking = false
                }
            }
        }
    }

    private func toggle(_ file: PendingImport.File) {
        if !selected.insert(file.id).inserted { selected.remove(file.id) }
    }

    private func process(_ link: String) {
        guard let service = model.native, !service.closed, let root = AppGroup.container else { return }
        var next = pending
        let rest = links.filter { $0 != link }
        guard rest.count != links.count else { return }
        if rest.isEmpty { next.text = "" }
        else {
            let code = (try? ShareAddress(pending.text).code) ?? ""
            next.text = rest.joined(separator: "\n")
            if !code.isEmpty && rest.filter(Incoming.isShare).count == 1 { next.text += "\npass code: " + code }
        }
        do {
            try apply(next, root: root, service: service)
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ packet: PendingImport, root: URL, service: NativeServices) throws {
        guard !service.closed, packet.scope == nil || packet.scope == service.namespace else { throw PikError.ownerChanged }
        var next = packet
        next.scope = service.namespace
        if next.empty {
            try packet.discard(in: root)
            model.presented = nil
        } else { try next.commit(in: root) }
        pending = next
    }

    private func enqueue() {
        guard operation == nil, let service = model.native, let root = AppGroup.container else { return }
        error = nil
        let folder = pending.folder(in: root)
        operation = Task {
            defer { operation = nil; remaining = "" }
            do {
                try pending.validate(in: root)
                guard !service.closed, pending.scope == nil || pending.scope == service.namespace else { throw PikError.ownerChanged }
                let uploads = pending.files.filter { selected.contains($0.id) }
                for file in uploads {
                    try Task.checkCancellation()
                    remaining = file.name
                    let source = file.url(in: folder)
                    try AppGroup.regular(source)
                    try await service.transfers.enqueueUpload(source, name: file.name, parent: target.id)
                    var next = pending
                    next.files.removeAll { $0.id == file.id }
                    try apply(next, root: root, service: service)
                    selected.remove(file.id)
                    try? FileManager.default.removeItem(at: source)
                }
                if hasText {
                    let source = folder.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: source) }
                    try AppGroup.write(Data(pending.text.utf8), to: source)
                    try await service.transfers.enqueueUpload(source, name: L("共享文本") + ".txt", parent: target.id)
                    var next = pending
                    next.text = ""
                    try apply(next, root: root, service: service)
                }
                model.area = .transfers
                model.transferMode = 0
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
