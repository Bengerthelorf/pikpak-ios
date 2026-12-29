#if os(iOS)
import AVKit
import SwiftUI

/// AVKit owns the controls, transport gestures, menus and transitions. The
/// sole addition inside its view is non-interactive subtitle/comment content.
struct SystemVideo: UIViewControllerRepresentable {
    let player: PlayerSession
    let model: Workspace

    func makeCoordinator() -> SystemVideoBridge { player.systemVideo }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        context.coordinator.attach(to: player, model: model)
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        let allow = player.services?.accounts?.requiresUnlock == false
        if controller.allowsPictureInPicturePlayback != allow {
            controller.allowsPictureInPicturePlayback = allow
            controller.canStartPictureInPictureAutomaticallyFromInline = allow
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: SystemVideoBridge) {
        coordinator.detach(controller)
    }
}

@MainActor
final class SystemVideoBridge: NSObject, AVPlayerViewControllerDelegate {
    private weak var session: PlayerSession?
    private var controller: AVPlayerViewController?
    private var overlay: UIView?
    private var mounted = false
    private var picture = false
    private var restoring = false
    var active: Bool { controller != nil }

    func attach(to player: PlayerSession, model: Workspace) -> AVPlayerViewController {
        mounted = true
        restoring = false
        session = player
        player.layer.player = nil
        let view = controller ?? AVPlayerViewController()
        controller = view
        view.delegate = self
        view.updatesNowPlayingInfoCenter = false
        view.showsPlaybackControls = true
        view.speeds = PlayerSettings.speeds.map {
            AVPlaybackSpeed(rate: Float($0), localizedName: PlayerSettings.speedText($0))
        }
        let allow = player.services?.accounts?.requiresUnlock == false
        view.allowsPictureInPicturePlayback = allow
        view.canStartPictureInPictureAutomaticallyFromInline = allow
        if view.player !== player.engine { view.player = player.engine }
        view.loadViewIfNeeded()
        if let layer = view.contentOverlayView {
            overlay?.removeFromSuperview()
            let content = UIHostingConfiguration {
                ZStack(alignment: .topLeading) {
                    TimelineOverlay(player: player, tracks: player.tracks, model: model, controls: true)
                    VideoDiagnostics(player: player).padding(.leading, 16).padding(.top, 58)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }.margins(.all, 0).makeContentView()
            content.isUserInteractionEnabled = false
            content.backgroundColor = .clear
            content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            content.frame = layer.bounds
            layer.addSubview(content)
            overlay = content
        }
        return view
    }

    func detach(_ view: AVPlayerViewController) {
        guard controller === view else { return }
        mounted = false
        overlay?.removeFromSuperview()
        overlay = nil
        if !picture && !restoring { disconnect() }
    }

    func disconnect() {
        guard let view = controller else { return }
        let old = session
        let wasInPicture = picture
        controller = nil
        session = nil
        mounted = false
        picture = false
        restoring = false
        view.delegate = nil
        overlay?.removeFromSuperview()
        overlay = nil
        view.player = nil
        if let old {
            old.layer.player = old.engine
            if wasInPicture { old.systemPictureChanged(false) }
        }
    }

    func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(
        _ playerViewController: AVPlayerViewController
    ) -> Bool { false }

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        guard controller === playerViewController else { return }
        picture = true
        session?.systemPictureChanged(true)
    }

    func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        guard controller === playerViewController else { return }
        session?.model?.showingPlayer = false
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              failedToStartPictureInPictureWithError error: Error) {
        guard controller === playerViewController else { return }
        session?.message = error.localizedDescription
        playerViewControllerDidStopPictureInPicture(playerViewController)
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping @Sendable (Bool) -> Void) {
        guard controller === playerViewController, let session, let model = session.model,
              session.item?.kind == .video, session.services?.accounts?.locked == false else {
            completion(false)
            return
        }
        restoring = !mounted
        model.showingPlayer = true
        completion(true)
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        guard controller === playerViewController else { return }
        picture = false
        session?.systemPictureChanged(false)
        if !mounted && !restoring { disconnect() }
    }
}
#endif
