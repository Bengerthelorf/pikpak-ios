import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PikPakWidgets: WidgetBundle {
    var body: some Widget {
        ContinueWatching()
        HomeFoldersWidget()
        TransferActivity()
        IndexActivity()
    }
}

private struct TransferActivity: Widget {
    private var link: URL? { URL(string: AppGroup.scheme + "://transfers") }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransferAttributes.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("PikPak 传输", systemImage: "arrow.up.arrow.down.circle.fill")
                        .font(.headline)
                    Spacer()
                    count(context.state)
                }
                ProgressView(value: context.state.progress)
                HStack {
                    Text(context.state.progress, format: .percent.precision(.fractionLength(0)))
                    Spacer()
                    speed(context.state)
                }.font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit().padding().widgetURL(link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("PikPak", systemImage: "arrow.up.arrow.down.circle.fill")
                }
                DynamicIslandExpandedRegion(.trailing) { count(context.state) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 5) {
                        ProgressView(value: context.state.progress)
                        HStack {
                            Text(context.state.progress, format: .percent.precision(.fractionLength(0)))
                            Spacer()
                            speed(context.state)
                        }.font(.caption).monospacedDigit()
                    }.padding(.top, 6)
                }
            } compactLeading: {
                Image(systemName: "arrow.up.arrow.down.circle.fill").foregroundStyle(.cyan)
            } compactTrailing: {
                Text(context.state.progress, format: .percent.precision(.fractionLength(0)))
                    .font(.caption).monospacedDigit()
            } minimal: {
                ProgressView(value: context.state.progress).progressViewStyle(.circular).tint(.cyan)
            }
            .widgetURL(link)
        }
    }

    private func count(_ state: TransferAttributes.ContentState) -> some View {
        HStack(spacing: 4) {
            Text("正在传输")
            Text(String(state.pending)).monospacedDigit()
        }.font(.subheadline)
    }

    private func speed(_ state: TransferAttributes.ContentState) -> some View {
        Text(ByteCountFormatter.string(fromByteCount: state.bytesPerSecond, countStyle: .file) + "/s")
    }
}
