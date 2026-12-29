#if os(iOS)
import SwiftUI

struct DriveOperations: View {
    @ObservedObject var model: Workspace
    @State private var records: [DriveRecord]?
    @State private var busy = false

    var body: some View {
        List {
            if let records {
                if records.isEmpty {
                    ContentUnavailableView("暂无操作记录", systemImage: "clock.arrow.circlepath")
                }
                ForEach(records) { record in
                    Section {
                        DisclosureGroup {
                            ForEach(record.changes) { change in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(change.before.name).lineLimit(2).truncationMode(.middle)
                                    if record.operation == .rename {
                                        Label(change.after.name, systemImage: "arrow.right")
                                            .font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                                    } else if record.operation == .move {
                                        Text(directory(change.before.parent) + " → " + directory(change.after.parent))
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.operation.title + " · " + String(record.changes.count) + " " + L("项"))
                                Text(summary(record)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !record.complete {
                            Button("核对并继续", systemImage: "arrow.clockwise") { confirm(record, undo: false) }
                        }
                        if !record.reversing {
                            Button("撤销", systemImage: "arrow.uturn.backward") { confirm(record, undo: true) }
                        }
                        Button("移除记录", role: .destructive) {
                            model.confirmation = Confirmation(
                                title: L("移除这条记录？"), message: L("云端文件不会改变，移除后无法再通过此记录继续或撤销。"),
                                action: L("移除")) { execute(record, remove: true) }
                        }
                    } header: { Text(record.date.formatted(date: .abbreviated, time: .shortened)) }
                }
                Section {
                    Text("本机保留最近 50 条已完成记录和所有未完成记录。永久删除、清空回收站和拷贝无法在这里撤销。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else { ProgressView() }
        }
        .navigationTitle("操作记录")
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .task { await load() }
        .refreshable { await load() }
    }

    private func directory(_ id: String) -> String {
        id.isEmpty ? L("云盘") : model.file(id)?.name ?? id
    }

    private func summary(_ record: DriveRecord) -> String {
        if record.complete { return record.reversing ? L("已撤销") : L("已完成") }
        if !record.pending.isEmpty { return L("等待核对云端状态") }
        let label = record.reversing ? L("撤销未完成") : L("操作未完成")
        return label + " · " + String(record.progress) + "/" + String(record.changes.count)
    }

    private func confirm(_ record: DriveRecord, undo: Bool) {
        let text = undo ? L("撤销") : L("核对并继续")
        model.confirmation = Confirmation(title: text + " · " + record.operation.title,
            message: L("将重新检查文件内容、位置和名称。发现冲突时会停止操作。"),
            action: text) { execute(record, undo: undo) }
    }

    private func execute(_ record: DriveRecord, undo: Bool = false, remove: Bool = false) {
        guard !busy, let services = model.native else { return }
        busy = true
        services.run(L("正在核对记录")) { services, _ in
            defer {
                busy = false
                if !remove { services.didChangeFiles(also: record.affected) }
            }
            do {
                if remove { try await services.journal.remove(record.id) }
                else { try await services.journal.resume(record.id, undo: undo) }
            } catch { services.report(error) }
            await load()
        }
    }

    private func load() async {
        guard let services = model.native else { records = []; return }
        do { records = try await services.journal.list() }
        catch { records = []; services.report(error) }
    }
}
#endif
