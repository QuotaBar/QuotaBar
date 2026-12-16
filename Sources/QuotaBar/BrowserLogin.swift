import AppKit
import WebKit
import QuotaCore

/// Sign in to a cookie provider without leaving the app: a window with a
/// web view on the provider's own site. The moment the session cookie the
/// provider's API wants shows up in the web view's jar, it is stored as the
/// credential and the window closes. Nothing is read from the user's other
/// browsers — this is the in-app equivalent of CodexBar's "open the site
/// and wait for the cookie", without touching Chrome's or Safari's stores.
@MainActor
final class BrowserLogin: NSObject, WKNavigationDelegate, NSWindowDelegate {
    struct Target {
        let url: URL
        /// The cookie whose arrival means the sign-in finished.
        let cookie: String
        let domain: String
        /// Store every cookie for the domain as a Cookie header, for the
        /// consoles that want the whole session rather than one token.
        var wholeHeader = false
        /// Store the one cookie as `name=value`, so it can never be taken
        /// for an API key the provider also accepts.
        var named = false
        /// Sites the same sign-in may land on instead.
        var otherDomains: [String] = []
        /// Match cookie domains exactly rather than by substring: `mi.com`
        /// must not take in `xiaomi.com`'s cookies.
        var exactDomains = false
        /// Only these cookies go into the header, and all of them in
        /// `required` must be there before the sign-in counts as finished.
        var only: Set<String>?
        var required: [String] = []
        /// A signed-in-only endpoint on the same site. With no cookie to
        /// name — Qoder's session cookie has no fixed name — the window asks
        /// this one from the page itself and takes the cookies once it
        /// answers, which is the same thing the provider will do.
        var probe: String?

        func matches(_ cookieDomain: String) -> Bool {
            let host = cookieDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return ([domain] + otherDomains).contains { exactDomains ? host == $0 : cookieDomain.contains($0) }
        }

        func keeps(_ cookie: HTTPCookie) -> Bool {
            matches(cookie.domain) && !cookie.value.isEmpty && (only?.contains(cookie.name) ?? true)
        }
    }

    static func target(for id: ProviderID) -> Target? {
        switch id {
        case .cursor:
            Target(url: URL(string: "https://cursor.com/dashboard")!, cookie: "WorkosCursorSessionToken", domain: "cursor.com")
        case .kimi:
            // Signing in on kimi.com may end on kimi.ai for a Global account;
            // the provider finds the edition from the cookie either way.
            Target(url: URL(string: "https://www.kimi.com/code/console")!, cookie: "kimi-auth", domain: "kimi.com",
                   named: true, otherDomains: ["kimi.ai"])
        case .alibaba:
            Target(url: URL(string: "https://bailian.console.aliyun.com/cn-beijing/?tab=model#/efm/coding_plan")!,
                   cookie: "login_aliyunid_ticket", domain: "aliyun.com", wholeHeader: true)
        case .mimo:
            // The console moved to mimo.mi.com: its session cookies sit on
            // that host, and `userId` on mi.com.
            Target(url: URL(string: MiMoProvider.console)!,
                   cookie: MiMoProvider.sessionCookie, domain: "mimo.mi.com", wholeHeader: true,
                   otherDomains: ["mi.com"], exactDomains: true,
                   only: MiMoProvider.cookieNames, required: ["userId"])
        case .qoder:
            Target(url: URL(string: "https://qoder.com/account/usage")!,
                   cookie: "", domain: "qoder.com", wholeHeader: true,
                   otherDomains: ["qoder.com.cn"],
                   probe: "/api/v2/me/usages/big_model_credits")
        case .qwen:
            Target(url: URL(string: "https://home.qwencloud.com/billing/subscription/token-plan-individual")!,
                   cookie: "login_aliyunid_ticket", domain: "qwencloud.com", wholeHeader: true)
        default:
            nil
        }
    }

    static func supports(_ id: ProviderID) -> Bool { target(for: id) != nil }

    private static var current: BrowserLogin?

    private let id: ProviderID
    private let target: Target
    private weak var store: UsageStore?
    private var window: NSWindow?
    private var webView: WKWebView?
    private var poll: Task<Void, Never>?
    private var finished = false

    private init(id: ProviderID, target: Target, store: UsageStore) {
        self.id = id
        self.target = target
        self.store = store
    }

    static func present(for id: ProviderID, store: UsageStore) {
        guard let target = target(for: id) else { return }
        current?.close()
        let login = BrowserLogin(id: id, target: target, store: store)
        current = login
        login.show()
    }

    private func show() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 720), configuration: configuration)
        // Some sign-in pages refuse an embedded web view by its user agent;
        // Safari's own is what they expect from a Mac.
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        webView.navigationDelegate = self
        webView.load(URLRequest(url: target.url))
        self.webView = webView

        let window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false)
        window.title = L10n.t("Sign in to \(id.displayName)", "登录 \(id.displayName)")
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // Cookies set by scripts after the page settles never trigger a
        // navigation; look every second and a half as well.
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                await self?.checkCookies()
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await checkCookies() }
    }

    private func checkCookies() async {
        guard !finished, let webView else { return }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        // No cookie to name: the site is signed in when its own reading
        // endpoint answers, asked from the page so it carries the session.
        if target.cookie.isEmpty {
            guard let probe = target.probe,
                  cookies.contains(where: { target.matches($0.domain) && !$0.value.isEmpty }),
                  await answers(probe)
            else { return }
            return finish(with: header(from: cookies))
        }
        guard let match = cookies.first(where: {
            $0.name == target.cookie && target.matches($0.domain) && !$0.value.isEmpty
        }), target.required.allSatisfy({ name in cookies.contains { $0.name == name && target.keeps($0) } })
        else { return }
        if target.wholeHeader {
            finish(with: header(from: cookies))
        } else if target.named {
            finish(with: "\(match.name)=\(match.value)")
        } else {
            finish(with: match.value)
        }
    }

    private func header(from cookies: [HTTPCookie]) -> String {
        cookies
            .filter { target.keeps($0) }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    /// True when `path` answers 200 to the page itself.
    private func answers(_ path: String) async -> Bool {
        guard let webView else { return false }
        let script = "const response = await fetch(path, { credentials: 'include' }); return response.ok"
        let result = try? await webView.callAsyncJavaScript(
            script, arguments: ["path": path], contentWorld: .page)
        return (result as? Bool) == true
    }

    private func finish(with value: String) {
        finished = true
        // A new credential is read by setCredential itself; a second read
        // here went out beside it. The same one again is read once here.
        let unchanged = ConfigStore.shared.ownCredential(for: id) == value.trimmingCharacters(in: .whitespacesAndNewlines)
        store?.setCredential(value, for: id)
        if unchanged { store?.refresh(id) }
        close()
    }

    private func close() {
        poll?.cancel()
        poll = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        webView = nil
        if Self.current === self { Self.current = nil }
    }

    func windowWillClose(_ notification: Notification) {
        close()
    }
}
