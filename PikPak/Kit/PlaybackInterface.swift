import Foundation

enum PlaybackInterface: String, CaseIterable, Identifiable, Sendable {
    case automatic, system, extended
    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: L("自动")
        case .system: L("系统控制")
        case .extended: L("扩展控制")
        }
    }

    var summary: String {
        switch self {
        case .automatic: L("默认使用系统视频控制。开启画面处理时自动使用扩展控制。")
        case .system: L("使用 Apple 视频控制栏。画面处理和自定义手势需切换到扩展控制。")
        case .extended: L("支持画面增强、精细拖动、长按加速和亮度手势。")
        }
    }
}

extension AppPreferences {
    var playbackInterface: PlaybackInterface {
        get { preferredInterface ?? .automatic }
        set { preferredInterface = newValue == .automatic ? nil : newValue }
    }

    var needsVideoProcessing: Bool {
        outputHeight != 0 || interpolation > 1 ||
            sharpening > 0 || (strength > 0 && filter != .off)
    }

    /// A temporary choice from the player never rewrites the saved preference.
    func usesSystemPlayer(for kind: FileKind?, override choice: PlaybackInterface? = nil) -> Bool {
        guard kind == .video else { return false }
        switch choice ?? playbackInterface {
        case .automatic: return !needsVideoProcessing
        case .extended: return false
        case .system: return true
        }
    }
}

/// AVKit and system Picture in Picture can change playback directly. Avoid
/// interpreting an in-flight seek, buffering, or the pause at EOF as user input.
struct TransportIntent: Equatable, Sendable {
    enum Command: Equatable { case resume, pause }
    let wantsPlayback: Bool
    let wasRunning: Bool
    let ended: Bool
    let seeking: Bool
    let interrupted: Bool

    func change(playing: Bool, waiting: Bool, atEnd: Bool) -> Command? {
        guard !interrupted, !seeking else { return nil }
        if playing || waiting {
            return (!wantsPlayback || ended) ? .resume : nil
        }
        if wantsPlayback && wasRunning && !ended && !atEnd { return .pause }
        return nil
    }
}

#if !arch(wasm32)
extension PlaybackInterface: Codable {}
#endif
