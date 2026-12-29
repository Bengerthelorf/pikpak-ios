import Foundation
import SwiftUI

struct PlaybackNotice: View {
    let notice: SkippedInterval?
    let upcoming: (CloudItem, Int)?
    let undo: (SkippedInterval) -> Void
    let expire: (UUID) -> Void
    let cancel: () -> Void

    var body: some View {
        if let notice {
            contents(notice.title, action: L("撤销")) { undo(notice) }
                .task(id: notice.id) {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    expire(notice.id)
                }
        } else if let (item, left) = upcoming {
            let label = L("%@ 秒后播放").replacingOccurrences(of: "%@", with: String(left))
            contents(label + " " + item.name, action: L("取消"), run: cancel)
        }
    }

    private func contents(_ title: String, action: String, run: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2)
                .truncationMode(.middle)
            Button(action, action: run)
                .font(.subheadline.bold())
                .frame(minWidth: 44, minHeight: 44)
        }.padding(.horizontal, 15).padding(.vertical, 3)
    }
}
