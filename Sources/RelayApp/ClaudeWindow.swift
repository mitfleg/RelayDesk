import AppKit
import Network
import RelayCore
import WebKit

/// Opt-in operator check in the CLI process. Never reuse the user's browser data
/// or accept a result from a direct connection if the local proxy goes away.
@available(macOS 14, *)
@MainActor final class ClaudeWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private let expectedIP: String
    private let echo: URL
    private let home = URL(string: "https://claude.ai/")!
    private var verifiedExit = false
    private var status = 0
    private var challenge = false
    private var html = false
    private var pageLoadedAt: TimeInterval?
    private var result: PlusProbe.BrowserResult?
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 590),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)

    private init(expectedIP: String) {
        self.expectedIP = expectedIP
        echo = URL(string: (expectedIP.contains(":") ? Ports.egress6URL : Ports.egressURL) + "/")!
        super.init()
    }

    static func check(port: Int, expectedIP: String) -> PlusProbe.BrowserResult {
        guard let raw = UInt16(exactly: port), raw != 0, let local = NWEndpoint.Port(rawValue: raw),
              InputRules.ip(expectedIP) else { return .unavailable }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: local))
        proxy.allowFailover = false
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.websiteDataStore.proxyConfigurations = [proxy]
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let probe = ClaudeWindow(expectedIP: expectedIP)
        return withExtendedLifetime(probe) { probe.run(app, config: config) }
    }

    private func run(_ app: NSApplication, config: WKWebViewConfiguration) -> PlusProbe.BrowserResult {
        let view = ReadOnlyWebView(frame: window.contentView!.bounds, configuration: config)
        view.navigationDelegate = self
        window.isReleasedWhenClosed = false
        window.title = "RelayDesk · Проверка Claude без входа в аккаунт"
        window.center()
        window.delegate = self
        window.contentView = view
        defer {
            view.navigationDelegate = nil
            view.stopLoading()
            window.delegate = nil
            window.close()
        }
        view.load(URLRequest(url: echo, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8))
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        while result == nil && ProcessInfo.processInfo.systemUptime < deadline {
            autoreleasepool {
                if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.1),
                                             inMode: .default, dequeue: true) { app.sendEvent(event) }
                app.updateWindows()
                if let start = pageLoadedAt, !view.isLoading, ProcessInfo.processInfo.systemUptime - start >= 2,
                   allowed(view.url), !challenge, result == nil {
                    let title = view.title ?? ""
                    let valid = status == 200 && html && Self.verifiedTitle(title, path: view.url?.path ?? "")
                    result = valid ? .verified : .unverified(status)
                }
            }
        }
        return result ?? (challenge ? .challenge(status) : .unavailable)
    }

    private final class ReadOnlyWebView: WKWebView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }
    }

    func windowWillClose(_ notification: Notification) { result = .unavailable }

    private func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return verifiedExit ? url.host == home.host : url == echo
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame != false else { return decisionHandler(.allow) }
        guard allowed(action.request.url) else {
            result = verifiedExit ? .redirect : .wrongExit
            return decisionHandler(.cancel)
        }
        // Allow the site's own same-origin navigation in this read-only window.
        let pageNavigation = action.sourceFrame.isMainFrame && verifiedExit &&
            action.sourceFrame.securityOrigin.host == home.host && action.sourceFrame.securityOrigin.protocol == "https"
        guard action.navigationType != .linkActivated,
              action.request.httpMethod == "GET" || (pageNavigation && action.request.httpMethod == "POST") else {
            result = .form
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard navigationResponse.isForMainFrame else { return decisionHandler(.allow) }
        guard let response = navigationResponse.response as? HTTPURLResponse, allowed(response.url) else {
            result = .unavailable
            return decisionHandler(.cancel)
        }
        pageLoadedAt = nil
        status = response.statusCode
        html = response.mimeType == "text/html"
        challenge = response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
        decisionHandler(.allow)
    }

    nonisolated static func verifiedTitle(_ title: String, path: String) -> Bool {
        let normalized = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard ["/", "/login", "/login/", "/new"].contains(path) else { return false }
        if ["claude", "claude.ai"].contains(normalized) { return true }
        guard path == "/login" || path == "/login/" else { return false }
        let label = normalized.replacingOccurrences(of: " | claude.ai", with: "")
        return ["войти или создать аккаунт", "log in or sign up", "sign in or sign up",
                "log in or create an account", "sign in or create an account"].contains(label) && label != normalized ||
               ["claude – login", "log in to claude", "sign in to claude", "claude | login",
                "claude | log in", "claude | sign in"].contains(normalized)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if verifiedExit && allowed(webView.url) { window.orderFrontRegardless() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard allowed(webView.url), result == nil else { result = .unavailable; return }
        if !verifiedExit {
            guard status == 200, !challenge else { result = .unavailable; return }
            // Only read the plain-text IP echo. No scripts, clicks or form input on Claude.
            webView.evaluateJavaScript("document.body.innerText") { [weak self, weak webView] text, error in
                guard let self, let webView, self.result == nil else { return }
                guard error == nil, webView.url == self.echo, let ip = text as? String,
                      InputRules.sameIP(ip.trimmingCharacters(in: .whitespacesAndNewlines), self.expectedIP)
                else { self.result = .wrongExit; return }
                self.verifiedExit = true
                self.status = 0
                webView.load(URLRequest(url: self.home))
            }
            return
        }
        if challenge { return }
        pageLoadedAt = ProcessInfo.processInfo.systemUptime
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { result = .unavailable }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { result = .unavailable }
    }
}
