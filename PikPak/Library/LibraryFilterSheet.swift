import SwiftUI

struct LibraryFilterSheet: View {
    @ObservedObject var model: Workspace
    let active: ShelfRule?
    let apply: (ShelfRule?) -> Void
    @State private var draft = ShelfRule()
    @State private var initialized = false
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    private var presets: [ShelfRule] { ShelfRule.presets }
    private var custom: [ShelfRule] {
        model.state.library.customRules.filter { rule in
            rule.category.map(model.libraryVisibility.offers) ?? true
        }
    }
    private var editing: Bool { custom.contains { $0.id == draft.id } }
    private var shelves: [Shelf] {
        Shelf.allCases.filter(model.libraryVisibility.offers)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("快速浏览") {
                    ForEach(presets) { item in
                        Button {
                            choose(item)
                        } label: {
                            HStack {
                                Text(item.title)
                                Spacer()
                                if item.days == 30 { Text("30 天").font(.subheadline).foregroundStyle(.secondary) }
                                if active?.id == item.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                if !custom.isEmpty {
                    Section("我的合集") {
                        ForEach(custom) { item in
                            HStack {
                                Button { choose(item) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).lineLimit(1)
                                        Text(item.summary).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.buttonStyle(.plain)
                                Spacer()
                                if active?.id == item.id { Image(systemName: "checkmark").foregroundStyle(.blue) }
                                Button("编辑") { draft = item }
                                    #if os(iOS)
                                    .buttonStyle(.borderless)
                                    #endif
                            }
                        }
                    }
                }
                Section {
                    Picker("分类", selection: $draft.category) {
                        Text("全部").tag(Shelf?.none)
                        ForEach(shelves) { shelf in Text(shelf.title).tag(Optional(shelf)) }
                    }
                    Picker("标记颜色", selection: $draft.color) {
                        Text("不限").tag(Annotation.Mark?.none)
                        ForEach(Annotation.Mark.allCases) { color in Text(color.title).tag(Optional(color)) }
                    }
                    Picker("观看状态", selection: $draft.watch) {
                        ForEach(WatchCondition.allCases) { state in Text(state.title).tag(state) }
                    }
                    Picker("添加时间", selection: $draft.days) {
                        Text("不限").tag(Int?.none)
                        ForEach([7, 30, 90], id: \.self) { days in
                            Text(String(days) + " " + L("天内")).tag(Optional(days))
                        }
                    }
                } header: { Text("筛选条件") } footer: {
                    Text("同一份片源必须满足所有条件。未观看仅包含明确记录进度为零的文件。")
                }
                Section {
                    TextField("合集名称（可选）", text: $draft.title)
                    if editing {
                        Button("保存为新合集") { draft.id = UUID().uuidString; save() }
                            .disabled(draft.title.trimmed.isEmpty || draft.title.utf16.count > 120)
                        Button("删除合集", role: .destructive) { deleting = true }
                    }
                    Button("清除筛选") { choose(nil) }
                } footer: { Text("填写名称后，应用筛选时会同时保存为合集。") }
            }
            .navigationTitle("筛选影视库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { save() }
                        .disabled(draft.title.utf16.count > 120 || (editing && draft.title.trimmed.isEmpty))
                }
            }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                if var active {
                    if presets.contains(where: { $0.id == active.id }) {
                        active.id = UUID().uuidString
                        active.title = ""
                    }
                    draft = active
                }
            }
            .alert("删除这个合集？", isPresented: $deleting) {
                Button("删除", role: .destructive) {
                    model.state.library.collections?.removeAll { $0.id == draft.id }
                    if active?.id == draft.id { choose(nil) } else { dismiss() }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("只移除筛选条件，云盘中的文件会保留。") }
        }
    }

    private func choose(_ item: ShelfRule?) {
        apply(item)
        dismiss()
    }

    private func save() {
        var item = draft
        item.title = item.title.trimmed
        if !item.title.isEmpty { model.state.library.upsert(item) }
        choose(item)
    }
}
