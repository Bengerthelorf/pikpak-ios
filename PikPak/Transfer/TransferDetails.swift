import SwiftUI

/// Read by UUID so a progress update or a change of section does not
/// dismiss the sheet. Opening another viewer waits for system dismissal.
struct TransferDetails: View {
    @ObservedObject var model: Workspace
    let item: TransferJob
    let close: (Bool) -> Void

    var body: some View {
        NavigationStack {
            Form {
                if let job = model.jobs.first(where: { $0.id == item.id }) {
                    details(job)
                } else {
                    Text("这个传输任务已移除。").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("传输详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { close(false) } }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder private func details(_ job: TransferJob) -> some View {
        Section {
            Label(job.item.name, systemImage: job.direction == .download ? "arrow.down.circle" : "arrow.up.circle")
                .font(.headline)
            if job.stage.active || job.stage == .paused || (job.stage == .queued && job.bytes > 0) {
                if job.total > 0 {
                    ProgressView(value: job.fraction)
                        .accessibilityLabel("传输进度")
                }
                LabeledContent("已传输", value: Display.bytes(max(0, job.bytes)))
            }
            LabeledContent("文件大小", value: job.total > 0 || job.stage == .complete ? Display.bytes(job.total) : L("未知"))
            LabeledContent("状态", value: job.stage.title)
            if job.direction == .download, model.playbackPriority, job.stage == .queued {
                Text("播放缓冲中，稍后继续下载").foregroundStyle(.secondary)
            }
            if let message = job.message { Text(message).foregroundStyle(.red) }
        }
        Section {
            LabeledContent("传输方向", value: job.direction == .download ? L("下载") : L("上传"))
            if let speed = job.byteRate { LabeledContent("当前速度", value: Display.bytes(speed) + "/s") }
            if let eta = job.eta { LabeledContent("预计剩余时间", value: eta) }
            if !job.folderPath.isEmpty {
                LabeledContent("离线目录", value: job.folderPath.joined(separator: " / "))
            }
            #if os(iOS)
            LabeledContent("添加时间", value: job.created.formatted(date: .abbreviated, time: .shortened))
            #endif
        }
        Section {
            Button(job.actionLabel) {
                if job.stage == .complete { close(true) }
                else { model.change(job) }
            }
            .accessibilityIdentifier("transfer-primary-action")
            if job.stage == .queued {
                Button("移到队首") { model.prioritize(job) }
            }
            #if os(iOS)
            if let url = model.native?.transfers.localURL(job) {
                SwiftUI.ShareLink(item: url) { Label("导出文件", systemImage: "square.and.arrow.up") }
            }
            #endif
        }
    }
}
