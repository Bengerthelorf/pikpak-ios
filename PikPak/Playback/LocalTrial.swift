#if os(iOS)
import Foundation

/// A single, user-selected movie. Its Files grant is held only for this
/// presentation. No credentials, uploads, persistent bookmarks or cloud IDs.
final class LocalTrialFile: Sendable {
    let url: URL
    let file: CloudItem
    private let scoped: Bool

    init(_ url: URL) throws {
        guard url.isFileURL, LocalVideoPolicy.allows(name: url.lastPathComponent) else { throw PikError.invalidInput }
        let access = url.startAccessingSecurityScopedResource()
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0 else {
                throw PikError.invalidInput
            }
            self.url = url
            self.file = CloudItem(id: "trial-" + UUID().uuidString, name: url.lastPathComponent,
                                  bytes: info.fileSize.map { Int64($0) })
            self.scoped = access
        } catch {
            if access { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

extension Workspace {
    func playExampleClip() {
        guard let url = Bundle.main.url(forResource: "Lake", withExtension: "mp4") else {
            error = PikError.unavailable.localizedDescription
            return
        }
        openTrial(url)
    }

    private var canOpenLocalMovie: Bool {
        guard !showingPlayer, presented == nil, trialPlayer == nil else { return false }
        if example { return native == nil }
        guard let native, !native.closed, let accounts = native.accounts else { return false }
        return accounts.current === self && !accounts.locked && !native.player.inPicture
    }

    func openTrial(_ url: URL) {
        guard canOpenLocalMovie else {
            error = L("请先退出画中画或关闭当前播放器。")
            return
        }
        let token = UUID()
        pendingTrial = token
        Task { [weak self] in
            do {
                let movie = try await Task.detached(priority: .userInitiated) { try LocalTrialFile(url) }.value
                guard let self, pendingTrial == token else { return }
                pendingTrial = nil
                guard canOpenLocalMovie, !Task.isCancelled else { return }
                // A file selected from Files must not be persisted as a
                // cloud item or end up in the account's sync document.
                let isolated = Workspace(localPlayback: state.settings)
                localMovieWorkspace = isolated
                if let active = native?.player, active.item != nil { active.pause() }
                let player = PlayerSession(trial: isolated)
                trialPlayer = player
                player.onEndTrial = { [weak self] in self?.showingPlayer = false }
                player.startTrial(movie)
                showingPlayer = true
            } catch {
                if self?.pendingTrial == token {
                    self?.pendingTrial = nil
                    self?.error = error.localizedDescription
                }
            }
        }
    }

    func endTrial() {
        pendingTrial = nil
        if let trialPlayer {
            if trialPlayer.item != nil { trialPlayer.stop() }
            self.trialPlayer = nil
            localMovieWorkspace = nil
        }
    }
}
#endif
