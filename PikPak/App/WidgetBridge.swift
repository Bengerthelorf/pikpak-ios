#if os(iOS)
import SwiftUI
import WidgetKit

enum AppBridge {
    static func setScope(_ value: String?) {
        guard let root = AppGroup.container else { return }
        let url = AppGroup.owner(root)
        guard let value, AppGroup.validScope(value) else {
            clearWidget()
            try? FileManager.default.removeItem(at: url)
            return
        }
        if (try? AppGroup.profile(in: root)) != value {
            clearWidget()
            try? AppGroup.write(Data(value.utf8), to: url)
        }
    }

    static func clearWidget() {
        clearFolderWidget()
        clearContinueWatching()
    }

    static func clearFolderWidget() {
        guard let root = AppGroup.container else { return }
        let url = AppGroup.folderSnapshot(root)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
        WidgetCenter.shared.reloadTimelines(ofKind: AppGroup.folders)
    }

    static func clearContinueWatching() {
        guard let root = AppGroup.container else { return }
        let url = AppGroup.snapshot(root)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
        WidgetCenter.shared.reloadTimelines(ofKind: AppGroup.widget)
    }

    static func removeInbox(scope: String) throws {
        guard let root = AppGroup.container else { return }
        for entry in try PendingImport.list(in: root, account: scope) where entry.scope == scope {
            try entry.discard(in: root)
        }
    }
}

extension NativeServices {
    func updateHomeFolder(_ item: CloudItem) {
        guard !closed, let model, item.folder, AppGroup.container != nil else { return }
        if model.state.homeFolders.entries.contains(where: { $0.folder.id == item.id }) {
            model.state.homeFolders.remove(item.id)
            publishWidget()
            return
        }
        guard accounts?.requiresUnlock == false, accounts?.locked == false else { return }
        guard !model.state.homeFolders.full else {
            model.error = L("小组件最多显示四个文件夹。可以先在“隐私与小组件”中移除一个。")
            return
        }
        let message = item.name + "\n" + L("主屏幕可能显示此名称。添加“常用文件夹”小组件后即可从桌面打开。")
        model.confirmation = Confirmation(title: L("允许小组件显示文件夹？"), message: message,
                                          action: L("添加到小组件"), destructive: false) { [weak self] in
            guard let self, !self.closed, self.accounts?.locked == false,
                  self.accounts?.requiresUnlock == false, let model = self.model else { return }
            do {
                try model.state.homeFolders.add(item)
                self.publishWidget()
            } catch { self.report(error) }
        }
    }

    private func publishFolders(_ folders: HomeFolders, root: URL) {
        guard accounts?.requiresUnlock == false, accounts?.locked == false,
              namespace == (try? AppGroup.profile(in: root)), !folders.entries.isEmpty else {
            AppBridge.clearFolderWidget()
            return
        }
        let latest = folders.snapshot(scope: namespace)
        if let old = try? HomeSnapshot.read(in: root), latest == old { return }
        do {
            try AppGroup.write(JSONEncoder().encode(latest), to: AppGroup.folderSnapshot(root))
            WidgetCenter.shared.reloadTimelines(ofKind: AppGroup.folders)
        } catch { AppBridge.clearFolderWidget() }
    }

    func publishWidget() {
        guard !closed, let model, let root = AppGroup.container else { return }
        widgetUpdate?.cancel()
        publishFolders(model.state.homeFolders, root: root)
        guard keys.allowWidget, accounts?.requiresUnlock == false, accounts?.locked == false else {
            AppBridge.clearContinueWatching()
            return
        }
        if !catalogReady && !model.libraryFolders.isEmpty { return }
        let old = try? ResumeSnapshot.read(in: root)
        var rows = [ResumeSnapshot.Row]()
        var posters = [UUID: URL]()
        for entry in model.continuingRows where entry.duration > 0 {
            guard let work = model.catalog.work(for: entry.id), work.category.canSearchComments,
                  let part = work.parts.first(where: { $0.id == entry.id }), part.file.kind == .video else { continue }
            let subtitle = part.resumeSubtitle ?? ""
            let saved = old?.rows.first { $0.item == entry.id }
            let id = saved?.id ?? UUID()
            let row = ResumeSnapshot.Row(id: id, item: entry.id, title: String(work.title.prefix(250)),
                                         subtitle: String(subtitle.prefix(250)), progress: entry.fraction,
                                         picture: saved?.picture)
            rows.append(row)
            if let url = work.posterURL, row.picture == nil { posters[id] = url }
            if rows.count == 3 { break }
        }
        guard !rows.isEmpty else { AppBridge.clearContinueWatching(); return }
        var latest = ResumeSnapshot(scope: namespace, rows: rows)
        guard latest != old else { return }
        widgetUpdate = Task { [weak self] in
            guard let self else { return }
            for index in latest.rows.indices {
                guard !Task.isCancelled else { return }
                guard let url = posters[latest.rows[index].id],
                      let jpeg = await images.cachedJPEG(url, pixels: 380), jpeg.count <= 160 << 10 else { continue }
                latest.rows[index].picture = jpeg
            }
            guard !closed, !Task.isCancelled, accounts?.requiresUnlock == false, keys.allowWidget,
                  namespace == (try? AppGroup.profile(in: root)), let data = try? JSONEncoder().encode(latest) else { return }
            do {
                try AppGroup.write(data, to: AppGroup.snapshot(root))
                // Let WidgetKit budget updates. Reprioritize a new episode immediately.
                if old?.rows.map(\.id) != latest.rows.map(\.id) || lastWidgetRefresh.timeIntervalSinceNow < -300 {
                    WidgetCenter.shared.reloadTimelines(ofKind: AppGroup.widget)
                    lastWidgetRefresh = .now
                }
            } catch { /* The shared container may be protected while the phone is locked. */ }
        }
    }

    func handle(_ url: URL) {
        guard !closed, accounts?.locked == false, let model else { return }
        if url.isFileURL {
            openDocument(url)
            return
        }
        guard url.scheme == AppGroup.scheme else { return }
        if url.host == "drive" { model.area = .drive; model.path = []; return }
        if url.host == "recent" { model.area = .drive; model.path = [.recent]; return }
        if url.host == "new-task" { model.area = .transfers; model.transferMode = 1; model.newTask(); return }
        if url.host == "folder" {
            guard accounts?.requiresUnlock == false, let root = AppGroup.container,
                  let snapshot = try? HomeSnapshot.read(in: root),
                  let folder = model.state.homeFolders.resolve(url, snapshot: snapshot, account: namespace) else {
                model.error = L("此文件夹快捷方式已失效。")
                return
            }
            model.area = .drive
            model.jump(folder)
            return
        }
        if url.host == "transfers" { model.area = .transfers; model.transferMode = 0; return }
        if url.host == "updates" { model.present(.updates); return }
        if url.host == "library" { model.area = .library; return }
        guard url.host == "resume" else { return }
        if !catalogReady, !model.libraryFolders.isEmpty {
            model.area = .library
            queuedWidget = url
            if model.index == nil && model.indexProgress == nil { model.ensureIndex() }
            return
        }
        guard keys.allowWidget, accounts?.requiresUnlock == false,
              let root = AppGroup.container, let snapshot = try? ResumeSnapshot.read(in: root),
              let row = snapshot.resolve(url, scope: namespace), model.continuingRows.contains(where: { $0.id == row.item }),
              let work = model.catalog.work(for: row.item), work.category.canSearchComments,
              let file = work.parts.first(where: { $0.id == row.item })?.file else {
            model.area = .library
            return
        }
        model.area = .library
        play(file)
    }
}
#endif
