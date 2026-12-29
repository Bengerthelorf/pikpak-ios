import ActivityKit
import SwiftUI
import WidgetKit

struct IndexActivity: Widget {
    private let symbol = "doc.text.magnifyingglass"
    private var link: URL? { URL(string: AppGroup.scheme + "://library") }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: IndexAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("正在更新索引").font(.headline)
                    count(context.state.processed)
                        .font(.subheadline).foregroundStyle(.secondary)
                }.layoutPriority(1)
                Spacer(minLength: 0)
                elapsed(context.attributes.started)
            }
            .padding()
            .widgetURL(link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("PikPak", systemImage: symbol).foregroundStyle(.cyan)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    elapsed(context.attributes.started)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("正在更新索引")
                        Spacer()
                        count(context.state.processed)
                    }.font(.subheadline).padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: symbol).foregroundStyle(.cyan)
            } compactTrailing: {
                Text(context.state.processed, format: .number.notation(.compactName))
                    .font(.caption).monospacedDigit().minimumScaleFactor(0.65)
            } minimal: {
                Image(systemName: symbol).foregroundStyle(.cyan)
            }
            .widgetURL(link)
        }
    }

    private func count(_ value: Int) -> some View {
        HStack(spacing: 5) {
            Text("已处理")
            Text(value, format: .number).monospacedDigit().contentTransition(.numericText())
        }
    }

    private func elapsed(_ date: Date) -> some View {
        Text(date, style: .timer)
            .font(.subheadline.monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 92, alignment: .trailing)
    }
}
