#if !arch(wasm32)
import Foundation

/// Only bundled descriptors may open an isolated, user-approved browser session.
enum CatalogSite: String, Sendable, CaseIterable {
    case javbus, missav

    var host: String { self == .javbus ? "www.javbus.com" : "missav.ai" }
    var base: String { "https://" + host + (self == .missav ? "/ja" : "") }

    func owns(_ url: URL) -> Bool {
        url.absoluteString.asHTTPS != nil && url.host?.lowercased() == host && (url.port ?? 443) == 443
    }

    func permits(_ url: URL, for original: URL) -> Bool {
        guard owns(url), url.fragment == nil else { return false }
        switch self {
        case .javbus:
            return url.path == original.path || url.path == original.path + "/"
        case .missav:
            return url.path.captures(#"^/(?:dm[0-9]+/)?ja/[a-zA-Z0-9_-]+/?$"#) != nil &&
                url.lastPathComponent.lowercased() == original.lastPathComponent.lowercased()
        }
    }

    func needsVerification(_ reply: HTTPReply) -> Bool {
        if reply.header("cf-mitigated")?.lowercased() == "challenge" { return true }
        if let location = reply.header("Location"), let baseURL = URL(string: base),
           let target = URL(string: location, relativeTo: baseURL)?.absoluteURL, owns(target),
           target.path == "/doc/driver-verify" { return true }
        let head = String(decoding: reply.data.prefix(16_384), as: UTF8.self).lowercased()
        return head.contains("<title>just a moment") || head.contains("<title>age verification") ||
            head.contains("/cdn-cgi/challenge-platform/") && head.contains("_cf_chl_opt")
    }
}

struct CatalogChallenge: LocalizedError, Identifiable, Sendable {
    let site: CatalogSite
    let url: URL
    var id: CatalogSite { site }
    var errorDescription: String? { L("此网站需要在网页中验证。") }
}

protocol CatalogBrowser: Sendable {
    func document(_ url: URL, site: CatalogSite) async throws -> HTTPReply?
}
#endif
