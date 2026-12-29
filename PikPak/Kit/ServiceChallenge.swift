#if !arch(wasm32)
import Foundation

/// System authentication owns the browser and completes with a one-use
/// callback. Nothing handles this URL via a general application deep link.
struct ServiceChallenge: Sendable {
    static let scheme = "xlaccsdk01"
    let state = UUID().uuidString.lowercased()
    var redirect: String { Self.scheme + "://xbase.cloud/callback?state=" + state }

    static func allows(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, let host = parts.host?.lowercased() else { return false }
        return host == "mypikpak.com" || host.hasSuffix(".mypikpak.com") || host.hasSuffix(".pikpak.com")
    }

    static func response(_ url: URL, expected: String?) throws -> String {
        guard url.absoluteString.utf8.count <= 32 << 10,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == scheme, parts.host?.lowercased() == "xbase.cloud",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.percentEncodedPath == "/callback", parts.fragment == nil,
              let fields = parts.queryItems, !fields.contains(where: { $0.name == "error" }) else {
            throw PikError.denied
        }
        let states = fields.filter { $0.name == "state" }
        let tokens = fields.filter { $0.name == "captcha_token" }
        guard states.count <= 1, expected == nil || states.first?.value == expected,
              tokens.count == 1, let token = tokens[0].value, valid(token) else { throw PikError.denied }
        return token
    }

    static func valid(_ value: String) -> Bool {
        (1...16384).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }
}
#endif
