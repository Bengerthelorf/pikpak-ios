#if os(iOS)
import SwiftUI

struct FolderMosaic: View {
    @ObservedObject var model: Workspace
    let folder: CloudItem
    let large: Bool
    @State private var initial: [URL] = []
    @State private var requested: CloudItem?

    private var images: [URL] {
        let chosen = model.state.annotations[folder.id]?.coverIDs ?? []
        let selected = FolderArtwork.resolve(folder.id, ids: chosen, index: model.index, open: model.folders)
        if !selected.isEmpty { return selected }
        if model.folders[folder.id] != nil || model.index?.totals[folder.id] != nil { return [] }
        if folder == requested { return initial }
        return [folder.thumbnail].compactMap { $0 }
    }

    var body: some View {
        let choices = images
        let mask = RoundedRectangle(cornerRadius: large ? 7 : 4)
        Group {
            if let first = choices.first {
                HStack(spacing: 1) {
                    CachedImage(url: first, pixels: 240)
                    if choices.count > 1 {
                        VStack(spacing: 1) {
                            CachedImage(url: choices[1], pixels: 144)
                            if choices.count > 2 { CachedImage(url: choices[2], pixels: 144) }
                        }.frame(width: large ? 30 : 17)
                    }
                }
                .frame(width: large ? 74 : 42, height: large ? 45 : 26)
                .clipShape(mask)
                .overlay { mask.stroke(.white.opacity(0.5), lineWidth: 1) }
                .offset(y: large ? 5 : 3)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: folder) {
            guard let service = model.native, !service.closed, large,
                  model.folders[folder.id] == nil, model.index?.totals[folder.id] == nil,
                  !model.trash.contains(where: { $0.id == folder.id }) else { return }
            do {
                try await Task.sleep(for: .milliseconds(180))
                let items = try await service.covers.load(folder)
                try Task.checkCancellation()
                guard !service.closed else { return }
                requested = folder
                initial = items
            } catch { /* Keep the folder glyph when previews are unavailable. */ }
        }
    }
}
#endif
