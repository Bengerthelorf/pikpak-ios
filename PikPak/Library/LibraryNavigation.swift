#if os(iOS)
import SwiftUI
import UIKit

struct LibraryProgress: View {
    @ObservedObject var model: Workspace

    var body: some View {
        if let count = model.indexProgress {
            HStack {
                ProgressView()
                Text("正在更新索引")
                Spacer()
                Text("\(count)").monospacedDigit()
            }.font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 20)
        } else if let status = model.matchStatus {
            HStack {
                Text(status).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("停止") { model.native?.matches.cancel(reset: false) }
            }.padding(.horizontal, 20)
        }
    }
}

private final class CollationTitle: NSObject {
    @objc let name: String
    init(_ name: String) { self.name = name }
}

/// A List supplies selection, the scroll indicator, accessibility and the
/// entire vertical section index. A row holds either one title or one line of
/// posters so even a large letter group can be loaded a few rows at a time.
struct IndexedLibrary<Heading: View, Row: View, Poster: View>: View {
    let works: [Work]
    let indexed: Bool
    let asList: Bool
    let heading: Heading
    let row: (Work) -> Row
    let poster: (Work, Int) -> Poster
    let grouping: LibraryGrouping
    let descending: Bool
    let includeRestricted: Bool
    @Environment(\.locale) private var locale

    private var sections: [LibrarySection] {
        guard indexed else { return grouping.sections(works, includeRestricted: includeRestricted) }
        _ = locale
        let collation = UILocalizedIndexedCollation.current()
        let groups = LibrarySection.grouped(works, headings: collation.sectionTitles) { work in
            let item = CollationTitle(work.title)
            return collation.section(for: item, collationStringSelector: #selector(getter: CollationTitle.name))
        }
        return descending ? Array(groups.reversed()) : groups
    }

    var body: some View {
        let groups = sections
        GeometryReader { proxy in
            let count = max(1, Int((proxy.size.width - 40) / 112))
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content(groups, columns: count, fallback: false)
                    .listSectionIndexVisibility(indexed ? .visible : .hidden)
            } else {
                content(groups, columns: count, fallback: indexed)
            }
            #else
            content(groups, columns: count, fallback: indexed)
            #endif
        }
    }

    private func content(_ groups: [LibrarySection], columns: Int, fallback: Bool) -> some View {
        ScrollViewReader { scroll in
            List {
                heading
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 10, trailing: 0))
                    .listRowSeparator(.hidden)
                    .buttonStyle(.borderless)
                if fallback || (grouping != .none && groups.count > 1) {
                    Menu(indexed ? L("按片名跳转") : L("按分组跳转")) {
                        ForEach(groups) { group in
                            Button(group.title ?? "#") { scroll.scrollTo(group.id, anchor: .top) }
                        }
                    }
                }
                ForEach(groups) { group in
                    section(group, columns: columns).id(group.id)
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(.compact)
        }
    }

    @ViewBuilder private func section(_ group: LibrarySection, columns: Int) -> some View {
        let section = Section {
            if asList {
                ForEach(group.works) { work in row(work) }
            } else {
                ForEach(group.lines(columns: columns)) { line in
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns)) {
                        ForEach(line.items) { work in poster(work, group.id) }
                    }
                    .navigationLinkIndicatorVisibility(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 32))
                    .listRowSeparator(.hidden)
                }
            }
        } header: {
            if let title = group.title { Text(title) }
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), indexed, let title = group.title {
            section.sectionIndexLabel(Text(title))
        } else { section }
        #else
        section
        #endif
    }
}
#endif
