import SwiftUI
import WidgetKit
import UIKit

private struct WatchingEntry: TimelineEntry {
    let date: Date
    let rows: [ResumeSnapshot.Row]
}

private struct WatchingProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchingEntry {
        WatchingEntry(date: .now, rows: [
            .init(id: UUID(), item: "", title: "PikPak", subtitle: "S01 · E02", progress: 0.4),
            .init(id: UUID(), item: "", title: "PikPak", subtitle: "S02 · E05", progress: 0.62),
        ])
    }

    private func read() -> WatchingEntry {
        guard let root = AppGroup.container, let current = try? ResumeSnapshot.read(in: root)
        else { return WatchingEntry(date: .now, rows: []) }
        return WatchingEntry(date: .now, rows: current.rows)
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchingEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : read())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchingEntry>) -> Void) {
        completion(Timeline(entries: [read()], policy: .after(Date.now.addingTimeInterval(30 * 60))))
    }
}

private struct ContinueView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WatchingEntry
    private var home: URL? { URL(string: AppGroup.scheme + "://library") }

    var body: some View {
        Group {
            if let first = entry.rows.first {
                switch family {
                case .systemSmall:
                    VStack(alignment: .leading, spacing: 7) {
                        ZStack {
                            cover(first)
                            Image(systemName: "play.circle.fill")
                                .font(.title).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.45))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Text(first.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        progress(first)
                    }
                    .widgetURL(first.link)
                default:
                    VStack(alignment: .leading, spacing: family == .systemLarge ? 14 : 6) {
                        Label("继续观看", systemImage: "play.fill").font(.headline).foregroundStyle(.primary)
                        ForEach(entry.rows.prefix(family == .systemLarge ? 3 : 2)) { row in
                            if let link = row.link {
                                Link(destination: link) { summary(row) }
                                    .buttonStyle(.plain)
                            }
                        }
                        Spacer(minLength: 0)
                    }.widgetURL(home)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "play.rectangle.on.rectangle.fill").font(.title2).foregroundStyle(.blue)
                    Text("继续观看").font(.headline)
                    Text("在 PikPak 的设置中允许显示观看记录。").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).widgetURL(home)
            }
        }
        .privacySensitive()
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    private func summary(_ row: ResumeSnapshot.Row) -> some View {
        let height: CGFloat = family == .systemLarge ? 76 : 42
        return HStack(spacing: 10) {
            cover(row).frame(width: height * 1.3, height: height)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.subheadline.weight(.medium)).lineLimit(1)
                if !row.subtitle.isEmpty && family == .systemLarge {
                    Text(row.subtitle).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
                progress(row)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "play.fill").font(.caption).foregroundStyle(.blue)
        }
    }
    private func cover(_ row: ResumeSnapshot.Row) -> some View {
        ZStack {
            Color.blue.opacity(0.13)
            if let bytes = row.picture, let image = UIImage(data: bytes) {
                GeometryReader { proxy in
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                }
            } else if family != .systemSmall {
                Image(systemName: "film").font(.title2).foregroundStyle(.blue)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
    private func progress(_ row: ResumeSnapshot.Row) -> some View {
        ProgressView(value: row.progress, total: 1).progressViewStyle(.linear).tint(.blue)
            .accessibilityLabel("播放进度")
    }
}

struct ContinueWatching: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AppGroup.widget, provider: WatchingProvider()) { entry in
            ContinueView(entry: entry)
        }
        .configurationDisplayName("继续观看")
        .description("从上次停下的位置继续播放。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
