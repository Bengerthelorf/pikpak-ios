import SwiftUI
import Foundation

struct TransferAction: View {
    @ObservedObject var model: Workspace
    let job: TransferJob
    var inspect: (() -> Void)?
    var body: some View {
        HStack(spacing: 8) {
            Button { model.change(job) } label: {
                TransferRow(job: job, held: model.playbackPriority && job.direction == .download && job.stage == .queued,
                            accessory: inspect == nil)
            }.buttonStyle(.plain)
            #if os(iOS)
            .accessibilityHint(Text(job.actionLabel))
            #endif
            if let inspect {
                Button(action: inspect) {
                    Image(systemName: "info.circle").font(.title3)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("传输详情")
                .accessibilityIdentifier("transfer-details-" + job.item.id)
            }
        }
        #if os(iOS)
        .contextMenu {
            if let local = model.native?.transfers.localURL(job) {
                SwiftUI.ShareLink(item: local) { Label("导出文件", systemImage: "square.and.arrow.up") }
            }
            if job.stage == .queued {
                Button("移到队首", systemImage: "arrow.up.to.line") { model.prioritize(job) }
            }
            if job.stage != .complete {
                let active = job.stage.active || job.stage == .queued
                Button(job.actionLabel, systemImage: active ? "pause" : "arrow.clockwise") { model.change(job) }
            }
            if job.direction == .download {
                Button("查看所在目录", systemImage: "folder") { model.native?.locate(job.item) }
            }
            Button("移除", systemImage: "trash", role: .destructive) { model.requestRemoval(job) }
        }
        .swipeActions(edge: .leading) {
            if job.stage == .queued {
                Button("移到队首", systemImage: "arrow.up.to.line") { model.prioritize(job) }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("移除", systemImage: "trash", role: .destructive) { model.requestRemoval(job) }
        }
        #endif
    }
}

struct OfflineContents: View {
    @ObservedObject var model: Workspace
    let path: [String]
    let search: String
    var body: some View {
        let library = OfflineLibrary(jobs: model.jobs, path: path, search: search)
        if library.all.isEmpty {
            Text(search.isEmpty ? L("还没有离线文件") : L("未找到匹配的文件")).foregroundStyle(.secondary)
        } else {
            ForEach(library.folders) { folder in
                NavigationLink {
                    OfflineFolderPage(model: model, path: folder.path)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill").font(.title2).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(folder.name).lineLimit(2)
                            Text(String(folder.count) + " " + L("项") + " · " + Display.bytes(folder.bytes))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6)
                }
            }
            ForEach(library.files) { job in TransferAction(model: model, job: job) }
            #if os(iOS)
            if let native = model.native {
                Section {
                    ExportDownloads(services: native, jobs: library.all, path: path)
                }
            }
            #endif
        }
    }
}

private struct OfflineFolderPage: View {
    @ObservedObject var model: Workspace
    let path: [String]
    @State private var search = ""
    var body: some View {
        List { OfflineContents(model: model, path: path, search: search) }
            .navigationTitle(path.last ?? L("离线库"))
            .navigationBarTitleDisplayMode(.inline)
            #if os(iOS)
            .searchable(text: $search, prompt: "搜索离线文件")
            #endif
    }
}

#if os(iOS)
struct TransferSearch: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.searchable(text: $text, prompt: "搜索文件") }
        else { content }
    }
}

struct FolderScanRow: View {
    @ObservedObject var model: Workspace
    let scan: DownloadWalk
    var body: some View {
        Button { model.native?.transfers.setScan(scan.id, paused: !scan.paused) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Label(scan.title, systemImage: "folder")
                    Text(L("已添加") + " " + String(scan.added) + " " + L("项"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let failure = scan.failure { Text(failure).font(.caption).foregroundStyle(.red) }
                }
                Spacer()
                Image(systemName: scan.paused ? "play.circle" : "pause.circle").font(.title2)
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("停止扫描", role: .destructive) { model.native?.transfers.cancelScan(scan.id) }
        }
    }
}

private struct ExportDownloads: View {
    let services: NativeServices
    let jobs: [TransferJob]
    let path: [String]
    @State private var archive: OfflineExport?
    @State private var presenting = false
    @State private var preparing: Task<Void, Never>?

    var body: some View {
        Button {
            if let preparing { preparing.cancel() }
            else { prepare() }
        } label: {
            if preparing != nil {
                HStack { ProgressView(); Text("取消准备") }
            } else {
                Label("按目录导出到“文件”", systemImage: "square.and.arrow.up")
            }
        }
        .sheet(isPresented: $presenting, onDismiss: clean) {
            if let archive {
                FolderExport(directory: archive.directory) { _ in presenting = false }
                    .ignoresSafeArea()
            }
        }
        .onDisappear {
            preparing?.cancel()
            if !presenting { clean() }
        }
    }

    private func prepare() {
        let items = jobs
        let files = services.disk
        let prefix = path
        preparing = Task {
            defer { preparing = nil }
            let work = Task.detached(priority: .userInitiated) {
                try OfflineExport.prepare(items, files: files, prefix: prefix)
            }
            do {
                let output = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, !services.closed else { output.clean(); return }
                archive = output
                presenting = true
            } catch is CancellationError { }
            catch { services.report(error) }
        }
    }

    private func clean() {
        archive?.clean()
        archive = nil
    }
}
#endif
