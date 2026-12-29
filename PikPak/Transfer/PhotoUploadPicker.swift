#if os(iOS)
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import CoreTransferable

/// The system picker grants a temporary file for each selected item. Copy
/// it while the grant is active. Large images and movies never become Data.
private final class PickedMedia: Transferable, Sendable {
    let url: URL
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { incoming in
            try PickedMedia(copying: incoming.file)
        }
        FileRepresentation(importedContentType: .image) { incoming in
            try PickedMedia(copying: incoming.file)
        }
    }

    init(copying original: URL) throws {
        try Task.checkCancellation()
        guard original.isFileURL else { throw PikError.unsafeFile }
        let info = try original.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw PikError.unsafeFile }
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.name = try original.lastPathComponent.fileName()
        self.url = file
        do {
            try fm.copyItem(at: original, to: file)
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                 ofItemAtPath: file.path)
            try Task.checkCancellation()
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
    }

    func discard() { try? FileManager.default.removeItem(at: url) }
    deinit { discard() }
}

/// This action does not request Photo Library access. The album schedule
/// has a distinct opt-in flow and never inherits a picker's selection.
struct PhotoUploadPicker: ViewModifier {
    @ObservedObject var model: Workspace
    @State private var selected = [PhotosPickerItem]()

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $model.pickingPhotos, selection: $selected, maxSelectionCount: 100,
                          selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                          preferredItemEncoding: .current)
            .onChange(of: selected) { _, selection in
                guard !selection.isEmpty else { return }
                selected = []
                let parent = model.photoDestination
                model.native?.run(L("正在准备上传")) { service, workspace in
                    guard parent.isEmpty || parent.isIdentifier else { throw PikError.invalidInput }
                    workspace.area = .transfers
                    workspace.transferMode = 0
                    var failed = 0
                    for chosen in selection {
                        try Task.checkCancellation()
                        guard !service.closed, service.accounts?.current?.native === service else { throw PikError.ownerChanged }
                        do {
                            guard let item = try await chosen.loadTransferable(type: PickedMedia.self) else {
                                throw PikError.unavailable
                            }
                            defer { item.discard() }
                            try Task.checkCancellation()
                            guard !service.closed, service.accounts?.current?.native === service else { throw PikError.ownerChanged }
                            try await service.transfers.enqueueUpload(item.url, name: item.name, parent: parent)
                        } catch is CancellationError { throw CancellationError() }
                        catch { failed += 1 }
                    }
                    if failed > 0 {
                        workspace.error = L("无法添加到上传队列") + " · " + String(failed) + "/" + String(selection.count)
                    }
                }
            }
    }
}

extension Workspace {
    func uploadPhotos(to folder: String) {
        guard !example, native != nil, !pickingPhotos else { return }
        photoDestination = folder
        pickingPhotos = true
    }
}
#endif
