#if !arch(wasm32)
import Foundation

/// A device-specific value is a reference for the person moving phones.
/// It is not a mutation and contains no bookmarks, grants, or credentials.
struct DroidDeviceReview: Sendable, Equatable, Identifiable {
    enum Kind: String, Sendable {
        case lock, documents, backup, sync, language, previews, comments, sources, hidden
        var title: String {
            switch self {
            case .lock: L("返回应用时验证身份")
            case .documents: L("系统文件访问")
            case .backup: L("文件夹备份")
            case .sync: L("自动同步")
            case .language: L("应用语言")
            case .previews: L("管理缓存")
            case .comments: L("自动加载弹幕")
            case .sources: L("启用成人影片资料")
            case .hidden: L("在继续观看中显示")
            }
        }
    }
    let kind: Kind
    let enabled: Bool?
    var details: [String] = []
    var id: Kind { kind }
}

extension DroidData {
    var deviceReview: [DroidDeviceReview] {
        let device = self["settings/device"]
        var result: [DroidDeviceReview] = []
        func append(_ kind: DroidDeviceReview.Kind, _ value: JSON?, extra: [String] = []) {
            guard case .bool(let enabled) = value else { return }
            result.append(DroidDeviceReview(kind: kind, enabled: enabled, details: extra))
        }
        func safeName(_ input: String) -> String? {
            let name = input.trimmed
            guard !name.isEmpty, name.count <= 160, !name.contains("://"),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return name
        }
        append(.lock, device["lock"]?["enabled"])
        append(.documents, device["documents"]?["enabled"])
        if let backup = device["backup"] {
            var labels = [String]()
            if let source = safeName(backup["source"].text), let destination = safeName(backup["name"].text) {
                labels.append(source + " → " + destination)
            }
            let schedule = self["settings/schedule"].mapValues { $0["value"] }
            if schedule["wifi"]?.flag == true { labels.append(L("仅在无线局域网下")) }
            if schedule["charging"]?.flag == true { labels.append(L("仅在接通电源时")) }
            if let start = schedule["start"]?.integer, let end = schedule["end"]?.integer,
               (0..<1440).contains(start), (0..<1440).contains(end), start != end {
                labels.append(String(format: "%02d:%02d – %02d:%02d", start / 60, start % 60, end / 60, end % 60))
            }
            append(.backup, backup["enabled"], extra: labels)
        }
        if let sync = device["sync"] {
            let known: [String: SyncArea] = ["drive": .drive, "media-library": .library, "playback": .playback,
                                              "settings": .settings, "sources": .sources, "connections": .services]
            let selected = Set(sync["scope"].list.compactMap { known[$0.text] })
            append(.sync, sync["enabled"], extra: SyncArea.allCases.filter(selected.contains).map(\.title))
        }
        if let tag = self["settings/language"]["language"]?["value"].text,
           tag.count <= 256, tag.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-,".contains($0)) }) {
            result.append(DroidDeviceReview(kind: .language, enabled: nil, details: [tag.nonempty ?? L("跟随系统")]))
        }
        let cache = self["settings/cache"].mapValues { $0["value"] }
        var limits = [String]()
        if cache["preview_cache_max_mib_enabled"]?.flag != false,
           let volume = cache["preview_cache_max_mib"]?.integer, (1...4096).contains(volume) {
            limits.append(String(volume) + " MiB")
        }
        if cache["preview_cache_max_entries_enabled"]?.flag != false,
           let count = cache["preview_cache_max_entries"]?.integer, (1...50_000).contains(count) {
            limits.append(String(count) + " " + L("项"))
        }
        append(.previews, cache["preview_cache"], extra: limits)
        append(.comments, self["settings/danmaku"]["auto_library_danmaku"]?["value"])
        append(.sources, self["settings/providers"]["adult"]?["value"])
        append(.hidden, self["settings/library"]["library_nsfw_in_watching"]?["value"])
        return result
    }
}
#endif
