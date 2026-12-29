import SwiftUI

/// Work on a draft so swiping the sheet away does not change the library.
struct LibraryFacetsSheet: View {
    let works: [Work]
    let includeRestricted: Bool
    let apply: (LibraryFacets) -> Void
    @State var draft: LibraryFacets
    @Environment(\.dismiss) private var dismiss
    @State private var actors = [LibraryFacets.Entry]()
    @State private var tags = [LibraryFacets.Entry]()
    @State private var query = ""

    private var token: String {
        guard let actor = draft.actor else { return L("不限") }
        return actors.first(where: { $0.id == actor })?.title ?? actor
    }

    private var displayTags: [LibraryFacets.Entry] {
        let term = query.trimmed
        return term.isEmpty ? tags : tags.filter { $0.title.localizedStandardContains(term) }
    }

    private var count: Int {
        works.lazy.filter { draft.matches($0, includeRestricted: includeRestricted) }.count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        LibraryPeopleList(people: actors, selection: $draft.actor)
                    } label: {
                        LabeledContent("演员", value: token)
                    }
                    if draft.tags.count > 1 {
                        Toggle("同时包含所有类型", isOn: $draft.requireAll)
                    }
                    LabeledContent("符合条件的作品", value: String(count))
                }
                if !tags.isEmpty {
                    Section("类型") {
                        ForEach(displayTags) { tag in
                            Button {
                                if !draft.tags.insert(tag.id).inserted { draft.tags.remove(tag.id) }
                            } label: {
                                LibraryFacetRow(entry: tag, checked: draft.tags.contains(tag.id))
                            }
                            .accessibilityIdentifier("library-tag-" + tag.id)
                        }
                    }
                }
                Section {
                    Button("重置条件") { draft = LibraryFacets(); query = "" }
                        .disabled(!draft.active)
                } footer: {
                    Text("仅筛选当前范围内的作品。演员和类型选择仅在本次浏览中保留。")
                }
            }
            .navigationTitle("演员与类型")
            .navigationBarTitleDisplayMode(.inline)
            #if os(iOS)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "查找类型")
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        apply(draft)
                        dismiss()
                    }
                }
            }
            .onAppear {
                actors = LibraryFacets.options(works, people: true, includeRestricted: includeRestricted)
                tags = LibraryFacets.options(works, people: false, includeRestricted: includeRestricted)
            }
        }
    }
}

private struct LibraryPeopleList: View {
    let people: [LibraryFacets.Entry]
    @Binding var selection: String?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var results: [LibraryFacets.Entry] {
        let term = query.trimmed
        return term.isEmpty ? people : people.filter { $0.title.localizedStandardContains(term) }
    }

    var body: some View {
        List {
            Button {
                selection = nil
                dismiss()
            } label: {
                HStack {
                    Text("不限").foregroundStyle(.primary)
                    Spacer()
                    if selection == nil { Image(systemName: "checkmark") }
                }
            }
            ForEach(results) { person in
                Button {
                    selection = person.id
                    dismiss()
                } label: {
                    LibraryFacetRow(entry: person, checked: selection == person.id)
                }
                .accessibilityIdentifier("library-actor-" + person.id)
            }
        }
        .navigationTitle("演员")
        #if os(iOS)
        .searchable(text: $query, prompt: "查找演员")
        #endif
    }
}

private struct LibraryFacetRow: View {
    let entry: LibraryFacets.Entry
    let checked: Bool
    var body: some View {
        HStack(spacing: 12) {
            #if os(iOS)
            if let portrait = entry.portrait {
                CachedImage(url: portrait, fallback: "person.fill")
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            }
            #endif
            Text(entry.title).foregroundStyle(.primary)
            Spacer()
            Text(String(entry.count)).foregroundStyle(.secondary).monospacedDigit()
            if checked { Image(systemName: "checkmark") }
        }
        .contentShape(Rectangle())
        #if os(iOS)
        .accessibilityAddTraits(checked ? .isSelected : [])
        #endif
    }
}
