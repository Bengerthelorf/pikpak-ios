import SwiftUI

struct PersonalEditor: View {
    @ObservedObject var model: Workspace
    let edit: PersonalEdit
    let close: () -> Void
    @State private var draft = PersonalDraft()
    @State private var initialized = false
    @State private var restoring = false
    @State private var failure: String?

    private var categories: [Shelf] {
        if edit.work.category == .restricted { return [.restricted] }
        return Shelf.allCases.filter { $0 == edit.work.category || ($0 != .unknown && model.libraryVisibility.offers($0)) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("片名") {
                        TextField("片名", text: $draft.title)
                            #if os(iOS)
                            .multilineTextAlignment(.trailing)
                            #endif
                            .accessibilityIdentifier("personal-title")
                    }
                    LabeledContent("上映年份") {
                        TextField("上映年份", text: $draft.year)
                            #if os(iOS)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                            #endif
                    }
                    Picker("分类", selection: $draft.category) {
                        ForEach(categories) { kind in Text(kind.title).tag(kind) }
                    }
                } footer: {
                    if initialized && draft.parsed == nil {
                        Text("片名需包含文字或数字，最多 250 个字符。年份可以留空，或填写 1800 到 2200 之间的数字。请确认其他内容没有超出长度限制。")
                    } else {
                        Text("对这部作品的全部片源生效。保留原文件名和原先的资料配对。")
                    }
                }
                Section {
                    LabeledContent("演员") {
                        TextField("演员", text: $draft.people)
                            #if os(iOS)
                            .multilineTextAlignment(.trailing)
                            #endif
                    }
                    LabeledContent("类型标签") {
                        TextField("类型标签", text: $draft.genres)
                            #if os(iOS)
                            .multilineTextAlignment(.trailing)
                            #endif
                    }
                } footer: {
                    Text("用逗号或顿号分隔多个名字和标签。")
                }
                Section("简介") {
                    #if os(iOS)
                    TextField("作品简介", text: $draft.summary, axis: .vertical)
                        .lineLimit(4...16)
                    #else
                    TextField("作品简介", text: $draft.summary)
                    #endif
                }
                Section {
                    if edit.replacing {
                        Button("恢复原有资料", role: .destructive) { restoring = true }
                    }
                } footer: {
                    Text("手填内容不会用于自动联网配对。启用影视库同步后，个人资料会随影视库一起同步。")
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("编辑本地资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: close) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { if let details = draft.parsed { save(details) } }
                        .disabled(!initialized || draft.parsed == nil || !categories.contains(draft.category))
                }
            }
            .onAppear {
                guard !initialized else { return }
                draft = PersonalDraft(work: edit.work)
                initialized = true
            }
            .alert("恢复原有资料？", isPresented: $restoring) {
                Button("恢复", role: .destructive) { save(nil) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("移除手填内容，恢复编辑前的片名和版本归类。")
            }
        }
    }

    private func save(_ details: PersonalDescription?) {
        do {
            guard model.libraryVisibility.offers(edit.work.category),
                  details.map({ categories.contains($0.category) }) ?? true else { throw PikError.stale }
            let catalog = model.catalog
            try edit.apply(details, to: &model.state.library, catalog: catalog)
            if model.example { model.rebuildExample() }
            #if os(iOS)
            model.native?.updateLibrary()
            #endif
            close()
        } catch { failure = error.localizedDescription }
    }
}
