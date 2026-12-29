import SwiftUI
import Foundation

struct SearchFilters: View {
    @ObservedObject var model: Workspace
    let current: SavedDriveSearch
    let apply: (SavedDriveSearch) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = FileQuery()
    @State private var minimum = ""
    @State private var maximum = ""
    @State private var title = ""
    @State private var saving = false
    @State private var scope = DriveSearchScope.directory
    @State private var initialized = false

    private func amount(_ value: String) -> Int64? {
        guard let size = Int64(value.trimmed), (0...Int64.max / 1_000_000).contains(size) else { return nil }
        return size * 1_000_000
    }

    private var valid: Bool {
        (minimum.isEmpty || amount(minimum) != nil) && (maximum.isEmpty || amount(maximum) != nil) &&
        (amount(minimum) ?? 0) <= (amount(maximum) ?? .max)
    }

    var locations: Bool = true

    private func commit() {
        var result = current
        result.scope = scope
        result.query = draft
        result.query.minimum = amount(minimum)
        result.query.maximum = amount(maximum)
        if saving {
            result.name = title.trimmed
            model.state.navigation.save(result)
        }
        apply(result)
        dismiss()
    }

    var body: some View {
        NavigationStack {
            Form {
                if locations {
                    Section {
                        TextField("搜索文件或文件夹", text: $draft.term)
                        Picker("搜索范围", selection: $scope) {
                            Text("当前目录").tag(DriveSearchScope.directory)
                            if !current.location.id.isEmpty {
                                Text("包含子目录").tag(DriveSearchScope.descendants)
                            }
                            Text("整个云盘").tag(DriveSearchScope.cloud)
                        }
                        if scope != .cloud { Label(current.location.name, systemImage: "folder") }
                    }
                }
                Section {
                    NavigationLink {
                        List {
                            Button {
                                draft.kinds.removeAll()
                            } label: { choice(L("全部"), selected: draft.kinds.isEmpty) }
                            ForEach(FileKind.allCases) { kind in
                                Button {
                                    if !draft.kinds.insert(kind).inserted { draft.kinds.remove(kind) }
                                } label: { choice(kind.title, selected: draft.kinds.contains(kind)) }
                            }
                        }
                        .navigationTitle("种类")
                    } label: {
                        let selected = FileKind.allCases.filter { draft.kinds.contains($0) }.map(\.title)
                        LabeledContent("种类", value: selected.isEmpty ? L("全部") : selected.joined(separator: " · "))
                    }
                    Toggle("仅收藏", isOn: $draft.starred)
                }
                Section("大小（MB）") {
                    number(L("最小值"), value: $minimum)
                    number(L("最大值"), value: $maximum)
                    if !valid { Text("请检查大小范围。").foregroundStyle(.red) }
                }
                #if os(iOS)
                Section("日期") {
                    DateIntervalEditor(title: L("创建日期"), since: $draft.createdSince, before: $draft.createdBefore)
                    DateIntervalEditor(title: L("修改日期"), since: $draft.modifiedSince, before: $draft.modifiedBefore)
                }
                #endif
                if locations {
                    Section {
                        Toggle("存储这次搜索", isOn: $saving)
                        if saving { TextField("搜索名称", text: $title) }
                        if saving && model.state.navigation.searches.contains(where: { $0.name == title.trimmed }) {
                            Text("同名搜索将被更新。").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if !model.state.navigation.searches.isEmpty {
                        Section("已存搜索") {
                            ForEach(model.state.navigation.searches) { saved in
                                HStack {
                                    Button(saved.name) { apply(saved); dismiss() }
                                    Spacer()
                                    Button("移除", systemImage: "minus.circle", role: .destructive) {
                                        model.state.navigation.searches.removeAll { $0.id == saved.id }
                                    }.labelStyle(.iconOnly)
                                }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Button("重置") {
                    draft = FileQuery()
                    minimum = ""
                    maximum = ""
                    scope = .directory
                    saving = false
                }
            }
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { commit() }.disabled(!valid || (saving && title.trimmed.isEmpty))
                }
            }
            .onAppear {
                guard !initialized else { return }
                draft = current.query
                scope = current.scope
                title = draft.term
                minimum = draft.minimum.map { String($0 / 1_000_000) } ?? ""
                maximum = draft.maximum.map { String($0 / 1_000_000) } ?? ""
                initialized = true
            }
        }
    }

    private func number(_ text: String, value: Binding<String>) -> some View {
        TextField(text, text: value)
        #if os(iOS)
            .keyboardType(.numberPad)
        #endif
    }

    private func choice(_ title: String, selected: Bool) -> some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }.contentShape(Rectangle())
        #if os(iOS)
            .accessibilityAddTraits(selected ? .isSelected : [])
        #endif
    }
}

#if os(iOS)
private struct DateIntervalEditor: View {
    let title: String
    @Binding var since: Date?
    @Binding var before: Date?
    private var start: Date { since ?? Calendar.current.startOfDay(for: .now) }
    private var end: Date {
        guard let before else { return .now }
        return Calendar.current.date(byAdding: .day, value: -1, to: before) ?? before
    }

    var body: some View {
        Toggle(title, isOn: Binding(get: { since != nil || before != nil }, set: { enabled in
            since = enabled ? start : nil
            before = enabled ? Calendar.current.date(byAdding: .day, value: 1, to: start) : nil
        }))
        if since != nil || before != nil {
            DatePicker("自", selection: Binding(get: { start }, set: { value in
                since = Calendar.current.startOfDay(for: value)
                if let before, before <= start {
                    self.before = Calendar.current.date(byAdding: .day, value: 1, to: start)
                }
            }), displayedComponents: .date)
            DatePicker("至", selection: Binding(get: { end }, set: { value in
                before = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: value))
            }), in: start..., displayedComponents: .date)
        }
    }
}
#endif
