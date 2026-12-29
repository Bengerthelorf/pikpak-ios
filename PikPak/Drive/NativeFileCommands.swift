#if os(iOS)
import SwiftUI

struct NativeFileCommands: View {
    @ObservedObject var model: Workspace
    let item: CloudItem
    let inTrash: Bool

    var body: some View {
        if !model.example {
            if inTrash {
                Button("恢复", systemImage: "arrow.uturn.backward") { model.native?.perform(.restore, files: [item]) }
                Button("永久删除", systemImage: "trash", role: .destructive) { model.confirmDelete([item], permanently: true) }
            } else {
                Button("分享", systemImage: "square.and.arrow.up") { model.createShare([item]) }
                if item.folder, let services = model.native, AppGroup.container != nil, services.accounts?.requiresUnlock == false {
                    let shown = model.state.homeFolders.entries.contains { $0.folder.id == item.id }
                    Button(shown ? L("从小组件移除") : L("添加到小组件"),
                           systemImage: shown ? "minus.rectangle" : "plus.rectangle") {
                        services.updateHomeFolder(item)
                    }
                }
                if !item.folder {
                    Button("拷贝下载链接", systemImage: "link") { model.native?.requestLink(.copy, file: item) }
                }
                Button("重命名", systemImage: "pencil") { model.present(.rename([item])) }
                Button("移动", systemImage: "folder") { model.present(.folders(.move([item]))) }
                Button("拷贝", systemImage: "doc.on.doc") { model.present(.folders(.copy([item]))) }
                if item.kind.playable {
                    Menu("播放选项", systemImage: "play.circle") {
                        Button("从头播放") { model.play(item, fromStart: true) }
                        Button("接下来播放") { model.queue.removeAll { $0.id == item.id }; model.queue.insert(item, at: 0) }
                        Button("播放队列") { model.present(.queue) }
                        Button("清除播放缓存") { model.native?.clearStream(item) }
                        Menu("使用外部播放器") {
                            ForEach([LinkDestination.vlc, .infuse]) { target in
                                Button(target.title) { model.native?.requestLink(target, file: item) }
                            }
                        }
                    }
                }
                if item.folder {
                    Button("目录树", systemImage: "list.bullet.indent") { model.showTree(item) }
                }
                Button("查看所在目录", systemImage: "folder.badge.questionmark") { model.native?.locate(item) }
                if model.history.contains(where: { $0.id == item.id }) {
                    Button("移除观看记录", systemImage: "clock.badge.xmark") { model.removeHistory([item.id]) }
                }
                Divider()
                Button("移到回收站", systemImage: "trash", role: .destructive) { model.confirmDelete([item], permanently: false) }
            }
        }
    }
}

struct SelectionActions: View {
    @ObservedObject var model: Workspace
    let files: [CloudItem]
    let place: Place
    @Binding var selected: Set<String>
    @Binding var selecting: Bool

    private func finish(_ action: () -> Void) {
        action()
        selecting = false
        selected.removeAll()
    }

    var body: some View {
        HStack(spacing: 4) {
            if place == .trash {
                Button("恢复", systemImage: "arrow.uturn.backward") { finish { model.native?.perform(.restore, files: files) } }
                Spacer()
                Button("永久删除", systemImage: "trash", role: .destructive) { finish { model.confirmDelete(files, permanently: true) } }
            } else {
                Button("共享", systemImage: "square.and.arrow.up") { finish { model.createShare(files) } }
                Spacer()
                Button("移动", systemImage: "folder") { finish { model.present(.folders(.move(files))) } }
                Spacer()
                Button("下载", systemImage: "arrow.down.circle") { finish { model.download(files) } }
                Spacer()
                Button("删除", systemImage: "trash", role: .destructive) { finish { model.confirmDelete(files, permanently: false) } }
                Spacer()
                Menu {
                    Button("拷贝", systemImage: "doc.on.doc") { finish { model.present(.folders(.copy(files))) } }
                    Button("重命名", systemImage: "pencil") { finish { model.present(.rename(files)) } }
                        .disabled(Set(files.map(\.parent)).count != 1)
                    Button("收藏", systemImage: "star") { finish { model.native?.perform(.star(true), files: files) } }
                    Button("取消收藏", systemImage: "star.slash") { finish { model.native?.perform(.star(false), files: files) } }
                    Button("加入播放队列", systemImage: "text.badge.plus") {
                        finish { model.queue = (model.queue + files.filter { $0.kind.playable }).unique(by: \.id) }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                .accessibilityLabel("更多操作")
            }
        }
        .font(.title3)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.large)
        .disabled(files.isEmpty)
        .padding(.horizontal, 22)
        .frame(maxWidth: 520, minHeight: 52)
        .floatingPanel()
        .padding(.horizontal).padding(.bottom, 6)
    }
}
#endif
