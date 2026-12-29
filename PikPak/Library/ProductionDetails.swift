import SwiftUI

struct ProductionDetails: View {
    @ObservedObject var model: Workspace
    let info: Metadata
    let facts: ScreenFacts

    private func language(_ code: String) -> String {
        #if os(iOS)
        Locale.current.localizedString(forLanguageCode: code) ?? code
        #else
        code
        #endif
    }

    private func region(_ code: String) -> String {
        #if os(iOS)
        Locale.current.localizedString(forRegionCode: code) ?? code
        #else
        code
        #endif
    }

    var body: some View {
        List {
            Section(info.title) {
                if let title = info.original { LabeledContent("原名", value: title) }
                if let value = facts.date { LabeledContent(info.series ? L("首播日期") : L("上映日期"), value: value) }
                if let status = facts.status { LabeledContent("发行状态", value: status) }
                if let code = facts.originalLanguage { LabeledContent("原始语言", value: language(code)) }
                if !facts.countries.isEmpty {
                    LabeledContent("制片地区", value: facts.countries.map(region).joined(separator: "、"))
                }
                if let votes = facts.votes { LabeledContent("评分人数", value: String(votes)) }
            }
            if !facts.crew.isEmpty {
                Section("主创") {
                    ForEach(facts.crew) { person in
                        PersonRow(model: model, person: person, restricted: false)
                    }
                }
            }
            if !facts.studios.isEmpty {
                Section("制作公司") {
                    ForEach(facts.studios, id: \.self) { name in Text(name) }
                }
            }
            if !facts.networks.isEmpty {
                Section("播出平台") {
                    ForEach(facts.networks, id: \.self) { name in Text(name) }
                }
            }
            if !facts.certifications.isEmpty {
                Section("地区分级") {
                    ForEach(facts.certifications) { item in
                        LabeledContent(region(item.region), value: item.rating)
                    }
                }
            }
            if !info.genres.isEmpty {
                Section("类型") {
                    ForEach(info.genres.unique { $0 }, id: \.self) { genre in
                        NavigationLink(genre) {
                            GenreTitles(model: model, genre: genre)
                        }
                    }
                }
            }
        }
        .navigationTitle("更多资料")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GenreTitles: View {
    @ObservedObject var model: Workspace
    var genre: String

    private var matches: [Work] {
        let filter = LibraryFacets(tags: [LibraryFacets.key(genre)])
        let visibility = model.libraryVisibility
        return model.catalog.works.filter { visibility.includes($0.category) && filter.matches($0) }
    }

    var body: some View {
        List {
            ForEach(matches) { work in
                NavigationLink(work.title) { LibrarySelection(model: model, original: work) }
            }
        }
        .navigationTitle(genre)
    }
}
