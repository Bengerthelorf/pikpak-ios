import SwiftUI

struct LibrarySelection: View {
    @ObservedObject var model: Workspace
    let original: Work
    var restrictVersions = false
    @State private var editor: PersonalEdit?
    @State private var clip: CloudItem?
    @State private var pendingPlayback: CloudItem?
    #if arch(wasm32)
    @State private var creditsReady = false
    #endif
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif
    private var preferSeasonMenu: Bool {
        #if os(iOS)
        if typeSize.isAccessibilitySize { return true }
        #endif
        return work.seasons.count > 4
    }
    private var work: Work {
        if let id = original.parts.first?.id, var current = model.catalog.work(for: id) {
            if restrictVersions {
                let ids = Set(original.parts.map(\.id))
                current.parts.removeAll { !ids.contains($0.id) }
            }
            return current
        }
        return original
    }

    private func selectedSeason(_ item: Work) -> Int? {
        if let saved = model.selectedSeasons[item.id], item.seasons.contains(saved) { return saved }
        return item.next(history: model.history, choices: model.choices)?.season ?? item.seasons.first
    }

    var body: some View {
        let item = work
        if model.libraryVisibility.offers(item.category) {
            detail(item)
                .libraryPreview(model: model, file: $clip, pending: $pendingPlayback)
                .sheet(item: $editor) { edit in
                    PersonalEditor(model: model, edit: edit) { editor = nil }
                }
        } else {
            Form {
                Section {
                    NavigationLink("显示的分类") { LibraryDisplaySettings(model: model) }
                } footer: { Text("此分类已隐藏。") }
            }
        }
    }

    private func detail(_ item: Work) -> some View {
        let season = selectedSeason(item)
        let playback = item.playback(history: model.history, choices: model.choices, inSeason: season)
        let next = playback.next
        return GeometryReader { proxy in
            contents(item, season: season, parts: playback.ordered, next: next, width: proxy.size.width)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    model.toggleWork(item.id)
                } label: { Image(systemName: model.favoriteIDs.contains(item.id) ? "heart.fill" : "heart") }
                    .accessibilityLabel(model.favoriteIDs.contains(item.id) ? L("取消收藏") : L("收藏"))
                if let next {
                    Button("片名与版本", systemImage: "film") { model.showVersions(next.file) }
                }
                #if os(iOS)
                if !model.example && item.metadata?.provider != .personal {
                    Menu {
                        personalAction(item)
                        Button("配对与海报", systemImage: "photo") { model.present(.metadata(item)) }
                    } label: { Label("编辑作品", systemImage: "ellipsis") }
                } else { personalAction(item) }
                #else
                personalAction(item)
                #endif
            }
        }
    }

    private func contents(_ item: Work, season: Int?, parts: [MediaPart], next: MediaPart?, width: CGFloat) -> some View {
        List {
            VStack(alignment: .leading, spacing: 16) {
                titleAndActions(item, next: next, width: width)
                if let summary = item.metadata?.summary?.nonempty {
                    Text(summary).font(.body).lineSpacing(3)
                }
                if let season, item.seasons.count > 1 {
                    seasonPicker(item, season: season)
                }
            }
            .padding(.vertical, 8)
            #if os(iOS)
            .listRowSeparator(.hidden)
            #endif

            if let season {
                episodes(item, season: season, parts: parts)
            } else if let next, item.parts.count > 1 {
                LabeledContent("选择片源") { versions(item, part: next) }
            }
            #if arch(wasm32)
            if creditsReady { WorkCredits(model: model, work: item) }
            #else
            WorkCredits(model: model, work: item)
            #endif
        }
        .listStyle(.plain)
        #if arch(wasm32)
        // Unlike an iOS list, the subset creates even offscreen cast rows
        // synchronously. Let the season and episode controls render first.
        .task {
            guard !creditsReady else { return }
            try? await Task.sleep(for: .milliseconds(160))
            if !Task.isCancelled { creditsReady = true }
        }
        #endif
        #if os(iOS)
        .listSectionSpacing(.compact)
        #endif
    }

    /// The detail view can be a split-view column or a resized iPad window.
    /// Use the space offered to the list, independent of device orientation.
    private func placeBesideArtwork(_ width: CGFloat) -> Bool {
        #if os(iOS)
        if typeSize.isAccessibilitySize { return false }
        if typeSize >= .xxLarge { return width >= 760 }
        #endif
        return width >= 560
    }

    @ViewBuilder private func titleAndActions(_ item: Work, next: MediaPart?, width: CGFloat) -> some View {
        if placeBesideArtwork(width), let file = item.parts.first?.file {
            let coverWidth = min(360, width * 0.36)
            HStack(alignment: .center, spacing: 20) {
                cover(file, item: item, width: coverWidth)
                    .frame(width: coverWidth)
                titleBlock(item, next: next)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            if let file = item.parts.first?.file {
                cover(file, item: item, width: min(322, max(96, width - 48)))
                    .frame(maxWidth: .infinity)
            }
            titleBlock(item, next: next)
        }
    }

    private func cover(_ file: CloudItem, item: Work, width: CGFloat) -> some View {
        Artwork(file: file, url: item.backdropURL, example: model.example, radius: 18,
                width: width, height: (width / 1.68).rounded())
            .aspectRatio(1.68, contentMode: .fit)
            .accessibilityHidden(true)
    }

    private func titleBlock(_ item: Work, next: MediaPart?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.largeTitle.bold()).lineLimit(3)
                Text(([item.label] + item.genres).joined(separator: " · ")).foregroundStyle(.secondary).font(.subheadline)
            }
            if let next {
                #if os(iOS)
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 12) { playButton(next); clipButton(next) }.coordinatedGlass(spacing: 8)
                } else {
                    HStack(spacing: 10) { playButton(next); clipButton(next) }.coordinatedGlass(spacing: 8)
                }
                #else
                HStack(spacing: 10) { playButton(next); clipButton(next) }.coordinatedGlass(spacing: 8)
                #endif
            }
        }
    }

    private func personalAction(_ item: Work) -> some View {
        Button("编辑本地资料", systemImage: "pencil") {
            guard let first = item.parts.first, let full = model.catalog.work(for: first.id) else { return }
            editor = PersonalEdit(work: full, library: model.state.library)
        }
        .accessibilityIdentifier("edit-personal-description")
    }

    private func playButton(_ next: MediaPart) -> some View {
        let position = model.history.first(where: { $0.id == next.id })?.resume ?? 0
        let base = position > 0 ? L("继续播放") : L("播放")
        let episode = next.episodeCode.map { " · " + $0 } ?? ""
        return Button { model.play(next.file) } label: {
            Label(base + episode, systemImage: "play.fill").frame(maxWidth: .infinity)
        }.primaryActionStyle().controlSize(.large)
    }

    private func clipButton(_ part: MediaPart) -> some View {
        Button("预览") { clip = part.file }
            .secondaryActionStyle()
            .controlSize(.large)
            #if os(iOS)
            .fixedSize(horizontal: true, vertical: false)
            #endif
            .accessibilityLabel("预览 12 秒")
    }

    @ViewBuilder private func seasonPicker(_ item: Work, season: Int) -> some View {
        let selection = Binding<Int>(get: { selectedSeason(item) ?? season }, set: { model.selectedSeasons[item.id] = $0 })
        let seasons = Picker("季", selection: selection) {
            ForEach(item.seasons, id: \.self) { number in
                Text(number == 0 ? L("特别篇") : L("第 %@ 季").replacingOccurrences(of: "%@", with: String(number))).tag(number)
            }
        }
        if preferSeasonMenu { seasons.pickerStyle(.menu) }
        else { seasons.pickerStyle(.segmented) }
    }

    @ViewBuilder private func episodes(_ item: Work, season: Int, parts: [MediaPart]) -> some View {
        let choices = Dictionary(grouping: item.parts, by: \.slot)
        Section {
            ForEach(parts) { entry in
                HStack {
                    Button { model.play(entry.file) } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.episodeLabel).foregroundStyle(.primary)
                                if let seen = model.history.first(where: { $0.id == entry.id }),
                                   seen.finished || seen.resume > 0 {
                                    if seen.duration > 0 {
                                        ProgressView(value: seen.finished ? 1 : seen.fraction)
                                            .accessibilityHidden(true)
                                    }
                                    Text(seen.finished ? L("已看完") : Display.duration(seen.seconds))
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text(entry.quality).font(.caption).foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        } icon: {
                            Image(systemName: "play.circle").font(.title2)
                        }.frame(minHeight: 48).contentShape(Rectangle())
                    }
                    #if arch(wasm32)
                    .buttonStyle(.plain)
                    #endif
                    #if os(iOS)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("episode-" + entry.id)
                    .contextMenu {
                        Button("预览 12 秒", systemImage: "play.rectangle") { clip = entry.file }
                        Button("片名与版本", systemImage: "film") { model.showVersions(entry.file) }
                        Button("加入播放队列", systemImage: "text.badge.plus") {
                            model.queue = (model.queue + [entry.file]).unique(by: \.id)
                        }
                        Button("下载", systemImage: "arrow.down.circle") { model.download([entry.file]) }
                    }
                    #endif
                    if (choices[entry.slot]?.count ?? 0) > 1 { versions(item, part: entry) }
                }
            }
            if item.metadata?.provider == .tmdb, item.metadata?.series == true, item.category != .restricted {
                NavigationLink {
                    SeasonGuideView(model: model, work: item, season: season)
                } label: {
                    Label("全部分集", systemImage: "list.rectangle")
                }
                .accessibilityIdentifier("season-guide")
            }
            if item.category.canSearchComments, parts.contains(where: { CommentSeason.slot($0) != nil }) {
                NavigationLink {
                    CommentSeasonScreen(model: model, work: item, season: season)
                } label: {
                    Label("按季绑定弹幕", systemImage: "text.bubble")
                }
            }
        }
    }

    private func versions(_ item: Work, part: MediaPart) -> some View {
        Menu {
            ForEach(item.parts.filter { $0.slot == part.slot }) { version in
                Button {
                    model.choices[item.id + ":" + part.slot] = version.id
                } label: {
                    if version.id == part.id {
                        Label(version.quality.nonempty ?? version.file.name, systemImage: "checkmark")
                    } else { Text(version.quality.nonempty ?? version.file.name) }
                }
            }
            Divider()
            Button("片名与版本") { model.showVersions(part.file) }
        } label: {
            Text(part.height.map { "\($0)p" } ?? L("选择片源")).font(.subheadline.bold()).frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("选择片源")
    }
}
