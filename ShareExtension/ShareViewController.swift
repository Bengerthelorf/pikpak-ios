import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share extensions cannot launch the containing app or reuse its login.
/// Stage data only after confirmation and let the unlocked app choose a destination.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let input = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = input.flatMap { $0.attachments ?? [] }
        let text = input.compactMap { $0.attributedContentText?.string }.joined(separator: "\n")
        let screen = ShareReview(providers: providers, fallback: text) { [weak self] saved in
            if saved {
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }
        let host = UIHostingController(rootView: screen)
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }
}

private struct ShareReview: View {
    let providers: [NSItemProvider]
    let fallback: String
    let finish: (Bool) -> Void
    @State private var task: Task<Void, Never>?
    @State private var count = 0
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if AppGroup.container == nil {
                    Text("共享容器不可用。请检查主应用和扩展的 App Groups 签名。")
                } else {
                    Section {
                        ForEach(providers.indices, id: \.self) { offset in
                            let source = providers[offset]
                            Label {
                                Text(source.suggestedName ?? label(source)).lineLimit(2)
                            } icon: {
                                Image(systemName: symbol(source)).foregroundStyle(.blue)
                            }
                        }
                        if providers.isEmpty { Text(fallback).lineLimit(5) }
                    } header: { Text("待导入") } footer: {
                        Text("先保存在本机。请在 7 天内打开 PikPak，选择账号与保存位置。确认前不会上传。")
                    }
                    if task != nil { ProgressView(value: Double(count), total: Double(max(providers.count, 1))) }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("发送到 PikPak")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if let task { task.cancel() } else { finish(false) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存储") { receive() }
                        .disabled(task != nil || AppGroup.container == nil || (providers.isEmpty && fallback.isEmpty))
                }
            }
            .interactiveDismissDisabled(task != nil)
        }
        .onDisappear { task?.cancel() }
    }

    private func symbol(_ provider: NSItemProvider) -> String {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) { return "photo" }
        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) { return "film" }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return "doc" }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) { return "link" }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) { return "text.quote" }
        return "doc"
    }
    private func label(_ provider: NSItemProvider) -> String {
        switch symbol(provider) {
        case "link": NSLocalizedString("链接", comment: "")
        case "photo": NSLocalizedString("照片", comment: "")
        case "film": NSLocalizedString("视频", comment: "")
        case "text.quote": NSLocalizedString("文本", comment: "")
        default: NSLocalizedString("文件", comment: "")
        }
    }

    private func receive() {
        guard task == nil, let root = AppGroup.container else { return }
        error = nil
        count = 0
        task = Task {
            defer { task = nil }
            var packet = PendingImport(scope: nil)
            do {
                guard providers.count <= 30 else { throw InboxFailure.invalid }
                packet.scope = try AppGroup.profile(in: root)
                try packet.prepare(in: root)
                if providers.isEmpty { packet.text = fallback }
                for provider in providers {
                    try Task.checkCancellation()
                    switch symbol(provider) {
                    case "link":
                        packet.text += "\n" + (try await IncomingData.loadText(provider, type: .url))
                    case "text.quote":
                        packet.text += "\n" + (try await IncomingData.loadText(provider, type: .plainText))
                    default:
                        let file = try await IncomingData.copy(provider, directory: packet.folder(in: root))
                        packet.files.append(file)
                    }
                    guard packet.text.utf8.count <= 32768 else { throw InboxFailure.invalid }
                    count += 1
                }
                packet.text = packet.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !packet.empty, packet.text.utf8.count <= 32768 else { throw InboxFailure.invalid }
                try Task.checkCancellation()
                try packet.commit(in: root)
                finish(true)
            } catch {
                try? packet.discard(in: root)
                if Task.isCancelled { finish(false) }
                else if error is InboxFailure {
                    self.error = NSLocalizedString("无法读取这些项目。每次最多可分享 30 个文件和 32 KB 文本。", comment: "")
                } else { self.error = error.localizedDescription }
            }
        }
    }
}

private enum IncomingData {
    static func loadText(_ provider: NSItemProvider, type: UTType) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { value, error in
                if let error { continuation.resume(throwing: error); return }
                if let url = value as? URL, !url.isFileURL { continuation.resume(returning: url.absoluteString) }
                else if let text = value as? String { continuation.resume(returning: text) }
                else if let raw = value as? Data, raw.count <= 32768, let string = String(data: raw, encoding: .utf8) {
                    continuation.resume(returning: string)
                } else { continuation.resume(throwing: InboxFailure.unsupported) }
            }
        }
    }
    static func copy(_ provider: NSItemProvider, directory: URL) async throws -> PendingImport.File {
        let type = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first {
            $0.conforms(to: .data) && !$0.conforms(to: .url)
        }
        let suggested = provider.suggestedName
        if type == nil && provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            // Files can supply only public.file-url. Loading it as public.data
            // would import the URL's representation instead of its contents.
            return try await withCheckedThrowingContinuation { continuation in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, error in
                    do {
                        if let error { throw error }
                        guard let url = value as? URL, url.isFileURL else { throw InboxFailure.unsupported }
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        let file = try coordinatedCopy(url, suggested: suggested, directory: directory)
                        continuation.resume(returning: file)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
        let representation = type ?? .data
        return try await withCheckedThrowingContinuation { continuation in
            // The provider owns this URL until the completion handler returns.
            _ = provider.loadFileRepresentation(forTypeIdentifier: representation.identifier) { source, error in
                do {
                    if let error { throw error }
                    guard let source else { throw InboxFailure.unsupported }
                    let file = try PendingImport.File.stage(source, suggested: suggested,
                                                            extensionHint: representation.preferredFilenameExtension,
                                                            directory: directory)
                    continuation.resume(returning: file)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func coordinatedCopy(_ source: URL, suggested: String?, directory: URL) throws -> PendingImport.File {
        var outcome: Result<PendingImport.File, Error>?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            outcome = Result {
                try PendingImport.File.stage(url, suggested: suggested, extensionHint: nil, directory: directory)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw InboxFailure.unsupported }
        return try outcome.get()
    }
}
