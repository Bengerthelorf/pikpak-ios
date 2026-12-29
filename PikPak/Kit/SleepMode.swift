import Foundation

enum SleepMode: Int, CaseIterable, Sendable, Identifiable {
    case quarter = 15, half = 30, hour = 60, endOfItem = 0
    var id: Self { self }
    var delay: Int? { self == .endOfItem ? nil : rawValue * 60 }
    var label: String {
        self == .endOfItem ? L("本项结束时暂停") :
            L("%@ 分钟后暂停").replacingOccurrences(of: "%@", with: String(rawValue))
    }
}

/// An application lock takes precedence over playback preferences and
/// external routes. Background audio is opt-in on this device.
enum BackgroundAudio {
    static func allowed(enabled: Bool, requiresUnlock: Bool, picture: Bool, external: Bool) -> Bool {
        !requiresUnlock && (enabled || picture || external)
    }
}
