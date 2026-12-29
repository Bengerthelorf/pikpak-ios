#if os(iOS)
import SwiftUI
import WebKit

/// One temporary WebKit data store per account and site. No cookie is copied
/// to URLSession, a JSON rule, the keychain, a backup or another origin.
@MainActor
final class CatalogBrowserSessions: CatalogBrowser {
    private var stores: [CatalogSite: WKWebsiteDataStore] = [:]
    private let reads = SharedWork<URL, HTTPReply>(limit: 1)

    func accept(_ store: WKWebsiteDataStore, for site: CatalogSite) { stores[site] = store }

    func retainOnly(_ enabled: Set<CatalogSite>) {
        stores = stores.filter { enabled.contains($0.key) }
    }

    func document(_ url: URL, site: CatalogSite) async throws -> HTTPReply? {
        guard stores[site] != nil, site.permits(url, for: url) else { return nil }
        return try await reads.value(for: url) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.read(CatalogChallenge(site: site, url: url))
        }
    }

    private func read(_ request: CatalogChallenge) async throws -> HTTPReply {
        guard let store = stores[request.site] else { throw CancellationError() }
        let loader = SitePage(request: request, store: store, interactive: false)
        let result = try await loader.read()
        guard stores[request.site] === store else { throw CancellationError() }
        return result
    }
}

struct CatalogVerificationSheet: View {
    let request: CatalogChallenge
    let sessions: CatalogBrowserSessions
    let retry: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var store = WKWebsiteDataStore.nonPersistent()

    var body: some View {
        NavigationStack {
            VerificationPage(request: request, store: store)
                .navigationTitle(request.site.host)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成并重试") {
                            sessions.accept(store, for: request.site)
                            dismiss()
                            retry()
                        }
                    }
                }
        }
    }
}

private struct VerificationPage: UIViewRepresentable {
    let request: CatalogChallenge
    let store: WKWebsiteDataStore

    func makeCoordinator() -> SitePage { SitePage(request: request, store: store, interactive: true) }

    func makeUIView(context: Context) -> WKWebView {
        let web = context.coordinator.web
        web.load(URLRequest(url: request.url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: SitePage) {
        web.navigationDelegate = nil
        web.stopLoading()
    }
}

@MainActor
private final class SitePage: NSObject, WKNavigationDelegate {
    let web: WKWebView
    private let request: CatalogChallenge
    private let interactive: Bool
    private var continuation: CheckedContinuation<HTTPReply, Error>?
    private var timeout: Task<Void, Never>?
    private var status = 200
    private var navigations = 0

    init(request: CatalogChallenge, store: WKWebsiteDataStore, interactive: Bool) {
        self.request = request
        self.interactive = interactive
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.defaultWebpagePreferences.allowsContentJavaScript = interactive
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func read() async throws -> HTTPReply {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(18)) } catch { return }
                    self?.finish(.failure(URLError(.timedOut)))
                }
                web.load(URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<HTTPReply, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        web.navigationDelegate = nil
        web.stopLoading()
        continuation.resume(with: result)
    }

    private func allows(_ url: URL, main: Bool) -> Bool {
        if !main {
            return interactive && (request.site.owns(url) ||
                (url.absoluteString.asHTTPS != nil && url.host == "challenges.cloudflare.com" && (url.port ?? 443) == 443))
        }
        if interactive { return request.site.owns(url) }
        return request.site.permits(url, for: request.url)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame, let url = action.request.url else { return .cancel }
        if frame.isMainFrame { navigations += 1 }
        guard allows(url, main: frame.isMainFrame), interactive || navigations <= 4 else {
            if frame.isMainFrame { finish(.failure(request)) }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard let url = navigation.response.url, allows(url, main: navigation.isForMainFrame) else {
            if navigation.isForMainFrame { finish(.failure(request)) }
            return .cancel
        }
        guard !interactive, let response = navigation.response as? HTTPURLResponse else { return .allow }
        if response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge" {
            finish(.failure(request))
            return .cancel
        }
        guard response.expectedContentLength <= 2 << 20 else {
            finish(.failure(PikError.oversized))
            return .cancel
        }
        status = response.statusCode
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !interactive, continuation != nil else { return }
        guard let url = webView.url, allows(url, main: true) else { finish(.failure(request)); return }
        // Only serialize the requested document. No interaction with verification forms.
        webView.evaluateJavaScript("document.documentElement.outerHTML.slice(0,2097153)", in: nil, in: .defaultClient) { [weak self] result in
            guard let self else { return }
            do {
                guard let html = try result.get() as? String else { throw PikError.malformed }
                guard html.utf8.count <= 2 << 20 else { throw PikError.oversized }
                finish(.success(HTTPReply(data: Data(html.utf8), status: status)))
            } catch { finish(.failure(error)) }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(PikError.unavailable))
    }
}
#endif
