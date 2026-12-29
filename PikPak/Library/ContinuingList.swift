import SwiftUI

extension Workspace {
    var continuingRows: [HistoryEntry] { catalog.continuing(recentRows) }

    func episodeSummary(_ id: String) -> String? {
        catalog.work(for: id)?.parts.first(where: { $0.id == id })?.resumeSubtitle
    }

    func markWatched(_ id: String) {
        guard let i = history.firstIndex(where: { $0.id == id }) else { return }
        var changed = history[i]
        changed.markedWatched = true
        changed.updated = .now
        history[i] = changed
    }

    func dismissHistory(_ id: String) {
        #if os(iOS)
        removeHistory([id])
        #else
        history.removeAll { $0.id == id }
        #endif
    }
}

struct HistoryActions: View {
    @ObservedObject var model: Workspace
    let file: CloudItem

    var body: some View {
        Button("从头播放", systemImage: "backward.end") { model.play(file, fromStart: true) }
        Button("标记为已看完", systemImage: "checkmark.circle") { model.markWatched(file.id) }
        Button("移除记录", systemImage: "trash", role: .destructive) { model.dismissHistory(file.id) }
    }
}

struct ContinuingList: View {
    @ObservedObject var model: Workspace

    var body: some View {
        let entries = model.continuingRows
        List {
            if entries.isEmpty { Text("还没有可继续观看的作品。").foregroundStyle(.secondary) }
            ForEach(entries) { entry in
                let file = model.file(entry.id) ?? entry.item
                HStack(spacing: 8) {
                    ResumeRow(model: model, file: file, entry: entry)
                    Menu {
                        HistoryActions(model: model, file: file)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("continue-more-" + entry.id)
                }
                #if os(iOS)
                .swipeActions(edge: .leading) {
                    Button("标记为已看完", systemImage: "checkmark.circle") { model.markWatched(entry.id) }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("移除记录", systemImage: "trash", role: .destructive) { model.dismissHistory(entry.id) }
                }
                #endif
            }
            #if os(iOS)
            if !model.historyCursor.isEmpty && model.state.settings.syncProgress {
                Button("载入更早的记录") {
                    model.native?.run { _, model in try await model.loadHistory(next: true) }
                }.disabled(model.readingHistory)
            }
            #endif
        }
        .navigationTitle("继续观看")
        #if os(iOS)
        .refreshable {
            do { try await model.loadHistory(next: false) } catch { model.native?.report(error) }
        }
        #endif
    }
}

struct ResumeRow: View {
    @ObservedObject var model: Workspace
    let file: CloudItem
    let entry: HistoryEntry

    var body: some View {
        Button { model.play(file) } label: {
            Label {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.displayName(file)).font(.headline).lineLimit(2)
                    if let episode = model.episodeSummary(entry.id) { Text(episode).font(.subheadline).lineLimit(2) }
                    if entry.duration > 0 {
                        ProgressView(value: entry.finished ? 1 : entry.fraction)
                            .accessibilityHidden(true)
                    }
                    Text(entry.positionText).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: "play.circle").font(.title2)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("resume-" + entry.id)
    }
}
