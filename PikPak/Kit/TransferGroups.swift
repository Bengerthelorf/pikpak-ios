import Foundation

struct TransferGroup: Identifiable, Sendable {
    enum Phase: CaseIterable, Hashable, Sendable {
        case active, queued, paused, failed, complete

        var title: String {
            switch self {
            case .active: L("正在传输")
            case .queued: L("等待中")
            case .paused: L("已暂停")
            case .failed: L("需要处理")
            case .complete: L("已完成")
            }
        }

        static func phase(for job: TransferJob) -> Self {
            switch job.stage {
            case .queued: .queued
            case .paused: .paused
            case .failed: .failed
            case .complete: .complete
            default: .active
            }
        }
    }

    let id: Phase
    let jobs: [TransferJob]

    static func sections(_ jobs: [TransferJob], query: String = "") -> [Self] {
        let term = query.trimmed
        let visible = term.isEmpty ? jobs : jobs.filter { $0.item.name.localizedStandardContains(term) }
        let groups = Dictionary(grouping: visible.inTransferOrder, by: Phase.phase)
        return Phase.allCases.compactMap { status in
            guard let rows = groups[status], !rows.isEmpty else { return nil }
            return Self(id: status, jobs: rows)
        }
    }
}

extension TransferJob {
    var actionLabel: String {
        switch stage {
        case .complete:
            if direction == .upload { return L("查看所在目录") }
            return item.kind.playable ? L("播放") : L("打开文件")
        case .paused: return L("继续传输")
        case .failed: return L("重试")
        default: return L("暂停")
        }
    }

    var byteRate: Int64? {
        guard stage.active, speed.isFinite, speed >= 1, speed < Double(Int64.max) else { return nil }
        return Int64(speed)
    }

    var eta: String? {
        guard byteRate != nil, total > max(0, bytes) else { return nil }
        let seconds = Double(total - max(0, bytes)) / speed
        guard seconds >= 1, seconds < 360_000 else { return nil }
        return Display.duration(seconds.rounded(.up))
    }
}
