import Foundation

extension Workspace {
    var folderTrail: [CloudItem] { path.compactMap(\.folder).filter { !$0.id.isEmpty } }

    var tabSnapshot: DriveTabs {
        var result = driveTabs
        let layout = DirectoryLayout(grid: grid, sort: order, descending: descending, grouping: grouping)
        result.record(trail: folderTrail, layout: layout, filter: currentFilter, firstVisible: firstVisible)
        return result
    }

    func showTab(_ id: UUID) {
        var value = tabSnapshot
        value.select(id)
        if value.active != driveTabs.active { applyTabs(value) }
        showingTabs = false
    }

    func newTab(_ folder: CloudItem? = nil) {
        var value = tabSnapshot
        guard value.canOpen else { error = L("最多可以打开 8 个文件夹标签页。"); return }
        var next = [CloudItem]()
        if let folder, folder.folder, !folder.id.isEmpty {
            if let index, index.snapshot.rows[folder.id]?.folder == true { next = index.path(folder) + [folder] }
            else if folderTrail.last?.id == folder.id { next = folderTrail }
            else if folderTrail.last?.id == folder.parent || folder.parent.isEmpty {
                next = (folder.parent.isEmpty ? [] : folderTrail) + [folder]
            } else {
                #if os(iOS)
                if let native {
                    let original = value.active
                    native.run(L("正在打开文件夹")) { _, model in
                        let trail = try await native.client.path(to: folder) + [folder]
                        guard !native.closed, original == model.driveTabs.active else { return }
                        var current = model.tabSnapshot
                        if current.create(trail: trail) { model.applyTabs(current) }
                    }
                    return
                }
                #endif
                next = [folder]
            }
        }
        if value.create(trail: next) { applyTabs(value) }
        showingTabs = false
    }

    func closeTab(_ id: UUID) {
        var value = tabSnapshot
        value.close(id)
        if value.active == driveTabs.active { driveTabs = value }
        else { applyTabs(value) }
        if value.pages.count == 1 { showingTabs = false }
    }

    func applyTabs(_ value: DriveTabs) {
        let next = value.current.resolving(index)
        path = next.trail.map { Place.folder($0.item) }
        currentFilter = next.filter
        firstVisible = next.firstVisible
        order = next.layout.sort
        descending = next.layout.descending
        grouping = next.layout.grouping
        grid = next.layout.grid
        driveTabs = value
    }

    func forgetFolders(_ ids: Set<String>) {
        state.navigation.prune(ids, in: index)
        #if os(iOS)
        for entry in state.homeFolders.entries where ids.contains(entry.folder.id) ||
            index?.path(entry.folder.item).contains(where: { ids.contains($0.id) }) == true {
            state.homeFolders.remove(entry.folder.id)
        }
        #endif
        var value = tabSnapshot
        value.prune(ids)
        if value.current.trail.map(\.id) != folderTrail.map(\.id) { applyTabs(value) }
        else {
            driveTabs = value
            currentFilter = value.current.filter
            firstVisible = value.current.firstVisible
        }
    }
}
