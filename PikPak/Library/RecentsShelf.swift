import SwiftUI

struct RecentsShelf: View {
    @ObservedObject var model: Workspace
    let title: String
    var entries: [HistoryEntry]? = nil
    var more: () -> Void

    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var textSize
    #endif

    private var items: [HistoryEntry] {
        let list = entries ?? model.recentRows
        return Array(list.prefix(model.example ? 2 : (entries == nil ? 12 : 8)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: more) {
                HStack(spacing: 6) {
                    Text(title).font(.title2.bold()).foregroundStyle(.primary)
                    Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .accessibilityIdentifier(entries == nil ? "all-recent" : "all-continuing")
            #if os(iOS)
            if textSize.isAccessibilitySize {
                ForEach(Array(items.prefix(2))) { entry in
                    let file = model.recentFile(entry.item)
                    ResumeRow(model: model, file: file, entry: entry)
                        .contextMenu { HistoryActions(model: model, file: file) }
                        .padding(.horizontal, 20)
                }
            } else {
                shelf.scrollTargetBehavior(.viewAligned)
            }
            #else
            shelf
            #endif
        }
    }

    private var shelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 14) {
                ForEach(items) { entry in
                    let file = model.recentFile(entry.item)
                    Button { model.play(file) } label: {
                        if entries == nil {
                            HStack(spacing: 10) {
                                Image(systemName: "play.circle.fill").font(.title).foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(model.displayName(file)).font(.headline).lineLimit(1)
                                    Text(entry.positionText).font(.subheadline).foregroundStyle(.secondary)
                                    if entry.duration > 0 {
                                        ProgressView(value: entry.finished ? 1 : entry.fraction)
                                    }
                                }
                            }
                            .frame(width: 220, alignment: .leading)
                            .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                        } else {
                            RecentCard(model: model, file: file, entry: entry)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("recent-" + entry.id)
                    #if os(iOS)
                    .contextMenu { HistoryActions(model: model, file: file) }
                    #endif
                }
            }
            #if os(iOS)
            .scrollTargetLayout()
            #endif
            .padding(.horizontal, 20)
        }
    }
}

struct RecentCard: View {
    @ObservedObject var model: Workspace
    let file: CloudItem
    let entry: HistoryEntry

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(file: file, url: model.artwork(file), example: model.example, radius: 0, width: 238, height: 140)
            LinearGradient(colors: [.clear, .black.opacity(0.10), .black.opacity(0.54), .black.opacity(0.80)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle.fill")
                        .font(.title)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.displayName(file)).font(.headline).lineLimit(1)
                        if let episode = model.episodeSummary(entry.id) {
                            Text(episode).font(.caption.bold()).lineLimit(1)
                        }
                        Text(entry.positionText)
                            .font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.86))
                    }
                }.foregroundStyle(.white)
                if entry.duration > 0 {
                    ProgressView(value: entry.finished ? 1 : entry.fraction)
                        .tint(.white)
                        .frame(width: 210)
                        .accessibilityHidden(true)
                }
            }.padding(14)
        }
        .frame(width: 238, height: 140)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
    }
}

extension Workspace {
    func displayName(_ file: CloudItem) -> String {
        if let title = catalog.work(for: file.id)?.title.nonempty { return title }
        if example { return SampleSpace.title(file) }
        #if os(iOS)
        return libraryTitle(file)
        #else
        return file.stem
        #endif
    }
    func artwork(_ file: CloudItem) -> URL? {
        #if os(iOS)
        return libraryImage(file) ?? file.thumbnail
        #else
        return file.thumbnail
        #endif
    }
}
