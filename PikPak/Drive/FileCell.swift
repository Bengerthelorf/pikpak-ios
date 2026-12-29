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
            FileIcon(model: model, file: file, large: tile)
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
    @ObservedObject var model: Workspace
    let file: CloudItem
    var large = true
    private var art: URL? {
        return file.thumbnail ?? model.index?.totals[file.id]?.cover
    }
    private var chosenArt: CloudItem {
        guard model.example, let id = model.state.annotations[file.id]?.coverID,
              let source = model.index?.snapshot.rows[id], model.index?.path(source).contains(where: { $0.id == file.id }) == true
        else { return file }
        return source
    }

    private var showArt: Bool {
        model.covers && (art != nil || (model.example && SampleSpace.scene(chosenArt) != nil))
    }

    private var sampleCover: some View {
        Artwork(file: chosenArt, url: art, example: model.example, radius: large ? 7 : 4,
                width: large ? 74 : 42, height: large ? 45 : 26)
            .frame(width: large ? 74 : 42, height: large ? 45 : 26)
            .overlay { RoundedRectangle(cornerRadius: large ? 7 : 4).stroke(.white.opacity(0.5), lineWidth: 1) }
            .offset(y: large ? 5 : 3)
    }

    var body: some View {
        if file.folder {
            ZStack {
                #if os(iOS)
                Image(systemName: "folder.fill")
                    .resizable().scaledToFit()
                    .foregroundStyle(LinearGradient(colors: [Color(rgb: 0x79d9ff), Color(rgb: 0x2995ef)],
                                                    startPoint: .top, endPoint: .bottom))
                #else
                FolderGlyph(large: large)
                #endif
                #if os(iOS)
                if model.covers && !model.example {
                    FolderMosaic(model: model, folder: file, large: large)
                } else if model.example && showArt { sampleCover }
                #else
                if showArt { sampleCover }
                #endif
            }
            .padding(large ? 3 : 2)
        } else if showArt {
            ZStack(alignment: .bottomLeading) {
                Artwork(file: file, url: art, example: model.example, radius: large ? 9 : 5, width: large ? 89 : 48, height: large ? 62 : 38)
                if file.kind == .video {
                    Image(systemName: "play.fill").font(.caption2).foregroundStyle(.white).padding(6)
                }
            }
            .frame(width: large ? 89 : 48, height: large ? 62 : 38)
        } else {
            ZStack {
                #if os(iOS)
                Image(systemName: "doc.fill").resizable().scaledToFit()
                    .foregroundStyle(Color.secondary.opacity(0.14))
                #else
                let w: CGFloat = large ? 51 : 29
                let h: CGFloat = large ? 66 : 38
                let fold = w * 0.28
                ZStack(alignment: .topLeading) {
                    Path { page in
                        page.move(to: CGPoint(x: 0, y: 0))
                        page.addLine(to: CGPoint(x: w - fold, y: 0))
                        page.addLine(to: CGPoint(x: w, y: fold))
                        page.addLine(to: CGPoint(x: w, y: h))
                        page.addLine(to: CGPoint(x: 0, y: h))
                        page.closeSubpath()
                    }.fill(LinearGradient(colors: [Color(rgb: 0xf2f5f8), Color(rgb: 0xdce2ea)],
                                           startPoint: .top, endPoint: .bottom))
                    Path { edge in
                        edge.move(to: CGPoint(x: w - fold, y: 0))
                        edge.addLine(to: CGPoint(x: w, y: fold))
                        edge.addLine(to: CGPoint(x: w - fold, y: fold))
                        edge.closeSubpath()
                    }.fill(Color(rgb: 0xc1ccd8))
                }
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: large ? 6 : 3))
                #endif
                if file.fileExtension == "pdf" {
                    Text("PDF").font(.caption2.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: file.kind.symbol).font(large ? .title2 : .caption)
                        .foregroundStyle(file.kind == .audio ? Color.pink : Color.blue)
                }
            }.padding(3)
        }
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
                    FileIcon(model: model, file: current).frame(width: 110, height: 86)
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
