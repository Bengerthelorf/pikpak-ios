#if !arch(wasm32)
import Foundation

/// These actions operate on short-lived content URLs only. No account
/// identifiers, callbacks, HTTP headers or session tokens are appended.
enum LinkDestination: String, Sendable, CaseIterable, Identifiable {
    case copy, vlc, infuse
    var id: Self { self }

    var title: String {
        switch self {
        case .copy: L("拷贝下载链接")
        case .vlc: "VLC"
        case .infuse: "Infuse"
        }
    }

    var warning: String {
        switch self {
        case .copy: L("拿到链接的人可以在有效期内直接下载文件。剪贴板仅限本机，2 分钟后清除。")
        default: L("接收应用会获得可直接播放的临时链接。仅在已安装且信任该播放器时继续。")
        }
    }

    func link(for file: CloudItem, details: FileDetails, quality: Int) throws -> URL {
        guard !file.folder, file.id == details.item.id, !details.item.folder else { throw PikError.stale }
        if let expected = file.hash, let actual = details.item.hash,
           expected.uppercased() != actual.uppercased() { throw PikError.stale }
        if let expected = file.bytes, let actual = details.item.bytes, expected != actual { throw PikError.stale }
        if self == .copy {
            guard let raw = details.download else { throw PikError.unavailable }
            return try destination(for: raw)
        }
        guard file.kind.playable, let source = MediaSource.preferred(details.sources, height: quality),
              let raw = source.url else { throw PikError.unavailable }
        return try destination(for: raw)
    }

    func destination(for raw: URL) throws -> URL {
        let text = raw.absoluteString
        guard text.utf8.count < 32 * 1024, text.asHTTPS != nil, raw.fragment == nil else { throw PikError.invalidInput }
        let prefix: String
        switch self {
        case .copy: return raw
        case .vlc: prefix = "vlc-x-callback://x-callback-url/stream?url="
        case .infuse: prefix = "infuse://x-callback-url/play?url="
        }
        // Encode the entire URL once, including existing escapes, '+' and '&'.
        // Query delimiters in a CDN signature must stay part of its single argument.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: prefix + encoded) else { throw PikError.invalidInput }
        return url
    }
}
#endif
