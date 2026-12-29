#if os(iOS)
import SwiftUI
import QuickLook
import Photos
import UniformTypeIdentifiers

extension NativeServices {
    func preview(_ item: CloudItem, local: URL? = nil) {
        if item.kind == .archive, local == nil {
            model?.present(.archive(item))
            return
        }
        run(L("正在打开文件")) { services, workspace in
            if let local = local ?? services.transfers.downloaded(item.id) {
                services.showDocument(local, file: item)
                return
            }
            let limit = item.kind == .torrent ? 16 << 20 : 48 << 20
            if (item.bytes ?? 0) > Int64(limit) {
                workspace.confirmation = Confirmation(title: L("下载后打开？"),
                    message: L("文件较大，可下载到离线库后打开。"), action: L("下载")) { [weak self] in self?.download([item]) }
                return
            }
            let bytes = try await services.client.read(item, limit: limit)
            try Task.checkCancellation()
            if item.kind == .torrent { workspace.present(.torrent(try Torrent(bytes))); return }
            let path = services.disk.cache.appendingPathComponent("Documents/" + UUID().uuidString, isDirectory: true)
            let url = path.appendingPathComponent(try item.name.fileName())
            try await Task.detached {
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            }.value
            try Task.checkCancellation()
            workspace.present(.preview(url, item))
        }
    }

    func openDocument(_ url: URL) {
        guard url.isFileURL, ["zip", "torrent"].contains(url.pathExtension.lowercased()) else {
            report(PikError.badArchive); return
        }
        run(L("正在读取文件")) { services, _ in
            let dir = services.disk.cache.appendingPathComponent("Documents/" + UUID().uuidString, isDirectory: true)
            let local = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let copy = dir.appendingPathComponent(try url.lastPathComponent.fileName())
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                guard try ContentID.length(url) <= Int64(UInt32.max) else { throw PikError.oversized }
                try FileManager.default.copyItem(at: url, to: copy)
                return copy
            }.value
            let file = CloudItem(id: UUID().uuidString, name: local.lastPathComponent)
            services.showDocument(local, file: file)
        }
    }

    private func showDocument(_ url: URL, file: CloudItem) {
        if file.fileExtension == "zip" { model?.present(.zip(url)) }
        else if file.kind == .torrent {
            run(L("正在读取种子")) { _, model in
                let torrent = try await Task.detached {
                    guard try ContentID.length(url) <= 16 << 20 else { throw PikError.oversized }
                    return try Torrent(Data(contentsOf: url))
                }.value
                model.present(.torrent(torrent))
            }
        } else { model?.present(.preview(url, file)) }
    }
}

struct FilePreview: View {
    @ObservedObject var model: Workspace
    var file: CloudItem
    var url: URL
    @State private var text: String?
    @State private var saving = false
    @State private var saved = false

    var body: some View {
        Group {
            if let text {
                ScrollView {
                    Text(verbatim: text).font(.body.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            } else if QLPreviewController.canPreview(url as NSURL) {
                DocumentPreview(url: url)
            } else {
                ContentUnavailableView {
                    Label("无法预览此格式", systemImage: file.kind.symbol)
                } actions: {
                    SwiftUI.ShareLink(item: url) { Label("用其他应用打开", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle(file.name)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if [.video, .image].contains(file.kind) {
                    Button(saved ? L("已保存") : L("存入照片"), systemImage: saved ? "checkmark" : "photo.badge.arrow.down") { savePhoto() }
                        .disabled(saving || saved)
                }
                SwiftUI.ShareLink(item: url)
            }
        }
        .task(id: url) {
            guard ["txt","srt","vtt","ass","ssa","ini","xml","csv","log","json","md","toml","yaml","yml"].contains(file.fileExtension)
            else { return }
            let fileURL = url
            text = await Task.detached { () -> String? in
                guard let count = try? ContentID.length(fileURL), count <= 3 << 20,
                      let data = try? Data(contentsOf: fileURL) else { return nil }
                return TextEncoding.decode(data)
            }.value
        }
    }

    private func savePhoto() {
        saving = true
        Task {
            defer { saving = false }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { model.error = PikError.denied.localizedDescription; return }
            let source = url, type: PHAssetResourceType = file.kind == .video ? .video : .photo
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: type, fileURL: source, options: nil)
                }
                saved = true
            } catch { model.native?.report(error) }
        }
    }
}

struct DocumentPreview: UIViewControllerRepresentable {
    var url: URL
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let preview = QLPreviewController()
        preview.dataSource = context.coordinator
        return preview
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            controller.reloadData()
        }
    }
}

struct FolderExport: UIViewControllerRepresentable {
    let directory: URL
    var completion: (Bool) -> Void
    final class Delegate: NSObject, UIDocumentPickerDelegate {
        let completion: (Bool) -> Void
        init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { completion(!urls.isEmpty) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(false) }
    }
    func makeCoordinator() -> Delegate { Delegate(completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [directory], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
#endif
