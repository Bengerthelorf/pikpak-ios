import SwiftUI

struct WorkCredits: View {
    @ObservedObject var model: Workspace
    var work: Work

    var body: some View {
        if let info = work.metadata {
            VStack(alignment: .leading, spacing: 16) {
                if let original = info.original, original != work.title {
                    Text(original).font(.title3).foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    #if os(iOS)
                    if let score = info.rating, score > 0 {
                        Label(score.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                            .foregroundStyle(.orange)
                    }
                    #endif
                    if let minutes = info.minutes, minutes > 0 {
                        Label("\(minutes) " + L("分钟"), systemImage: "clock")
                    }
                }.font(.subheadline.weight(.medium))
                if !info.directors.isEmpty {
                    LabeledContent("导演", value: info.directors.joined(separator: "、"))
                }
                #if os(iOS)
                if !model.example {
                    Text(L("资料来源") + " · " + info.provider.title).font(.caption).foregroundStyle(.secondary)
                }
                #endif
            }
            #if os(iOS)
            if !info.stills.isEmpty {
                NavigationLink {
                    StillsScreen(urls: info.stills)
                } label: {
                    LabeledContent {
                        Text(info.stills.count, format: .number)
                    } label: {
                        Label("剧照", systemImage: "photo.on.rectangle")
                    }
                }
                .accessibilityIdentifier("work-stills")
            }
            #endif
            if let details = info.facts, info.provider == .tmdb, work.category != .restricted {
                NavigationLink {
                    ProductionDetails(model: model, info: info, facts: details)
                } label: { Label("更多资料", systemImage: "info.circle") }
                .accessibilityIdentifier("production-details")
            }
            if !info.cast.isEmpty {
                Section("演职员") {
                    ForEach(Array(info.cast.prefix(4))) { person in
                        PersonRow(model: model, person: person, restricted: work.category == .restricted)
                    }
                    if info.cast.count > 4 {
                        NavigationLink {
                            List {
                                ForEach(info.cast) { person in PersonRow(model: model, person: person, restricted: work.category == .restricted) }
                            }.navigationTitle("演职员")
                        } label: {
                            LabeledContent("全部演职员", value: String(info.cast.count))
                        }
                    }
                }
            }
        }
        if !work.parts.isEmpty {
            NavigationLink {
                WorkSources(model: model, work: work)
            } label: {
                LabeledContent("片源文件", value: String(work.parts.count))
            }
        }
    }
}

private struct WorkSources: View {
    @ObservedObject var model: Workspace
    let work: Work

    var body: some View {
        List {
            ForEach(work.parts) { part in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(part.file.name).lineLimit(2)
                        Text(part.quality).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button("播放", systemImage: "play.fill") { model.play(part.file) }
                        Button("下载", systemImage: "arrow.down.circle") { model.download([part.file]) }
                        Button("加入播放队列", systemImage: "text.badge.plus") {
                            model.queue = (model.queue + [part.file]).unique(by: \.id)
                        }
                        Button("查看所在目录", systemImage: "folder") {
                            model.locateLibraryFile(part.file)
                        }
                        Button("显示简介", systemImage: "info.circle") {
                            model.area = .drive
                            model.path.append(.detail(part.file))
                        }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("播放选项")
                }
            }
        }.navigationTitle("片源文件")
    }
}

struct PersonRow: View {
    @ObservedObject var model: Workspace
    let person: Person
    let restricted: Bool

    var body: some View {
        NavigationLink {
            CastDetails(model: model, person: person, restricted: restricted)
        } label: {
            HStack(spacing: 12) {
                Portrait(person: person).frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name)
                    if let role = person.creditLine { Text(role).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

private struct Portrait: View {
    let person: Person
    var body: some View {
        #if os(iOS)
        if let url = person.portrait {
            CachedImage(url: url, fallback: "person.fill").clipShape(Circle())
        } else { placeholder }
        #else
        placeholder
        #endif
    }

    private var placeholder: some View {
        Circle().fill(Color.secondary.opacity(0.12))
            .overlay { Text(String(person.name.prefix(1))).font(.title2.weight(.medium)).foregroundStyle(.secondary) }
    }
}

private struct CastDetails: View {
    @ObservedObject var model: Workspace
    @State var person: Person
    let restricted: Bool
    @State private var failure: String?

    private var others: [Work] {
        let visibility = model.libraryVisibility
        return model.catalog.works.filter { work in
            (work.category == .restricted) == restricted && visibility.offers(work.category) &&
                work.metadata.map { item in
                    let all = item.cast + (item.facts?.crew ?? [])
                    return all.contains { entry in
                        entry.id == person.id ||
                            ((restricted || entry.id.hasPrefix("personal/") || person.id.hasPrefix("personal/")) &&
                             LibraryFacets.key(entry.name) == LibraryFacets.key(person.name))
                    }
                } == true
        }
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Portrait(person: person).frame(width: 124, height: 124)
                    Text(person.name).font(.title.bold())
                }.frame(maxWidth: .infinity)
                if let profession = person.profession { LabeledContent("职业", value: profession) }
                if let birthday = person.birthday { LabeledContent("出生日期", value: birthday) }
                if let deathday = person.deathday { LabeledContent("逝世日期", value: deathday) }
                if let origin = person.origin { LabeledContent("出生地", value: origin) }
                if let bio = person.biography {
                    Text(bio)
                        #if os(iOS)
                        .textSelection(.enabled)
                        #endif
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            if let titles = person.highlights, !titles.isEmpty {
                Section("代表作品") {
                    ForEach(titles.unique { $0 }, id: \.self) { title in Text(title) }
                }
            }
            if !others.isEmpty {
                Section("影视库中的作品") {
                    ForEach(others) { work in
                        NavigationLink(work.title) { LibrarySelection(model: model, original: work) }
                    }
                }
            }
        }
        .navigationTitle("演职员")
        #if os(iOS)
        .task(id: person.id) {
            guard !person.id.hasPrefix("personal/"), let api = model.native?.matches.api,
                  !person.id.hasPrefix("tmdb-") || (!restricted && api.available(.tmdb)),
                  !person.id.hasPrefix("local-actor-") || (restricted && api.available(.embedded)) else { return }
            do {
                let info = try await api.biography(person)
                try Task.checkCancellation()
                person = info
            }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        #endif
    }
}

#if os(iOS)
private struct StillsScreen: View {
    let urls: [URL]
    @State private var still: ArtworkLink?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                ForEach(urls, id: \.self) { url in
                    Button { still = ArtworkLink(url: url) } label: {
                        CachedImage(url: url, pixels: 600)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看剧照")
                    .accessibilityIdentifier("still-photo")
                }
            }
            .padding()
        }
        .navigationTitle("剧照")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $still) { image in StillGallery(urls: urls, initial: image.url) }
    }
}

struct ArtworkLink: Identifiable {
    let url: URL
    var id: URL { url }
}

struct StillGallery: View {
    let urls: [URL]
    @State private var selected: URL
    @Environment(\.dismiss) private var dismiss
    init(urls: [URL], initial: URL) { self.urls = urls; _selected = State(initialValue: initial) }

    var body: some View {
        NavigationStack {
            TabView(selection: $selected) {
                ForEach(urls, id: \.self) { url in
                    CachedImage(url: url, pixels: 2400, fit: true).tag(url).background(.black)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            .background(.black)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}
#endif
