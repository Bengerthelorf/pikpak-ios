import SwiftUI

extension Workspace {
    var restrictedEnabled: Bool {
        #if os(iOS)
        native?.keys.adultEnabled == true
        #else
        false
        #endif
    }

    var libraryVisibility: LibraryVisibility {
        LibraryVisibility(state.settings, enabled: restrictedEnabled)
    }

    var recentRows: [HistoryEntry] {
        #if os(iOS)
        let ready = native?.catalogReady != false || libraryFolders.isEmpty
        #else
        let ready = true
        #endif
        return libraryVisibility.recent(history, catalog: catalog, library: state.library, index: index, ready: ready)
    }
}

struct LibraryDisplaySettings: View {
    @ObservedObject var model: Workspace

    var body: some View {
        Form {
            Section {
                Toggle("以列表浏览影视库", isOn: $model.state.settings.browsing.libraryList)
            }
            Section {
                ForEach(Shelf.allCases.filter { $0 != .restricted || model.restrictedEnabled }) { kind in
                    Toggle(kind.title, isOn: Binding(get: { model.libraryVisibility.offers(kind) }, set: { shown in
                        model.state.settings.browsing.showCategory(kind, visible: shown)
                        if !shown {
                            if model.state.settings.lastCategory == kind { model.state.settings.lastCategory = nil }
                            if model.state.library.customRules.contains(where: {
                                $0.id == model.state.settings.lastCollection && $0.category == kind
                            }) { model.state.settings.lastCollection = nil }
                        }
                    }))
                }
                if model.state.settings.browsing.hiddenCategories?.isEmpty == false {
                    Button("恢复全部分类") { model.state.settings.browsing.hiddenCategories = nil }
                }
            } footer: {
                Text("隐藏的分类不会出现在影视库和最近打开中。云盘文件和播放进度会保留。")
            }
            #if os(iOS)
            if model.libraryVisibility.offers(.restricted) {
                Section {
                    Toggle("在继续观看中显示", isOn: $model.state.settings.libraryPrivacy.showInContinue)
                    Toggle("在全部作品中显示", isOn: $model.state.settings.libraryPrivacy.expandByDefault)
                } header: {
                    Text("成人影片")
                } footer: {
                    Text("仅对这台设备生效。继续观看也包括云盘的最近打开。主屏幕小组件始终排除此分类。")
                }
            }
            #endif
        }
        .navigationTitle("显示的分类")
    }
}
