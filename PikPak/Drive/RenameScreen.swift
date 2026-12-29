#if os(iOS)
import SwiftUI

struct RenameScreen: View {
    @ObservedObject var model: Workspace
    let files: [CloudItem]
    @Environment(\.dismiss) private var dismiss
    @State private var rule = RenamePlan.Rule.replace
    @State private var first = ""
    @State private var second = ""
    @State private var protect = true
    @State private var name = ""
    @State private var busy = false
    @State private var listing: [CloudItem] = []
    @State private var error: String?

    private var plan: Result<RenamePlan, Error> {
        Result { try RenamePlan(files: files, listing: listing, rule: rule, first: first, second: second, protectExtension: protect) }
    }

    private var ready: Bool {
        if files.count == 1 { return name.trimmed.isSafeName && name.trimmed != files.first?.name }
        return (try? plan.get().changes.isEmpty) == false
    }

    var body: some View {
        Form {
            if files.count == 1 {
                Section("新名称") {
                    TextField("名称", text: $name).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
            } else {
                Section {
                    Picker("方式", selection: $rule) {
                        ForEach(RenamePlan.Rule.allCases) { Text($0.title).tag($0) }
                    }
                    switch rule {
                    case .affix:
                        TextField("前缀", text: $first)
                        TextField("后缀", text: $second)
                    case .sequence:
                        TextField("名称", text: $first)
                        TextField("起始序号", text: $second).keyboardType(.numberPad)
                    case .replace, .expression:
                        TextField(rule == .replace ? L("查找") : L("正则表达式"), text: $first)
                        TextField("替换为", text: $second)
                    }
                    Toggle("保留扩展名", isOn: $protect)
                }
                Section("预览") {
                    switch plan {
                    case .success(let result):
                        if result.changes.isEmpty { Text("没有变化").foregroundStyle(.secondary) }
                        ForEach(result.changes) { change in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(change.before).font(.caption).foregroundStyle(.secondary)
                                Text(change.after)
                            }
                        }
                    case .failure(let error):
                        Text(error.localizedDescription).foregroundStyle(.secondary)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .onChange(of: rule) { _, value in first = ""; second = value == .sequence ? "1" : "" }
        .navigationTitle(files.count > 1 ? L("批量重命名") : L("重命名"))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { save() }.disabled(!ready || busy)
            }
        }
        .task {
            guard let file = files.first, let client = model.native?.client else { return }
            name = file.name
            do { listing = try await client.files(.folder(file.parent)) }
            catch { self.error = error.localizedDescription }
        }
        .interactiveDismissDisabled(busy)
    }

    private func save() {
        guard let services = model.native, let file = files.first else { return }
        busy = true
        Task {
            defer { busy = false; services.didChangeFiles(also: [file.parent]) }
            do {
                if files.count == 1 {
                    let final = try name.trimmed.fileName()
                    guard !listing.contains(where: { $0.name == final && $0.id != file.id }) else { throw PikError.duplicate }
                    let record = try DriveRecord(files: files, operation: .rename, names: [file.id: final])
                    try await services.journal.perform(record)
                } else {
                    let names = Dictionary(uniqueKeysWithValues: try plan.get().changes.map { ($0.id, $0.after) })
                    let record = try DriveRecord(files: files, operation: .rename, names: names)
                    try await services.journal.perform(record)
                }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
