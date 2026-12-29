import SwiftUI
import Foundation

extension Annotation.Mark {
    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        }
    }
}

struct ItemAnnotations: View {
    @ObservedObject var model: Workspace
    let file: CloudItem

    private var value: Annotation { model.state.annotations[file.id] ?? Annotation() }
    var body: some View {
        Section("整理") {
            NavigationLink {
                AnnotationEditor(model: model, file: file, initial: value)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("备注与标签")
                        if !value.note.isEmpty { Text(value.note).font(.subheadline).lineLimit(3).foregroundStyle(.secondary) }
                        if !value.tags.isEmpty { Text(value.tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if let mark = value.color { Circle().fill(mark.color).frame(width: 12, height: 12).accessibilityLabel(mark.title) }
                }
            }
        }
        if file.folder, let total = model.index?.totals[file.id] {
            Section("内容") {
                LabeledContent("文件", value: "\(total.files)")
                LabeledContent("文件夹", value: "\(total.folders)")
            }
        }
        #if os(iOS)
        if let hash = file.hash {
            Section("GCID") {
                Text(hash).font(.caption.monospaced()).textSelection(.enabled)
                if let id = FileFingerprint.normalized(hash) {
                    NavigationLink("核对本地文件") { FileIDScreen(expected: id) }
                }
            }
        }
        #endif
    }
}

private struct AnnotationEditor: View {
    @ObservedObject var model: Workspace
    let file: CloudItem
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Annotation
    @State private var tags: String
    @State private var selecting = false

    init(model: Workspace, file: CloudItem, initial: Annotation) {
        self.model = model
        self.file = file
        _draft = State(initialValue: initial)
        _tags = State(initialValue: initial.tags.joined(separator: "，"))
    }

    var body: some View {
        Form {
            Section("备注") {
                #if os(iOS)
                TextField("添加备注", text: $draft.note, axis: .vertical).lineLimit(3...10)
                #else
                TextField("添加备注", text: $draft.note)
                #endif
                TextField("用逗号分隔标签", text: $tags)
            }
            Section("标记颜色") {
                Picker("标记颜色", selection: $draft.color) {
                    Text("无").tag(Annotation.Mark?.none)
                    ForEach(Annotation.Mark.allCases) { mark in
                        Label { Text(mark.title) } icon: { Circle().fill(mark.color) }.tag(Optional(mark))
                    }
                }
                #if os(iOS)
                .pickerStyle(.inline).labelsHidden()
                #endif
            }
            if file.folder {
                Section {
                    ForEach(draft.coverIDs, id: \.self) { id in
                        HStack {
                            if let item = model.file(id) {
                                FileIcon(model: model, file: item, large: false).frame(width: 54, height: 38)
                                Text(item.name).lineLimit(2)
                            } else { Text(id).foregroundStyle(.secondary) }
                            Spacer()
                            Button("移除", systemImage: "minus.circle.fill", role: .destructive) {
                                draft.coverIDs.removeAll { $0 == id }
                            }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                    #if os(iOS)
                    .onMove { source, target in draft.coverIDs.move(fromOffsets: source, toOffset: target) }
                    #endif
                    if draft.coverIDs.count < 3 {
                        Button("选择封面", systemImage: "photo.badge.plus") { selecting = true }
                    }
                    if !draft.coverIDs.isEmpty { Button("恢复自动选择") { draft.coverIDs = [] } }
                } header: { Text("文件夹封面") } footer: {
                    #if os(iOS)
                    Text("最多选择三项。长按后拖动可调整顺序，第一项显示在左侧。")
                    #else
                    Text("示例空间会在文件夹上显示第一张封面。")
                    #endif
                }
            }
        }
        .navigationTitle("编辑")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    draft.note = String(draft.note.trimmed.prefix(8192))
                    draft.tags = tags.components(separatedBy: CharacterSet(charactersIn: "，,、\n"))
                        .compactMap { $0.trimmed.nonempty }.unique(by: { $0 }).prefix(100).map { String($0.prefix(256)) }
                    draft.modified = Date()
                    model.state.annotations[file.id] = draft.empty ? nil : draft
                    dismiss()
                }
            }
        }
        .sheet(isPresented: $selecting) {
            NavigationStack {
                #if os(iOS)
                DriveChooser(model: model, start: file, filter: .artwork(file.id), blocked: Set(draft.coverIDs)) { item in
                    draft.coverIDs.append(item.id)
                    selecting = false
                    if model.index == nil && model.indexProgress == nil { model.ensureIndex() }
                }
                #else
                let items = model.index?.descendants(of: file.id) ?? []
                let media = items.filter { ($0.kind == .video || $0.kind == .image) && !draft.coverIDs.contains($0.id) }
                List {
                    if media.isEmpty { Text("没有可选项目") }
                    ForEach(FileOrder.name.sorted(media, descending: false)) { item in
                        Button {
                            draft.coverIDs.append(item.id)
                            selecting = false
                        } label: {
                            FileCell(model: model, file: item, tile: false, selection: nil)
                        }.buttonStyle(.plain)
                    }
                }
                .navigationTitle("选择封面")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { selecting = false } }
                }
                #endif
            }
        }
    }
}
