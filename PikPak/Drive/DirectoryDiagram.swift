#if os(iOS)
import SwiftUI

struct DirectoryDiagram: View {
    let map: DirectoryMap
    let totals: [String: FolderTotal]
    @Binding var expanded: Set<String>
    let open: (CloudItem) -> Void
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 213
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 68

    private func bounded(_ scale: CGFloat) -> CGFloat { min(1.6, max(0.7, scale)) }

    var body: some View {
        let scale = bounded(zoom * pinch)
        let column = width * scale + 50
        let row = height * scale + 24
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Path { path in
                    for node in map.nodes {
                        guard let parent = node.parent else { continue }
                        let x = column * CGFloat(node.depth)
                        let startY = row * (CGFloat(map.nodes[parent].row) + 0.5)
                        let endY = row * (CGFloat(node.row) + 0.5)
                        path.move(to: CGPoint(x: x - 25, y: startY))
                        path.addCurve(to: CGPoint(x: x + 25, y: endY),
                                      control1: CGPoint(x: x + 12, y: startY),
                                      control2: CGPoint(x: x - 12, y: endY))
                    }
                }
                .stroke(.secondary.opacity(0.45), lineWidth: 1.5)
                .accessibilityHidden(true).allowsHitTesting(false)
                ForEach(map.nodes) { node in
                    cell(node).frame(width: width, height: height)
                        .background(.background, in: .rect(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary))
                        .scaleEffect(scale)
                        .position(x: column * (CGFloat(node.depth) + 0.5), y: row * (CGFloat(node.row) + 0.5))
                }
            }
            .frame(width: column * CGFloat(map.columns), height: row * CGFloat(map.rows))
            .padding(.vertical, 20)
        }
        .defaultScrollAnchor(.leading)
        .background(Color(uiColor: .systemGroupedBackground))
        .simultaneousGesture(MagnifyGesture()
            .updating($pinch) { event, value, _ in value = event.magnification }
            .onEnded { value in zoom = bounded(zoom * value.magnification) })
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if map.truncated {
                    Text("仅显示部分目录，请收起其他分支或切换到列表。")
                        .font(.footnote).multilineTextAlignment(.center).padding(.horizontal)
                }
                HStack(spacing: 6) {
                    Button("缩小", systemImage: "minus") { zoom = bounded(zoom - 0.15) }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                    Button { zoom = 1 } label: {
                        Text(Double(zoom), format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }.frame(minWidth: 64)
                    Button("放大", systemImage: "plus") { zoom = bounded(zoom + 0.15) }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                .padding(4).floatingPanel()
            }.padding(.bottom, 8)
        }
    }

    private func cell(_ node: DirectoryMap.Node) -> some View {
        HStack(spacing: 0) {
            Button { open(node.file) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(node.file.name).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle)
                        if let size = totals[node.id] {
                            Text(Display.bytes(size.bytes)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(.leading).frame(maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if node.expandable {
                let isExpanded = expanded.contains(node.id)
                Button {
                    if !expanded.insert(node.id).inserted { expanded.remove(node.id) }
                } label: {
                    Image(systemName: isExpanded ? "minus.circle" : "plus.circle")
                        .frame(width: 44, height: 54).contentShape(Rectangle())
                }.accessibilityLabel(isExpanded ? L("收起") : L("展开"))
            }
        }
    }
}
#endif
