import SwiftUI
import Foundation

struct ShareCenter: View {
    @ObservedObject var model: Workspace
    @State private var section = 0
    @State private var records = [ShareLink]()
    @State private var loading = false
    @State private var revoking: ShareLink?
    @State private var error: String?

    private var links: [ShareLink] {
        model.example ? model.sampleCloud.records(owned: section == 0) : records
    }

    var body: some View {
        List {
            Picker("分享类型", selection: $section) {
                Text("我创建的").tag(0)
                Text("关注").tag(1)
                Text("更新").tag(2)
            }.pickerStyle(.segmented)
            Button("打开分享链接", systemImage: "link") { model.openShare() }
            #if os(iOS)
            if section != 0, let services = model.native {
                NavigationLink { FollowSettings(model: model, controller: services.follows) }
                    label: { Label("本机追更", systemImage: "bell.badge") }
            }
            #endif
            if let error { Text(error).foregroundStyle(.red) }
            if loading { ProgressView() }
            if links.isEmpty && !loading {
                #if os(iOS)
                ContentUnavailableView("暂无分享", systemImage: "square.and.arrow.up")
                #else
                Text("暂无分享").foregroundStyle(.secondary)
                #endif
            }
            ForEach(links) { link in
                HStack {
                    Button {
                        model.openShare(model.example ? link.id : link.text, code: link.code)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(link.title).lineLimit(2)
                            #if os(iOS)
                            if let created = link.created { Text(created, style: .date).foregroundStyle(.secondary).font(.caption) }
                            #endif
                            if section == 0 {
                                HStack {
                                    Label(String(link.views), systemImage: "eye")
                                    Label(String(link.saves), systemImage: "square.and.arrow.down")
                                }.foregroundStyle(.secondary).font(.footnote)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Menu {
                        #if os(iOS)
                        if !model.example {
                            ShareLinkButton(text: link.text)
                            Button("拷贝链接", systemImage: "doc.on.doc") { UIPasteboard.general.string = link.text }
                        }
                        #endif
                        Button(section == 0 ? L("取消分享") : L("取消关注"), role: .destructive) { revoking = link }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }.accessibilityLabel("更多")
                }
            }
        }
        .navigationTitle("分享")
        #if os(iOS)
        .task(id: section) { records = []; await reload() }
        .refreshable { await reload() }
        .alert(section == 0 ? L("取消分享？") : L("取消关注？"),
                            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            presenting: revoking) { link in
            Button("取消", role: .cancel) {}
            Button(section == 0 ? L("取消分享") : L("取消关注"), role: .destructive) {
                let wasMine = section == 0
                if model.example {
                    model.sampleCloud.revoke(link.id, owned: wasMine)
                    return
                }
                Task {
                    guard let client = model.native?.client else { return }
                    do {
                        if wasMine { try await client.mutate(.revokeShare, ids: [link.id]) }
                        else { try await client.unfollow(link.id) }
                        await reload()
                    } catch { self.error = error.localizedDescription }
                }
            }
        } message: { link in Text(link.title) }
        #else
        .alert(section == 0 ? L("取消分享？") : L("取消关注？"),
               isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })) {
            Button("取消", role: .cancel) {}
            Button(section == 0 ? L("取消分享") : L("取消关注"), role: .destructive) {
                if let revoking { model.sampleCloud.revoke(revoking.id, owned: section == 0) }
            }
        } message: { Text(revoking?.title ?? "") }
        #endif
    }

    #if os(iOS)
    private func reload() async {
        guard let client = model.native?.client else { return }
        let current = section
        loading = true
        error = nil
        defer { if current == section { loading = false } }
        do {
            let results: [ShareLink]
            if current == 0 { results = try await client.shares() }
            else { results = try await client.followed(updates: current == 2) }
            if current == section && !Task.isCancelled { records = results }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    #endif
}

#if os(iOS)
struct ShareLinkButton: View {
    let text: String
    var body: some View { SwiftUI.ShareLink(item: text) { Label("共享", systemImage: "square.and.arrow.up") } }
}

#endif

struct ShareComposer: View {
    @ObservedObject var model: Workspace
    let items: [CloudItem]
    @State private var protect = true
    @State private var days = 7
    @State private var result: ShareLink?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            if let result {
                Section("已创建分享") {
                    if model.example {
                        LabeledContent("分享 ID", value: result.id)
                        if !result.code.isEmpty { LabeledContent("提取码", value: result.code) }
                        Text("仅在当前示例空间中有效。").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        #if os(iOS)
                        Text(result.url).textSelection(.enabled)
                        if !result.code.isEmpty { LabeledContent("提取码", value: result.code).textSelection(.enabled) }
                        ShareLinkButton(text: result.text)
                        Button("拷贝链接和提取码") { UIPasteboard.general.string = result.text }
                        #endif
                    }
                }
            } else {
                Section {
                    Picker("有效期", selection: $days) {
                        Text("1 天").tag(1)
                        Text("7 天").tag(7)
                        Text("30 天").tag(30)
                        Text("永久").tag(-1)
                    }
                    Toggle("需要提取码", isOn: $protect)
                } footer: {
                    if model.example { Text("仅在当前示例空间中有效。") }
                    else if !protect { Text("任何获得公开链接的人都可以访问所选项目。") }
                }
                Section("所选项目") {
                    ForEach(items) { item in Label(item.name, systemImage: item.kind.symbol).lineLimit(2) }
                }
                Button("创建分享链接") {
                    error = nil
                    if model.example {
                        do { result = try model.sampleCloud.create(items, index: model.index, protected: protect, days: days) }
                        catch { self.error = error.localizedDescription }
                        return
                    }
                    #if os(iOS)
                    guard let client = model.native?.client else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do { result = try await client.createShare(items.map(\.id), days: days, protected: protect) }
                        catch { self.error = error.localizedDescription }
                    }
                    #endif
                }.disabled(busy)
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("分享")
        #if os(iOS)
        .interactiveDismissDisabled(busy)
        #endif
    }
}

struct ReceiveShare: View {
    @ObservedObject var model: Workspace
    @State private var link: String
    @State private var code = ""
    @State private var opened: OpenShare?
    @State private var selected = Set<String>()
    @State private var picking = false
    @State private var followed = false
    @State private var message: String?
    @State private var error: String?
    @State private var busy = false

    #if os(iOS)
    init(model: Workspace, reopened: OpenShare) {
        self.model = model
        onSaved = nil
        _link = State(initialValue: reopened.id)
        _code = State(initialValue: reopened.code)
        _opened = State(initialValue: reopened)
    }
    #endif

    let onSaved: (() -> Void)?
    init(model: Workspace, link: String, initialCode: String = "", onSaved: (() -> Void)? = nil) {
        self.onSaved = onSaved
        self.model = model
        _link = State(initialValue: link)
        _code = State(initialValue: initialCode.nonempty ?? (try? ShareAddress(link).code) ?? "")
    }

    var body: some View {
        List {
            if let opened {
                Section {
                    Button("打开其他分享", systemImage: "link") { reset() }
                    if !opened.parents.isEmpty {
                        Button("上一级", systemImage: "arrow.turn.up.left") {
                            load(opened, path: Array(opened.parents.dropLast()))
                        }
                    }
                    Button(followed ? L("已关注") : L("关注更新"), systemImage: followed ? "checkmark" : "bell") {
                        if model.example { model.sampleCloud.follow(opened.id); followed = true; return }
                        #if os(iOS)
                        perform { client in try await client.follow(opened); followed = true }
                        #endif
                    }.disabled(followed)
                    #if os(iOS)
                    if let services = model.native { WatchShareButton(controller: services.follows, opened: opened) }
                    #endif
                }
                Section {
                    ForEach(opened.files) { file in
                        HStack(spacing: 10) {
                            let checked = selected.contains(file.id)
                            Button {
                                if checked { selected.remove(file.id) } else { selected.insert(file.id) }
                            } label: {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle").frame(width: 36, height: 44)
                            }.buttonStyle(.borderless).accessibilityLabel(checked ? L("取消选择") : L("选择"))
                            if file.folder {
                                Button { load(opened, path: opened.parents + [file]) } label: {
                                    FileCell(model: model, file: file, tile: false, selection: nil)
                                }.buttonStyle(.plain)
                            } else {
                                NavigationLink {
                                    SharedFileScreen(model: model, share: opened, file: file) {
                                        selected.remove(file.id)
                                        onSaved?()
                                    }
                                } label: {
                                    FileCell(model: model, file: file, tile: false, selection: nil)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(opened.parents.last?.name ?? L("分享内容"))
                        Spacer()
                        Button(selected.count == opened.files.count ? L("取消全选") : L("全选")) {
                            selected = selected.count == opened.files.count ? [] : Set(opened.files.map(\.id))
                        }
                    }
                }
            } else {
                Section("分享链接") {
                    if model.example {
                        Button("打开示例分享") { link = SampleCloud.sharedID; code = ""; open() }
                    }
                    #if os(iOS)
                    TextField("粘贴链接或分享 ID", text: $link, axis: .vertical).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().lineLimit(1...5)
                    TextField("提取码（可选）", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
                    #else
                    TextField("分享 ID", text: $link)
                    TextField("提取码（可选）", text: $code)
                    #endif
                    Button("打开") { open() }.disabled(link.trimmed.isEmpty)
                    if model.example { Text("仅在当前示例空间中有效。").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if busy { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .disabled(busy)
        .navigationTitle("打开分享")
        .safeAreaInset(edge: .bottom) {
            if opened != nil {
                Button { picking = true } label: {
                    Text(L("转存到云盘") + " (\(selected.count))").frame(maxWidth: .infinity)
                }.disabled(selected.isEmpty || busy).primaryActionStyle().controlSize(.large).padding().background(.bar)
            }
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                CloudDestination(model: model, title: L("转存到这里")) { destination in
                    picking = false
                    guard let opened else { return }
                    if model.example {
                        do {
                            try model.saveSample(opened, selected: selected, destination: destination)
                            selected.removeAll()
                            error = nil
                            message = L("已转存到") + " " + destination.name
                        } catch { self.error = error.localizedDescription }
                        return
                    }
                    #if os(iOS)
                    let ids = Array(selected)
                    perform { client in
                        try await client.saveShare(opened, ids: ids, to: destination.id)
                        onSaved?()
                        selected.removeAll()
                        message = L("已转存到") + " " + destination.name
                        model.native?.didChangeFiles(also: [destination.id])
                    }
                    #endif
                }
            }
        }
    }

    private func open() {
        if model.example {
            do {
                opened = try model.sampleCloud.open(link, code: code)
                followed = model.sampleCloud.isFollowing(link.trimmed)
                error = nil
            } catch { self.error = error.localizedDescription }
            return
        }
        #if os(iOS)
        perform { client in opened = try await client.openShare(link, code: code) }
        #endif
    }

    private func reset() {
        link = ""; code = ""; opened = nil; followed = false; selected.removeAll()
        error = nil; message = nil
    }

    private func load(_ share: OpenShare, path: [CloudItem]) {
        if model.example {
            do {
                opened = try model.sampleCloud.open(share.id, code: share.code, path: path)
                selected.removeAll()
                error = nil
                message = nil
            } catch { self.error = error.localizedDescription }
            return
        }
        #if os(iOS)
        perform { client in
            opened = try await client.shareFolder(share, path: path)
            selected.removeAll()
        }
        #endif
    }

    #if os(iOS)
    private func perform(_ action: @escaping @MainActor (PikPakClient) async throws -> Void) {
        guard !busy, let client = model.native?.client else { return }
        busy = true
        message = nil
        error = nil
        Task {
            defer { busy = false }
            do { try await action(client) }
            catch { self.error = error.localizedDescription }
        }
    }
    #endif
}
