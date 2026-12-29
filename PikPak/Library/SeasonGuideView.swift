import SwiftUI

/// The local list remains usable without contacting a provider. Only this
/// explicitly opened view requests a season, and gallery requests are separate.
struct SeasonGuideView: View {
    @ObservedObject var model: Workspace
    var work: Work
    let season: Int
    @State private var guide: SeasonGuide?
    @State private var failure: String?
    @State private var refresh = 0
    @State private var playableOnly = false

    private var heading: String {
        season == 0 ? L("特别篇") : L("第 %@ 季").replacingOccurrences(of: "%@", with: String(season))
    }

    var body: some View {
        List {
            if let guide {
                guideSections(guide)
            } else if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("重试") { refresh += 1 }
            } else { ProgressView() }
        }
        .navigationTitle(heading)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: refresh) {
            failure = nil
            if model.example {
                guide = SampleSpace.seasonGuide(work, season: season)
                if guide == nil { failure = L("暂无分集资料") }
                return
            }
            #if os(iOS)
            guard let record = work.metadata, let services = model.native, !services.closed,
                  model.libraryVisibility.offers(work.category), work.category != .restricted else { return }
            let api = services.matches.api
            do {
                let result = try await api.guide(record, season: season)
                try Task.checkCancellation()
                guard !services.closed, model.libraryVisibility.offers(work.category) else { return }
                guide = result
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            #endif
        }
    }

    @ViewBuilder private func guideSections(_ guide: SeasonGuide) -> some View {
        let files = guide.files(in: work, choices: model.choices, history: model.history)
        let episodes = playableOnly ? guide.entries.filter { files[$0.id] != nil } : guide.entries
        Section {
            Toggle("仅显示可播放分集", isOn: $playableOnly)
        }
        if episodes.isEmpty {
            Text("暂无分集资料").foregroundStyle(.secondary)
        } else {
            Section(work.title) {
                ForEach(episodes) { entry in
                    let part = files[entry.id]
                    NavigationLink {
                        EpisodeInformation(model: model, work: work, season: season, entry: entry, file: part?.file)
                    } label: {
                        HStack(spacing: 12) {
                            #if os(iOS)
                            if let image = entry.image {
                                CachedImage(url: image).frame(width: 84, height: 50)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            #endif
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.label).font(.headline)
                                Text(part?.quality.nonempty ?? (part == nil ? L("暂无片源") : L("可播放")))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("guide-episode-" + String(entry.id))
                }
            }
        }
    }
}

private struct EpisodeInformation: View {
    @ObservedObject var model: Workspace
    var work: Work
    let season: Int
    let entry: SeasonEpisode
    var file: CloudItem?
    #if os(iOS)
    @State private var images: [URL]?
    @State private var focused: ArtworkLink?
    @State private var loading = false
    @State private var error: String?
    #endif

    var body: some View {
        List {
            Section {
                if let summary = entry.summary { Text(summary) }
                if let day = entry.date { LabeledContent("播出日期", value: day) }
                if let minutes = entry.minutes {
                    LabeledContent("时长", value: String(minutes) + " " + L("分钟"))
                }
            }
            Section {
                if let file {
                    Text(file.name).font(.subheadline).foregroundStyle(.secondary)
                    Button("播放本集", systemImage: "play.fill") { model.play(file) }
                        .accessibilityIdentifier("play-guide-episode")
                    Button("查看所在目录", systemImage: "folder") { model.locateLibraryFile(file) }
                } else {
                    Label("暂无片源", systemImage: "film").foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            if !model.example, let media = work.metadata {
                Section("分集剧照") {
                    if let images {
                        if images.isEmpty { Text("没有剧照").foregroundStyle(.secondary) }
                        ForEach(images, id: \.self) { url in
                            Button { focused = ArtworkLink(url: url) } label: {
                                CachedImage(url: url).aspectRatio(16.0 / 9, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("查看剧照")
                        }
                    } else if loading { ProgressView() }
                    else {
                        if let error { Text(error).foregroundStyle(.secondary) }
                        Button("载入剧照") { loading = true }
                    }
                }
                .task(id: loading) {
                    guard loading else { return }
                    defer { loading = false }
                    guard let services = model.native, !services.closed, work.category != .restricted,
                          model.libraryVisibility.offers(work.category) else { return }
                    do {
                        let loaded = try await services.matches.api.photographs(media, season: season, episode: entry.episode)
                        try Task.checkCancellation()
                        if !services.closed { images = loaded.isEmpty ? [entry.image].compactMap { $0 } : loaded }
                    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                }
            }
            #endif
        }
        .navigationTitle(entry.label)
        .navigationBarTitleDisplayMode(.inline)
        #if os(iOS)
        .sheet(item: $focused) { item in StillGallery(urls: images ?? [], initial: item.url) }
        #endif
    }
}
