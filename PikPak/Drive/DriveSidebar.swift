import SwiftUI
#if os(iOS)
import CoreTransferable
import UniformTypeIdentifiers

/// Only the main process can read the drag payload. A new account, or even a
/// new workspace for the same account, cannot take an in-flight drag.
extension DriveDrag: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: Keychain.domain + ".drive-reference", conformingTo: .data))
            .visibility(.ownProcess)
    }
}

struct DriveDragControls: ViewModifier {
    @ObservedObject var model: Workspace
    let item: CloudItem
    let selection: Set<String>
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled && !model.example {
            let source = DriveDrag(session: model.dragSession, ids: selection.contains(item.id) ? selection.sorted() : [item.id])
            if item.folder {
                content.draggable(source).modifier(ReceiveMove(model: model, folder: item))
            } else { content.draggable(source) }
        } else { content }
    }
}

private struct ReceiveMove: ViewModifier {
    @ObservedObject var model: Workspace
    let folder: CloudItem
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background(targeted ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .dropDestination(for: DriveDrag.self) { refs, _ in
                guard let services = model.native, !services.closed, services.accounts?.locked == false,
                      services.accounts?.current === model, model.confirmation == nil else { return false }
                do {
                    let items = try DriveDrag.resolve(refs, session: model.dragSession, to: folder, index: model.index,
                                                     lookup: model.file)
                    let detail = items.count == 1 ? items[0].name : String(items.count) + " " + L("项")
                    let message = detail + "\n→ " + (folder.id.isEmpty ? L("云盘") : folder.name)
                    model.confirmation = Confirmation(title: L("移动到这个文件夹？"), message: message,
                                                      action: L("移动"), destructive: false) { [weak services] in
                        guard let services, services.accounts?.locked == false else { return }
                        services.perform(.move(folder.id), files: items)
                    }
                    return true
                } catch {
                    model.error = error.localizedDescription
                    return false
                }
            } isTargeted: { targeted = $0 }
    }
}

#endif

struct DriveSidebar: View {
    @ObservedObject var model: Workspace

    private var trail: [CloudItem] { [.root] + model.folderTrail }
    private var current: CloudItem { trail.last ?? .root }
    private var children: [CloudItem] {
        FileOrder.name.sorted(model.rows(.folder(current)).filter(\.folder), descending: false)
    }

    var body: some View {
        List {
            Section {
                Button("最近打开", systemImage: "clock") { model.path = [.recent] }
                Button("收藏", systemImage: "star") { model.path = [.starred] }
                Button("分享", systemImage: "person.2") { model.path = [.shares] }
                Button("回收站", systemImage: "trash") { model.path = [.trash] }
                Button("空间分析", systemImage: "chart.pie") { model.showSpace() }
                #if os(iOS)
                if !model.example {
                    Button("操作记录", systemImage: "clock.arrow.circlepath") { model.present(.operations) }
                }
                #endif
            }
            let tabs = model.tabSnapshot
            Section {
                ForEach(tabs.pages) { page in
                    Button { model.showTab(page.id) } label: {
                        Label(page.title, systemImage: page.id == tabs.active ? "checkmark.circle.fill" : "square")
                            .lineLimit(1)
                    }
                    #if os(iOS)
                    .contextMenu {
                        Button("关闭标签页", systemImage: "xmark") { model.closeTab(page.id) }
                    }
                    #endif
                }
                Button("新建标签页", systemImage: "plus") { model.newTab() }.disabled(!tabs.canOpen)
            } header: {
                Button("文件夹标签页") { model.showingTabs = true }
            }
            if !model.state.navigation.pinned.isEmpty {
                Section("已置顶") {
                    ForEach(model.state.navigation.pinned) { pin in
                        folderButton(model.file(pin.id) ?? pin.item, level: 0) { model.jump(pin) }
                    }
                }
            }
            Section("目录") {
                ForEach(Array(trail.enumerated()), id: \.element.id) { depth, folder in
                    folderButton(folder, level: depth) {
                        model.path = Array(trail.dropFirst().prefix(depth)).map(Place.folder)
                    }
                }
                ForEach(children) { child in
                    folderButton(child, level: trail.count) {
                        model.path = model.folderTrail.map(Place.folder) + [.folder(child)]
                    }
                }
            }
            if let account = model.account, !model.state.settings.browsing.quotas.isEmpty {
                Section("容量与流量") {
                    QuotaSummary(info: account, preferences: model.state.settings.browsing)
                }
            }
            if !model.state.navigation.visited.isEmpty {
                Section("最近访问的文件夹") {
                    ForEach(model.state.navigation.visited) { folder in
                        folderButton(model.file(folder.id) ?? folder.item, level: 0) { model.jump(folder) }
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(.sidebar)
        #else
        .listStyle(.plain)
        #endif
        .navigationTitle("位置")
        #if os(iOS)
        .task(id: current.id) {
            if model.folders[current.id] == nil { await model.refresh(.folder(current), ifNeeded: true) }
        }
        #else
        .onAppear { if model.folders[current.id] == nil { model.load(.folder(current)) } }
        #endif
    }

    private func folderButton(_ folder: CloudItem, level: Int, open: @escaping () -> Void) -> some View {
        let selected = folder.id == current.id && (model.path.isEmpty || model.path.last?.folder != nil)
        return Button(action: open) {
            Label(folder.name, systemImage: selected ? "folder.fill" : "folder")
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .padding(.leading, CGFloat(min(4, level)) * 12)
                .contentShape(Rectangle())
        }
        #if os(iOS)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(ReceiveMove(model: model, folder: folder))
        .contextMenu {
            Button("在新标签页中打开", systemImage: "plus.square.on.square") { model.newTab(folder) }
                .disabled(!model.driveTabs.canOpen)
            if !folder.id.isEmpty {
                Button(model.state.navigation.pinned.contains(where: { $0.id == folder.id }) ? L("取消置顶") : L("置顶文件夹"),
                    systemImage: "pin") { model.state.navigation.togglePin(folder) }
            }
        }
        #else
        .font(.body.weight(selected ? .semibold : .regular))
        #endif
    }
}
