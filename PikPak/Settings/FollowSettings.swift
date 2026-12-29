#if os(iOS)
import SwiftUI

struct FollowSettings: View {
    @ObservedObject var model: Workspace
    @ObservedObject var controller: FollowController
    @EnvironmentObject private var accounts: Accounts

    var body: some View {
        Form {
            Section {
                Toggle("通知我有新文件", isOn: Binding(get: { controller.routes.alerts }, set: { enabled in
                    Task { await controller.setAlerts(enabled) }
                }))
                if controller.busy {
                    ProgressView("正在检查更新")
                    Button("停止检查", role: .destructive) { controller.cancel() }
                } else {
                    Button("立即检查") { Task { await controller.run(manual: true) } }
                        .disabled(controller.routes.isEmpty)
                }
                if !controller.routes.isEmpty {
                    LabeledContent("后台任务", value: controller.scheduled ? L("已提交给系统") : L("未安排"))
                }
                if let error = controller.error { Text(error).foregroundStyle(.red) }
            } footer: {
                if accounts.requiresUnlock {
                    Text("应用锁开启时暂停后台检查。解锁后可手动检查。")
                } else {
                    Text("首次检查仅记录现有文件。iOS 决定后台检查的时间。通知只显示新增数量，不包含文件名。")
                }
            }
            Section {
                ForEach(model.libraryFolders) { source in
                    let revision = controller.routes.domains[source.id]
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: Binding(get: { controller.routes.domains[source.id] != nil },
                            set: { controller.watch(source.id, $0) })) {
                            Label(source.id.isEmpty ? L("云盘") : source.name, systemImage: "folder")
                        }
                        if let revision {
                            status(revision)
                            if let results = controller.statuses[revision], !results.additions.isEmpty {
                                NavigationLink {
                                    AddedVideos(model: model, controller: controller, revision: revision,
                                                ids: results.additions)
                                } label: { Text("查看新增视频") }
                            }
                        }
                    }
                }
                if model.libraryFolders.isEmpty {
                    NavigationLink("添加目录") { SourceSettings(model: model) }
                }
            } header: { Text("影视库目录") } footer: {
                Text("只统计所选目录里的新视频，遵循各目录的排除设置。")
            }
            Section {
                if controller.routes.shares.isEmpty {
                    Text("打开分享后，选择“追更此目录”即可在此查看。").foregroundStyle(.secondary)
                }
                ForEach(controller.routes.shares) { route in
                    NavigationLink {
                        WatchedSharePage(model: model, controller: controller, route: route)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(route.title, systemImage: "person.2").lineLimit(2)
                            status(route.revision)
                        }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("停止追更", role: .destructive) { controller.remove(route) }
                    }
                }
            } header: { Text("分享目录") } footer: {
                Text("本机追更包含子目录，独立于账号的分享关注列表。检查不完整时会保留上次的记录。")
            }
        }
        .navigationTitle("追更提醒")
    }

    @ViewBuilder
    private func status(_ rev: UUID) -> some View {
        let result = controller.statuses[rev] ?? FollowStatus()
        HStack {
            Text(result.status.title)
            if let date = result.checked { Text(date, style: .relative) }
            Spacer()
            if !result.additions.isEmpty {
                Text(L("新增 %@ 个文件").replacingOccurrences(of: "%@", with: String(result.additions.count)))
                    .foregroundStyle(.tint)
            }
        }
        .font(.footnote).foregroundStyle(.secondary)
    }
}

private extension FollowStatus.Status {
    var title: String {
        switch self {
        case .waiting: L("等待检查")
        case .current: L("已检查")
        case .incomplete: L("检查未完成")
        case .unavailable: L("目录不可用")
        }
    }
}

private struct AddedVideos: View {
    @ObservedObject var model: Workspace
    @ObservedObject var controller: FollowController
    let revision: UUID
    let ids: Set<String>
    private var videos: [CloudItem] {
        ids.compactMap { model.index?.snapshot.rows[$0] }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            if videos.count != ids.count {
                if model.indexProgress != nil { ProgressView("正在更新索引") }
                else { Button("刷新云盘索引") { model.ensureIndex() } }
            }
            ForEach(videos) { file in
                Button { model.native?.player.start(file) } label: {
                    Label(file.name, systemImage: "play.circle")
                }
            }
            if controller.statuses[revision]?.additions.isEmpty == false {
                Button("标为已读") { controller.markRead(revision) }
            }
        }
        .task { if videos.count != ids.count && model.indexProgress == nil { await model.syncIndex() } }
        .navigationTitle("新增视频")
    }
}

private struct WatchedSharePage: View {
    @ObservedObject var model: Workspace
    @ObservedObject var controller: FollowController
    let route: WatchedShare
    @State private var opened: OpenShare?
    @State private var error: String?
    var body: some View {
        Group {
            if let opened { ReceiveShare(model: model, reopened: opened) }
            else if let error { ContentUnavailableView(error, systemImage: "link.badge.plus") }
            else { ProgressView() }
        }
        .navigationTitle("分享目录")
        .task {
            guard opened == nil, let services = model.native else { return }
            do {
                let value = try await services.client.reopen(route)
                guard !services.closed, controller.routes.shares.contains(route), !Task.isCancelled else { return }
                opened = value
                controller.markRead(route.revision)
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct WatchShareButton: View {
    @ObservedObject var controller: FollowController
    let opened: OpenShare
    @State private var asking = false

    var body: some View {
        if let route = try? WatchedShare(opened) {
            let active = controller.routes.shares.contains { $0.id == route.id }
            Button(active ? L("停止追更") : L("追更此目录"), systemImage: active ? "bell.slash" : "bell.badge") {
                if active { controller.remove(route) } else { asking = true }
            }
            .confirmationDialog("在这台设备上追更此目录？", isPresented: $asking, titleVisibility: .visible) {
                Button("开始追更") { controller.watch(route) }
            } message: {
                Text("会将分享路径与提取码保存在系统钥匙串，并定期检查这个目录及子目录。可在“设置”中的“追更提醒”管理。")
            }
            if let error = controller.error { Text(error).foregroundStyle(.red).font(.footnote) }
        }
    }
}
#endif
