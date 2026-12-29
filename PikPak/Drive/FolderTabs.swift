import SwiftUI

struct FolderTabs: View {
    @ObservedObject var model: Workspace
    var body: some View {
        let tabs = model.tabSnapshot
        NavigationStack {
            List {
                Section {
                    Button("新建标签页", systemImage: "plus") { model.newTab() }
                        .disabled(!tabs.canOpen)
                } footer: {
                    if !tabs.canOpen { Text("最多可以打开 8 个文件夹标签页。") }
                }
                Section {
                    ForEach(tabs.pages) { page in
                        HStack(spacing: 6) {
                            Button { model.showTab(page.id) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: tabs.active == page.id ? "checkmark.circle.fill" : "folder")
                                        .foregroundStyle(tabs.active == page.id ? Color.blue : Color.secondary)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(page.title).lineLimit(1)
                                        if let query = page.filter?.term.nonempty {
                                            Label(query, systemImage: "magnifyingglass")
                                                .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                        } else {
                                            Text(page.trail.isEmpty ? L("云盘根目录") : "/" + page.trail.map(\.name).joined(separator: "/"))
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                        }
                                    }
                                    Spacer()
                                }
                                .frame(minHeight: 48)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("drive-tab-" + page.id.uuidString)
                            if tabs.pages.count > 1 {
                                Button { model.closeTab(page.id) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(L("关闭标签页") + " " + page.title)
                            }
                        }
                    }
                } footer: {
                    Text("每个标签页分别保留所在目录、搜索和排列方式。")
                }
            }
            .navigationTitle("文件夹标签页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { model.showingTabs = false } }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}

struct DriveNavigation: View {
    @ObservedObject var model: Workspace
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            #if os(iOS)
            NavigationSplitView {
                DriveSidebar(model: model)
                    .navigationSplitViewColumnWidth(min: 236, ideal: 280, max: 360)
            } detail: { stack }
            .navigationSplitViewStyle(.balanced)
            #else
            // The preview uses the same sidebar and navigation state, with
            // explicit column sizing in place of iPadOS split-view controls.
            HStack(spacing: 0) {
                NavigationStack { DriveSidebar(model: model) }.frame(width: 246)
                Divider()
                stack.frame(maxWidth: .infinity)
            }
            #endif
        } else { stack }
    }

    private var stack: some View {
        NavigationStack(path: $model.path) {
            Group {
                #if arch(wasm32)
                if model.area == .drive { DrivePage(model: model, place: .folder(.root)) }
                #else
                DrivePage(model: model, place: .folder(.root))
                #endif
            }
                .navigationDestination(for: Place.self) { place in
                    DriveDestination(model: model, place: place)
                }
        }
        .id(model.driveTabs.active)
    }
}
