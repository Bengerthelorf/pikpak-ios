import SwiftUI

struct LibrarySortMenu: View {
    @ObservedObject var model: Workspace
    @Binding var ranks: [String: Int]
    let preview: () -> Void

    var body: some View {
        Menu {
            ForEach(LibraryOrder.allCases) { field in
                Button {
                    if ranks.isEmpty && field == model.state.settings.browseOrder {
                        model.state.settings.orderDescending.toggle()
                    } else {
                        model.state.settings.browseOrder = field
                        ranks = [:]
                    }
                } label: {
                    if field == model.state.settings.browseOrder && ranks.isEmpty {
                        Label(field.label, systemImage: model.state.settings.orderDescending ? "arrow.down" : "arrow.up")
                    } else { Text(field.label) }
                }
            }
            Divider()
            Menu("分组") {
                ForEach(LibraryGrouping.allCases) { group in
                    Button {
                        model.state.settings.libraryGrouping = group
                        ranks = [:]
                    } label: {
                        if group == model.state.settings.libraryGrouping {
                            Label(group.title, systemImage: "checkmark")
                        } else { Text(group.title) }
                    }
                }
            }
            if !ranks.isEmpty { Button("结束随机排列") { ranks = [:] } }
            Button("随机排列", systemImage: "shuffle") {
                let ids = model.catalog.works.map(\.id).shuffled()
                ranks = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
            }
            Button("随机预览", systemImage: "play.rectangle", action: preview)
        } label: { Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44) }
        .accessibilityLabel("排序")
        .accessibilityIdentifier("library-sort")
    }
}
