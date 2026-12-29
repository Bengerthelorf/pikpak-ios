#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

extension NativeServices {
    func requestLink(_ action: LinkDestination, file: CloudItem) {
        guard let model, !closed else { return }
        model.confirmation = Confirmation(title: action.title, message: file.name + "\n\n" + action.warning,
                                           action: action == .copy ? L("拷贝") : L("打开"), destructive: false) { [weak self] in
            self?.run(L("正在获取链接")) { service, model in
                let quality = model.quality
                let details = try await service.client.details(file.id)
                try Task.checkCancellation()
                let target = try action.link(for: file, details: details, quality: quality)
                try await service.handOff(target, to: action)
                if action == .copy { model.linkCopied = true }
            }
        }
    }

    func handOff(_ target: URL, to action: LinkDestination) async throws {
        guard let model, !closed, accounts?.current === model, accounts?.locked == false,
              UIApplication.shared.applicationState == .active else { throw PikError.ownerChanged }
        try Task.checkCancellation()
        if action == .copy {
            guard target.absoluteString.asHTTPS != nil else { throw PikError.invalidInput }
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: target.absoluteString]],
                                          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        } else {
            guard await UIApplication.shared.open(target, options: [:]) else { throw PlayerLinkError() }
            player.pause()
        }
    }
}

private struct PlayerLinkError: LocalizedError {
    var errorDescription: String? { L("无法打开播放器。请检查是否已安装，或使用拷贝链接。") }
}

struct PlaybackHandoff: View {
    @ObservedObject var model: Workspace
    @ObservedObject var player: PlayerSession
    @State private var request: LinkDestination?
    @State private var error: String?
    @State private var busy = false
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let item = player.item {
                Section {
                    Label(item.name, systemImage: item.kind.symbol)
                    if let source = player.source {
                        LabeledContent("画质", value: source.title)
                    }
                }
                if let local = player.source?.url, player.local, local.isFileURL {
                    Section {
                        SwiftUI.ShareLink(item: local) { Label("用其他应用打开", systemImage: "square.and.arrow.up") }
                    } footer: { Text("接收应用可能会保留离线文件的副本。") }
                } else if player.source?.available == true {
                    Section {
                        ForEach([LinkDestination.vlc, .infuse]) { option in
                            Button(option.title, systemImage: "arrow.up.forward.app") { request = option }
                        }
                        Button(copied ? L("已拷贝播放链接") : L("拷贝播放链接"),
                               systemImage: copied ? "checkmark" : "doc.on.doc") { request = .copy }
                    } footer: {
                        Text("使用当前画质的链接。外部播放器中的观看进度无法自动传回。")
                    }.disabled(busy)
                } else {
                    Text("当前没有可用的资源。")
                }
            }
        }
        .navigationTitle("使用外部播放器")
        .confirmationDialog(request == .copy ? L("拷贝播放链接") : request?.title ?? "",
                            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                            titleVisibility: .visible, presenting: request) { action in
            Button(action == .copy ? L("拷贝") : L("打开")) { perform(action) }
            Button("取消", role: .cancel) {}
        } message: { action in Text(action.warning) }
        .alert(L("无法完成操作"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: { Text(error ?? "") }
    }

    private func perform(_ action: LinkDestination) {
        guard !busy, let service = model.native, let source = player.source,
              source.available, !player.local, let url = source.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard player.source == source else { throw PikError.stale }
                let target = try action.destination(for: url)
                try await service.handOff(target, to: action)
                if action == .copy { copied = true } else { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
