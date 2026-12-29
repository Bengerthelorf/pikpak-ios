#if os(iOS)
import SwiftUI

struct TorrentScreen: View {
    @ObservedObject var model: Workspace
    let torrent: Torrent
    @State private var compose = false
    var body: some View {
        List {
            Section {
                Text(torrent.title).font(.headline)
                Text(torrent.hash).font(.caption.monospaced()).textSelection(.enabled)
                Button("使用磁力链接创建云下载", systemImage: "icloud.and.arrow.down") { compose = true }
                SwiftUI.ShareLink(item: torrent.magnet) { Label("共享磁力链接", systemImage: "square.and.arrow.up") }
            }
            Section("全部文件") {
                ForEach(torrent.files) { ResourceRow(resource: $0) }
            }
        }
        .navigationTitle("种子文件")
        .navigationDestination(isPresented: $compose) { TaskComposer(model: model, parent: nil, initial: torrent.magnet) }
    }
}

struct LocalArchiveScreen: View {
    @ObservedObject var model: Workspace
    let url: URL
    @State private var archive: ZIPArchive?
    @State private var selected = Set<String>()
    @State private var exporting = false
    @State private var directory: URL?
    @State private var busy = false
    @State private var failure: String?
    @State private var saved = false
    @State private var filter = ""

    private var entries: [ZIPArchive.Entry] {
        guard let archive else { return [] }
        return filter.isEmpty ? archive.entries : archive.entries.filter { $0.path.localizedStandardContains(filter) }
    }

    var body: some View {
        List {
            if busy { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.red) }
            if saved { Label("已导出到文件", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            if let archive {
                Section {
                    Button(selected.count == archive.entries.count ? L("取消全选") : L("全选")) {
                        selected = selected.count == archive.entries.count ? [] : Set(archive.entries.map(\.id))
                    }
                    ForEach(entries) { entry in
                        Button {
                            if !selected.insert(entry.id).inserted { selected.remove(entry.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                Text(entry.path).lineLimit(3).foregroundStyle(.primary)
                                Spacer()
                                Text(Display.bytes(Int64(entry.size))).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: { Text("先在应用内校验所选文件，再选择要导出的文件夹。") }
            }
        }
        .navigationTitle(url.lastPathComponent)
        .searchable(text: $filter)
        .safeAreaInset(edge: .bottom) {
            Button { extract() } label: {
                Text(L("解压并导出") + " (\(selected.count))").frame(maxWidth: .infinity)
            }.controlSize(.large).primaryActionStyle().disabled(selected.isEmpty || busy).padding().background(.bar)
        }
        .interactiveDismissDisabled(busy)
        .task {
            let source = url
            busy = true
            defer { busy = false }
            do { archive = try await Task.detached { try ZIPArchive(url: source) }.value }
            catch { failure = error.localizedDescription }
        }
        .sheet(isPresented: $exporting, onDismiss: clean) {
            if let directory {
                FolderExport(directory: directory) { success in saved = success; exporting = false }
            }
        }
    }

    private func clean() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
        self.directory = nil
    }

    private func extract() {
        guard let archive, let cache = model.native?.disk.cache else { return }
        let selection = selected
        let stem = url.deletingPathExtension().lastPathComponent
        busy = true
        failure = nil
        saved = false
        Task {
            defer { busy = false }
            do {
                directory = try await Task.detached {
                    let parent = cache.appendingPathComponent("Export/" + UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    let unpacked = try archive.extract(selection, inside: parent)
                    let final = parent.appendingPathComponent(stem.isSafeName ? stem : "Archive", isDirectory: true)
                    try FileManager.default.moveItem(at: unpacked, to: final)
                    return final
                }.value
                exporting = true
            } catch { failure = error.localizedDescription }
        }
    }
}

struct CloudArchiveScreen: View {
    @ObservedObject var model: Workspace
    let item: CloudItem
    @State private var gcid: String?
    @State private var password = ""
    @State private var path = [String]()
    @State private var entries = [ArchiveMember]()
    @State private var selected = Set<String>()
    @State private var busy = false
    @State private var error: String?
    @State private var submitted: String?
    @State private var needsPassword = false

    var body: some View {
        List {
            if !path.isEmpty {
                Button("上一级", systemImage: "arrow.turn.up.left") { path.removeLast() }
                    .disabled(busy)
                Text(path.joined(separator: "/")).font(.footnote).foregroundStyle(.secondary)
            }
            if needsPassword {
                Section("输入压缩包密码") {
                    SecureField("密码", text: $password)
                    Button("打开") { Task { await load() } }.disabled(password.isEmpty || busy)
                }
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("重试") { Task { await load() } }
                    Button("下载到离线库") { model.presented = nil; model.download([item]) }
                }
            }
            if busy { ProgressView() }
            if let submitted {
                Section("已提交解压任务") { Text(submitted).font(.caption.monospaced()).textSelection(.enabled) }
            }
            if !entries.isEmpty {
                Section {
                    Button(selected.count == entries.count ? L("取消全选") : L("全选")) {
                        selected = selected.count == entries.count ? [] : Set(entries.map(\.id))
                    }
                    ForEach(entries) { entry in
                        HStack {
                            Button { toggle(entry) } label: {
                                Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle").frame(width: 36, height: 44)
                            }.buttonStyle(.borderless).accessibilityLabel("选择")
                            Button {
                                if entry.folder { path.append(entry.name) } else { toggle(entry) }
                            } label: {
                                ResourceRow(resource: ResourceEntry(path: entry.name, bytes: entry.size, folder: entry.folder))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Button("在云端解压所选项目") { submit() }.disabled(busy || selected.isEmpty)
            }
        }
        .navigationTitle(item.name)
        .task(id: path) { await load() }
    }

    private func toggle(_ entry: ArchiveMember) {
        if !selected.insert(entry.id).inserted { selected.remove(entry.id) }
    }

    private func load() async {
        guard let client = model.native?.client else { return }
        busy = true
        error = nil
        needsPassword = false
        selected.removeAll()
        entries.removeAll()
        defer { busy = false }
        do {
            if gcid == nil { gcid = try await client.details(item.id, archive: true).archiveID }
            guard let gcid else { throw PikError.badArchive }
            let rows = try await client.archiveFiles(item.id, gcid: gcid, path: path.joined(separator: "/"), password: password)
            try Task.checkCancellation()
            entries = rows
        } catch PikError.wrongPassword { needsPassword = true }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func submit() {
        guard let client = model.native?.client, let gcid else { return }
        let members = entries.filter { selected.contains($0.id) }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                submitted = try await client.extract(members, id: item.id, gcid: gcid, password: password)
                selected = []
                model.native?.didChangeFiles()
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
