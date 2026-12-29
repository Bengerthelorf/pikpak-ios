#if os(iOS)
import Foundation
import MediaPlayer
import AVFoundation

extension PlayerSession {
    struct RemoteAction {
        let control: MPRemoteCommand
        let target: Any
    }

    func installRemoteControls() {
        guard remote.isEmpty else { return }
        let controls = MPRemoteCommandCenter.shared()
        let step = settings.seekSeconds
        controls.skipForwardCommand.preferredIntervals = [NSNumber(value: step)]
        controls.skipBackwardCommand.preferredIntervals = [NSNumber(value: step)]
        register(controls.playCommand) { $0.resume() }
        register(controls.pauseCommand) { $0.pause() }
        register(controls.togglePlayPauseCommand) { $0.toggle() }
        register(controls.skipForwardCommand) { $0.seek($0.position + Double(step)) }
        register(controls.skipBackwardCommand) { $0.seek($0.position - Double(step)) }
        register(controls.nextTrackCommand) { $0.advance() }
        let position = controls.changePlaybackPositionCommand
        position.isEnabled = true
        let observer = position.addTarget { [weak self] event in
            guard let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(time) }
            return .success
        }
        remote.append(RemoteAction(control: position, target: observer))
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor (PlayerSession) -> Void) {
        command.isEnabled = true
        let token = command.addTarget { [weak self] _ in
            Task { @MainActor in if let self { action(self) } }
            return .success
        }
        remote.append(RemoteAction(control: command, target: token))
    }

    func updateNowPlaying() {
        guard !isTrial, let item, let model else { return }
        let redacted = services?.accounts?.requiresUnlock == true || model.catalog.work(for: item.id)?.category == .restricted
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: redacted ? "PikPak" : model.displayName(item),
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? currentRate : Float(0),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speed,
            MPNowPlayingInfoPropertyMediaType: (item.kind == .audio ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
        ]
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = nextFile != nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func removeRemoteControls() {
        for action in remote {
            action.control.removeTarget(action.target)
            action.control.isEnabled = false
        }
        remote.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
#endif
