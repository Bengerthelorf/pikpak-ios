import SwiftUI

extension Workspace {
    #if os(iOS)
    func restoreLocalState() {
        guard let native else { return }
        do {
            let saved = try native.disk.read(AccountState.self, name: "workspace.json") ?? AccountState()
            apply(saved, restoring: true)
            syncState = try native.disk.read(SyncConfiguration.self, name: "sync.json") ?? SyncConfiguration()
        } catch {
            // Preserve unreadable data for recovery, even if the next save succeeds.
            let file = native.disk.root.appendingPathComponent("workspace.json")
            let backup = native.disk.root.appendingPathComponent("recovery-" + UUID().uuidString + ".json")
            try? FileManager.default.copyItem(at: file, to: backup)
            self.error = error.localizedDescription
        }
    }

    #endif

    func apply(_ saved: AccountState, restoring: Bool = false) {
        var value = saved
        value.normalize()
        state = value
        let preferences = value.settings
        grid = preferences.grid
        order = preferences.order
        descending = preferences.descending
        grouping = preferences.grouping
        quality = preferences.quality
        autoplay = preferences.autoplay
        if restoring {
            area = Area(rawValue: preferences.startTab) ?? .drive
            if let tabs = value.localTabs { applyTabs(tabs) }
        }
        queue = value.queue
        history = value.history.entries
        removedHistory = value.history.removed
        libraryFolders = value.library.roots
        choices = value.library.selectedSource
        selectedSeasons = value.library.selectedSeasons
        favoriteIDs = value.library.favoriteIDs
        #if os(iOS)
        if !restoring { native?.updateLibrary() }
        #endif
        if example { rebuildExample() }
    }

    func snapshot() -> AccountState {
        var value = state
        value.localTabs = driveTabs.pages.count > 1 ? tabSnapshot : nil
        value.settings.grid = grid
        value.settings.order = order
        value.settings.descending = descending
        value.settings.grouping = grouping
        value.settings.quality = quality
        value.settings.autoplay = autoplay
        value.queue = queue
        value.history = WatchJournal(entries: history, removed: removedHistory)
        value.library.roots = libraryFolders
        value.library.selectedSource = choices
        value.library.favoriteIDs = favoriteIDs
        value.library.selectedSeasons = selectedSeasons
        return value
    }

    #if os(iOS)
    func refresh(_ place: Place, silent: Bool = false, ifNeeded: Bool = false, onFailure: ((Error) -> Void)? = nil) async {
        guard let native, !native.closed else { return }
        let token = UUID()
        pendingLoads.insert(token)
        if !loading { loading = true }
        defer { pendingLoads.remove(token); if pendingLoads.isEmpty { loading = false } }
        do {
            if place == .recent {
                try await loadHistory(next: false)
                return
            }
            guard let listing = place.listing else { return }
            if case .folder(let parent) = listing, folders[parent] == nil, let cached = await native.repo.cached(listing) {
                try Task.checkCancellation()
                if !native.closed, folders[parent] == nil { folders[parent] = cached }
            }
            let items = try await native.repo.list(listing, ifNeeded: ifNeeded)
            try Task.checkCancellation()
            guard !native.closed else { return }
            switch listing {
            case .folder(let id):
                if folders[id] != items { folders[id] = items }
                if !silent, !id.isEmpty, let folder = place.folder, state.navigation.visited.first != FolderShortcut(folder) {
                    state.navigation.remember(folder)
                }
            case .starred: if starred != items { starred = items }
            case .trash: if trash != items { trash = items }
            }
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            if let onFailure { onFailure(error) }
            else if !silent { native.report(error) }
        }
    }

    func loadHistory(next: Bool) async throws {
        guard let native, !native.closed, state.settings.syncProgress, native.client.hasSubject,
              !readingHistory, !next || !historyCursor.isEmpty else { return }
        readingHistory = true
        defer { readingHistory = false }
        let token = next ? historyCursor : ""
        let page = try await native.client.history(page: token)
        try Task.checkCancellation()
        guard state.settings.syncProgress, !native.closed else { return }
        if !next { historyPages = [] }
        historyPages.insert(token)
        mergeHistory(page.items)
        if !page.next.isEmpty, historyPages.contains(page.next) {
            historyCursor = ""
            throw PikError.repeatedPage
        }
        historyCursor = history.count < 1000 ? page.next : ""
    }

    func mergeHistory(_ items: [HistoryEntry]) {
        var journal = WatchJournal(entries: history, removed: removedHistory)
        journal.merge(items)
        history = journal.entries
        removedHistory = journal.removed
    }

    func removeHistory(_ ids: Set<String>) {
        var journal = WatchJournal(entries: history, removed: removedHistory)
        journal.remove(ids)
        history = journal.entries
        removedHistory = journal.removed
    }

    func ensureIndex() {
        native?.run { _, model in await model.syncIndex() }
    }

    func syncIndex(full: Bool = false) async {
        guard let native, !native.closed else { return }
        do {
            let index = try await native.repo.synchronize(full: full)
            guard !native.closed else { return }
            self.index = index
            native.files.publish(index)
            native.rebuildCatalog()
        } catch { native.report(error) }
    }

    func libraryTitle(_ file: CloudItem) -> String { catalog.work(for: file.id)?.title ?? file.stem }
    func libraryImage(_ file: CloudItem) -> URL? { catalog.work(for: file.id)?.posterURL }
    #endif
}
