import SwiftUI

struct QueueScreen: View {
    @ObservedObject var model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var clear = false
    private var item: CloudItem? {
        #if os(iOS)
        if let native = model.native { return native.player.item }
        #endif
        return model.samplePlaying
    }

    private var following: CloudItem? {
        guard let item else { return nil }
        return model.following(item)
    }
    var body: some View {
        List {
            Section {
                Toggle("自动连播", isOn: $model.autoplay)
            }
            if let item {
                Section("正在播放") {
                    Label(item.name, systemImage: "speaker.wave.2.fill")
                }
            }
            Section {
                if model.queue.isEmpty {
                    if let next = following {
                        Button(next.name) { play(next) }
                    } else { Text("队列为空").foregroundStyle(.secondary) }
                }
                ForEach(model.queue) { file in
                    HStack {
                        Button { play(file) } label: {
                            FileCell(model: model, file: file, tile: false, selection: nil)
                        }.buttonStyle(.plain)
                        #if arch(wasm32)
                        Menu("更多") {
                            if model.queue.first?.id != file.id {
                                Button("移到队首") {
                                    model.queue.removeAll { $0.id == file.id }
                                    model.queue.insert(file, at: 0)
                                }
                            }
                            Button("从队列移除", role: .destructive) { model.queue.removeAll { $0.id == file.id } }
                        }
                        #endif
                    }
                }
                #if os(iOS)
                .onDelete { model.queue.remove(atOffsets: $0) }
                .onMove { model.queue.move(fromOffsets: $0, toOffset: $1) }
                #endif
            } header: { Text("接下来播放") }
            if !model.queue.isEmpty {
                #if os(iOS)
                Button("清空队列", role: .destructive) { clear = true }
                #else
                if clear {
                    Button("确认清空", role: .destructive) { model.queue.removeAll(); clear = false }
                    Button("取消") { clear = false }
                } else { Button("清空队列", role: .destructive) { clear = true } }
                #endif
            }
        }
        #if os(iOS)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .alert("清空播放队列？", isPresented: $clear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { model.queue.removeAll() }
        }
        #endif
        .navigationTitle("播放队列")
    }
    private func play(_ file: CloudItem) {
        dismiss()
        model.play(file)
    }
}
