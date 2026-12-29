import SwiftUI
import WidgetKit

private struct FolderEntry: TimelineEntry {
    var date = Date()
    var rows: [HomeSnapshot.Row]
}

private struct FolderProvider: TimelineProvider {
    func placeholder(in context: Context) -> FolderEntry {
        FolderEntry(rows: [
            .init(id: UUID(), title: NSLocalizedString("电影", comment: "")),
            .init(id: UUID(), title: NSLocalizedString("剧集", comment: "")),
            .init(id: UUID(), title: NSLocalizedString("文稿", comment: "")),
            .init(id: UUID(), title: NSLocalizedString("旅行相册", comment: ""))
        ])
    }

    private func read() -> FolderEntry {
        guard let root = AppGroup.container, let value = try? HomeSnapshot.read(in: root)
        else { return FolderEntry(rows: []) }
        return FolderEntry(rows: value.rows)
    }

    func getSnapshot(in context: Context, completion: @escaping (FolderEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : read())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FolderEntry>) -> Void) {
        completion(Timeline(entries: [read()], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

private struct HomeFolderView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FolderEntry

    var body: some View {
        Group {
            if let first = entry.rows.first {
                if family == .systemSmall {
                    VStack(alignment: .leading, spacing: 7) {
                        Image(systemName: "folder.fill").font(.system(size: 44)).foregroundStyle(.blue)
                            .widgetAccentable()
                        Spacer(minLength: 0)
                        Text(first.title).font(.headline).lineLimit(2)
                        Text("PikPak").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .widgetURL(first.link)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("常用文件夹").font(.headline)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                            ForEach(entry.rows) { row in
                                if let link = row.link {
                                    Link(destination: link) {
                                        HStack(spacing: 8) {
                                            Image(systemName: "folder.fill").font(.title3)
                                                .foregroundStyle(.blue).widgetAccentable()
                                            Text(row.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .widgetURL(URL(string: AppGroup.scheme + "://drive"))
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "folder.fill").font(.title2).foregroundStyle(.blue).widgetAccentable()
                    Text("常用文件夹").font(.headline)
                    Text("在 PikPak 中按住文件夹，选择“添加到小组件”。").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .widgetURL(URL(string: AppGroup.scheme + "://drive"))
            }
        }
        .privacySensitive()
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }
}

struct HomeFoldersWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AppGroup.folders, provider: FolderProvider()) { entry in
            HomeFolderView(entry: entry)
        }
        .configurationDisplayName("常用文件夹")
        .description("打开你选定的云盘文件夹。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
