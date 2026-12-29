import SwiftUI

struct FileCell: View {
    @ObservedObject var model: Workspace
    let file: CloudItem
    var tile: Bool
    var selection: Bool?
    var showDisclosure = true

    var body: some View {
        if tile {
            VStack(spacing: 5) {
                icon.frame(width: 94, height: 76)
                Text(file.name).font(.subheadline).lineLimit(2).multilineTextAlignment(.center)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 14) {
                icon.frame(width: 54, height: 46)
                VStack(alignment: .leading, spacing: 5) {
                    Text(file.name).font(.body).lineLimit(2)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if showDisclosure && selection == nil && file.folder {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 10)
        }
    }

    private var subtitle: String {
        if file.folder {
            if let color = model.state.annotations[file.id]?.color { return color.title + " · " + file.kind.title }
            if !model.state.settings.browsing.folderStats { return file.kind.title }
            if let children = model.folders[file.id] ?? model.index?.children[file.id] {
                return String(children.count) + " " + L("项")
            }
            if let stats = model.index?.totals[file.id] { return String(stats.files + stats.folders) + " " + L("项") }
        }
        return file.bytes.map(Display.bytes) ?? file.kind.title
    }

    private var icon: some View {
        ZStack(alignment: .bottomTrailing) {
            FileIcon(file: file, large: tile)
            if let mark = model.state.annotations[file.id]?.color {
                Circle().fill(mark.color).frame(width: 13, height: 13)
                    .overlay(Circle().stroke(.background, lineWidth: 1.5))
                    .offset(x: -18).accessibilityLabel(mark.title)
            }
            if let selection {
                Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selection ? Color.blue : Color.secondary)
                    .background(.background, in: Circle())
            } else if file.starred {
                Image(systemName: "star.fill").font(.caption.bold()).foregroundStyle(.orange)
                    .padding(3).background(.background, in: Circle())
            }
        }
    }
}

struct FileIcon: View {
    let file: CloudItem
    var large = true

    private var symbol: String {
        if file.folder { return "folder.fill" }
        if file.fileExtension == "pdf" { return "doc.richtext.fill" }
        return file.kind.symbol
    }

    var body: some View {
        Image(systemName: symbol)
            .resizable().scaledToFit()
            .foregroundStyle(file.folder ? Color.blue : Color.secondary)
            .padding(file.folder ? 2 : (large ? 9 : 5))
            .accessibilityHidden(true)
    }
}

struct FileCommands: View {
    @ObservedObject var model: Workspace
    let item: CloudItem
    var inTrash = false
    var includeDetails = true

    var body: some View {
        if !inTrash {
            Button(item.starred ? L("取消收藏") : L("收藏"), systemImage: item.starred ? "star.slash" : "star") { model.toggleStar(item) }
            if item.folder {
                let pinned = model.state.navigation.pinned.contains { $0.id == item.id }
                Button(pinned ? L("取消置顶") : L("置顶文件夹"), systemImage: pinned ? "pin.slash" : "pin") {
                    model.state.navigation.togglePin(item)
                }
                Button("在新标签页中打开", systemImage: "plus.square.on.square") { model.newTab(item) }
                    .disabled(!model.driveTabs.canOpen)
                Button("加入影视库", systemImage: "film") { model.addLibrary(item) }
            }
            if item.kind == .video {
                Button("片名与版本", systemImage: "film") { model.showVersions(item) }
            }
            if item.kind.playable {
                Button("加入播放队列", systemImage: "text.badge.plus") {
                    if !model.queue.contains(where: { $0.id == item.id }) { model.queue.append(item) }
                }
            }
            Button("下载", systemImage: "arrow.down.circle") { model.download([item]) }
            if includeDetails {
                Button("显示简介", systemImage: "info.circle") { model.area = .drive; model.path.append(.detail(item)) }
            }
        }
        if !includeDetails && model.example {
            ExampleCommands(model: model, item: item, trashed: inTrash)
        }
        #if os(iOS)
        NativeFileCommands(model: model, item: item, inTrash: inTrash)
        #endif
    }
}

struct ItemDetails: View {
    @ObservedObject var model: Workspace
    let file: CloudItem

    var body: some View {
        let current = model.file(file.id) ?? file
        List {
            Section {
                VStack(spacing: 12) {
                    FileIcon(file: current).frame(width: 110, height: 86)
                    Text(current.name).font(.headline).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 14)
                LabeledContent("种类", value: current.kind.title)
                if let size = current.bytes ?? model.index?.totals[current.id]?.bytes {
                    LabeledContent("大小", value: Display.bytes(size))
                }
                if let date = current.modified {
                    #if os(iOS)
                    LabeledContent("修改日期", value: date.formatted(date: .abbreviated, time: .shortened))
                    #else
                    LabeledContent("修改日期", value: String(date.ISO8601Format().prefix(10)))
                    #endif
                }
            }
            let inTrash = model.trash.contains(where: { $0.id == current.id })
            if !inTrash { ItemAnnotations(model: model, file: current) }
            Section {
                FileCommands(model: model, item: current, inTrash: inTrash, includeDetails: false)
            }
        }
        .navigationTitle("简介")
        .navigationBarTitleDisplayMode(.inline)
    }
}
