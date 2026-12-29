import Foundation

/// A preview stores selected fields from a typed workspace snapshot in memory.
/// It has no credentials, remote transport, encryption key, or persistent data.
struct SampleBackup: Sendable {
    static let supported: [SyncArea] = [.drive, .library, .playback, .settings]
    private(set) var stored = Set<SyncArea>()
    private var saved = AccountState()

    mutating func record(_ value: AccountState, selecting selection: Set<SyncArea>) {
        let allowed = selection.intersection(Self.supported)
        saved = Self.copy(from: value, into: saved, including: allowed)
        stored.formUnion(allowed)
    }

    func restoring(_ selection: Set<SyncArea>, over current: AccountState) -> AccountState {
        Self.copy(from: saved, into: current, including: selection.intersection(stored))
    }

    private static func copy(from value: AccountState, into destination: AccountState, including selection: Set<SyncArea>) -> AccountState {
        var result = destination
        if selection.contains(.drive) { result.annotations = value.annotations }
        if selection.contains(.library) { result.library = value.library }
        if selection.contains(.playback) { result.notes = value.notes }
        if selection.contains(.settings) { result.settings = value.settings }
        return result
    }
}

extension SampleCloud {
    /// The sample compresses an unrestricted download into six ticks.
    /// A chosen rate is a real upper bound in bytes for the 780 ms interval.
    static func downloadStep(total: Int64, bytesPerSecond: Int) -> Int64 {
        let unthrottled = max(1, total / 6)
        guard bytesPerSecond > 0 else { return unthrottled }
        return min(unthrottled, max(1, Int64(bytesPerSecond) / 100 * 78))
    }
}
