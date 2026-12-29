#if os(iOS)
import SwiftUI
import AVKit

struct PlayerAccessory: ViewModifier {
    @ObservedObject var model: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            playerBar(content).tabBarMinimizeBehavior(reduceMotion ? .never : .onScrollDown)
        } else { playerBar(content) }
        #else
        playerBar(content)
        #endif
    }

    @ViewBuilder private func playerBar(_ content: Content) -> some View {
        if let native = model.native {
            content.modifier(AccessoryPlacement(player: native.player, model: model))
        } else { content }
    }
}

private struct AccessoryPlacement: ViewModifier {
    @ObservedObject var player: PlayerSession
    @ObservedObject var model: Workspace
    private var visible: Bool { player.item != nil && !player.inPicture && !model.showingPlayer }

    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.3)
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: visible) { attached }
        } else if #available(iOS 26.0, *) {
            content.tabViewBottomAccessory { if visible { attached } }
        } else {
            legacy(content)
        }
        #elseif compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.tabViewBottomAccessory { if visible { attached } }
        } else {
            legacy(content)
        }
        #else
        legacy(content)
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    @ViewBuilder private var attached: some View {
        if let file = player.item { InlineAwarePlayer(model: model, player: player, file: file) }
    }
    #endif

    private func legacy(_ content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if visible { compact.background(.bar) }
        }
    }

    @ViewBuilder private var compact: some View {
        if let file = player.item {
            MiniPlayer(model: model, player: player, file: file)
        }
    }
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
private struct InlineAwarePlayer: View {
    @ObservedObject var model: Workspace
    @ObservedObject var player: PlayerSession
    let file: CloudItem
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayer(model: model, player: player, file: file, inline: placement == .inline)
    }
}
#endif

private struct MiniPlayer: View {
    @ObservedObject var model: Workspace
    @ObservedObject var player: PlayerSession
    let file: CloudItem
    var inline = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                model.showingPlayer = true
            } label: {
                HStack(spacing: 10) {
                    Artwork(file: file, url: model.artwork(file), example: false, radius: 6)
                        .frame(width: inline ? 30 : 38, height: inline ? 30 : 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.displayName(file)).font(.subheadline.weight(.medium)).lineLimit(1)
                        ProgressView(value: min(player.position / max(player.duration, 1), 1)).controlSize(.mini)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
            }.accessibilityLabel(player.playing ? L("暂停") : L("播放"))
            if !inline {
                Button { model.present(.queue) } label: {
                    Image(systemName: "list.bullet").frame(width: 44, height: 44)
                }.accessibilityLabel("播放队列")
                Button { player.stop() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("停止播放")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inline ? 6 : 12).frame(minHeight: inline ? 44 : 50)
        .environment(\.imageStorage, model.native?.images)
        .contextMenu {
            Button("播放队列", systemImage: "list.bullet") { model.present(.queue) }
            if player.nextFile != nil { Button("下一项", systemImage: "forward.end") { player.advance() } }
            Button("停止播放", systemImage: "stop") { player.stop() }
        }
    }
}

struct AirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = .white
        view.activeTintColor = .systemBlue
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif
