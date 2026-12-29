import Foundation

extension Array where Element == TransferJob {
    /// Storage is newest first. Waiting work is consumed from the end, so
    /// the next item shown in the queue must be the oldest waiting item.
    var inTransferOrder: [TransferJob] {
        let running = filter { $0.stage.active }
        let waiting = reversed().filter { $0.stage == .queued }
        let idle = filter { $0.stage == .paused || $0.stage == .failed }
        return running + waiting + idle + filter { $0.stage == .complete }
    }
}

#if !arch(wasm32)
/// One recovery budget per playback attempt. File URLs and signed links
/// stay in memory and are discarded on stop or manual quality changes.
struct PlaybackRecovery {
    private var attempted = Set<URL>()
    private var refreshed = false

    mutating func record(_ url: URL) { attempted.insert(url) }

    mutating func shouldRefresh(status: Int?) -> Bool {
        guard !refreshed, let status, [401, 403, 410].contains(status) else { return false }
        refreshed = true
        return true
    }

    func next(in options: [MediaSource], height: Int, matching previous: MediaSource? = nil) -> MediaSource? {
        let remaining = options.filter { option in
            guard option.available, let url = option.url else { return false }
            return !attempted.contains(url)
        }
        if let previous {
            let compatible = remaining.filter { $0.original == previous.original }
            if let exact = compatible.first(where: { $0.id == previous.id && $0.height == previous.height }) {
                return exact
            }
            let same = compatible.filter { $0.original || ($0.label == previous.label && $0.height == previous.height) }
            if same.count == 1 { return same[0] }
        }
        return MediaSource.preferred(remaining, height: height)
    }
}

struct DownloadKey: Hashable {
    let id: String
    let modified: Date?
    let bytes: Int64?
    init(_ item: CloudItem) { id = item.id; modified = item.modified; bytes = item.bytes }
}

/// Staging and the offline library share a filesystem. The final move does
/// not require a second copy. The server can still revise sizes later, and
/// folders are validated one file at a time as the persisted walk discovers them.
struct DownloadEstimate {
    private(set) var files = 0
    private(set) var folders = 0
    private(set) var unknown = 0
    private(set) var bytes: Int64 = 0
    private(set) var pending: Int64 = 0
    let available: Int64?
    var insufficient: Bool {
        guard let available, files + folders > 0 else { return false }
        return Self.add(bytes, pending) > available
    }
    var needsConfirmation: Bool { folders > 0 || files > 1 || unknown > 0 || bytes >= (512 << 20) }

    init(items: [CloudItem], jobs: [TransferJob], available: Int64?) {
        self.available = available
        var seen = Set<DownloadKey>()
        for job in jobs where job.direction == .download && job.stage != .failed {
            seen.insert(DownloadKey(job.item))
            if job.stage.active || job.stage == .queued {
                let remaining = max(0, job.total) - max(0, job.bytes)
                pending = Self.add(pending, max(0, remaining))
            }
        }
        var seenFolders = Set<String>()
        for item in items {
            if item.folder {
                if seenFolders.insert(item.id).inserted { folders += 1 }
            } else if seen.insert(DownloadKey(item)).inserted {
                files += 1
                if let size = item.bytes, size >= 0 { bytes = Self.add(bytes, size) }
                else { unknown += 1 }
            }
        }
    }

    var description: String {
        var lines = [L("文件数量") + " " + String(files) + " · " + Display.bytes(bytes)]
        if folders > 0 { lines.append(L("文件夹数量") + " " + String(folders) + "\n" + L("下载时逐项检查文件夹所需空间。")) }
        if unknown > 0 { lines.append(L("以上不含大小未知的文件。")) }
        if pending > 0 { lines.append(L("队列还需") + " " + Display.bytes(pending)) }
        if let available { lines.append(L("设备可用") + " " + Display.bytes(available)) }
        return lines.joined(separator: "\n")
    }

    private static func add(_ a: Int64, _ b: Int64) -> Int64 {
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : value
    }
}

enum PlaybackDemand: Sendable {
    case idle, buffering, playing

    static func resolve(active: Bool, local: Bool, buffering: Bool, playing: Bool) -> Self {
        guard active, !local else { return .idle }
        if buffering { return .buffering }
        return playing ? .playing : .idle
    }

    /// Debounce brief stalls and require sustained recovery before releasing
    /// bandwidth. Stopping playback always releases the hold immediately.
    func delay(forHeldDownloads held: Bool) -> Duration? {
        switch (self, held) {
        case (.idle, true): .zero
        case (.playing, true): .seconds(2)
        case (.buffering, false): .milliseconds(400)
        default: nil
        }
    }
}
#endif
