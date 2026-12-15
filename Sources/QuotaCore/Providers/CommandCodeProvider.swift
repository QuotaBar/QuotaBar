import Foundation
import QuotaModel

// MARK: - Command Code

/// Command Code's plans (Go, GOAT, Pro, Max): the rolling 5-hour and weekly
/// limits, both in dollars, and the month's credit grant (#15).
///
/// Read with, first, a key pasted in Settings (a `user_…` API key, or a
/// commandcode.ai Cookie header); then the key `cmd login` keeps in
/// `~/.commandcode/auth.json`; then a browser's commandcode.ai sign-in. A
/// key asks `/v1/billing/*`, as the CLI does (`/alpha/billing/*` where that
/// is missing, as CodexBar asks); a browser sign-in asks the web app's
/// `/internal/billing/*`. Undocumented; shapes follow the CLI and
/// steipete/CodexBar's provider (MIT).
public struct CommandCodeProvider: QuotaProvider {
    public let id = ProviderID.commandCode
    /// Tests answer in its place.
    var send: HTTPSend = HTTP.live
    var home = FileManager.default.homeDirectoryForCurrentUser

    public init() {}

    static let api = URL(string: "https://api.commandcode.ai")!

    enum Credential: Equatable {
        case apiKey(String, account: String?)
        case cookie(String, browser: String?)
    }

    // MARK: Where the sign-in is

    var authFile: URL { home.appendingPathComponent(".commandcode/auth.json") }

    /// `cmd login`'s file: `{"apiKey": "user_…", "userName": …}`.
    static func stored(_ data: Data) -> (key: String, account: String?)? {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let key = ProviderJSON.string(root["apiKey"]) else { return nil }
        return (key, ProviderJSON.string(root["userName"]))
    }

    /// A key, `Authorization: Bearer …`, a Cookie header, or a session token
    /// alone (which a key never looks like).
    static func pasted(_ raw: String) -> Credential? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("cookie:") { value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        if let bearer = TextMatch.first(#"(?i)^(?:authorization\s*:\s*)?bearer\s+(\S+)$"#, in: value)?.first { value = bearer }
        guard !value.isEmpty, !value.contains(" ") || value.contains("=") else { return nil }
        if value.contains("=") { return .cookie(value, browser: nil) }
        if value.hasPrefix("user_") { return .apiKey(value, account: nil) }
        return .cookie("\(ClaudeWebSession.Site.commandCode.sessionCookie)=\(value)", browser: nil)
    }

    func credentials(config: ConfigStore) -> [Credential] {
        if let raw = config.credential(for: id) { return Self.pasted(raw).map { [$0] } ?? [] }
        var found: [Credential] = []
        if let data = try? Data(contentsOf: authFile), let saved = Self.stored(data) {
            found.append(.apiKey(saved.key, account: saved.account))
        }
        for source in ClaudeWebSession.sources(.commandCode) {
            if case let .session(session) = ClaudeWebSession.read(source, interactive: false, site: .commandCode) {
                found.append(.cookie(session.header, browser: source.name))
            }
        }
        return found
    }

    /// A key pasted or kept by the CLI, which comes before any browser.
    public func hasKey(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || FileManager.default.fileExists(atPath: authFile.path)
    }

    // MARK: QuotaProvider

    public func isConfigured(config: ConfigStore) -> Bool {
        hasKey(config: config) || !ClaudeWebSession.sources(.commandCode).isEmpty
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        if config.credential(for: id) != nil {
            return ProviderSourceInfo(summary: L10n.t("Key in Settings", "设置里的 Key"))
        }
        if FileManager.default.fileExists(atPath: authFile.path) {
            return ProviderSourceInfo(summary: L10n.t("Command Code CLI sign-in", "Command Code CLI 的登录"))
        }
        let names = ClaudeWebSession.detectedNames(.commandCode)
        guard !names.isEmpty else { return nil }
        return ProviderSourceInfo(summary: L10n.t(
            "commandcode.ai sign-in · \(names.joined(separator: ", "))",
            "commandcode.ai 登录 · \(names.joined(separator: "、"))"))
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let candidates = credentials(config: config)
        var rejected: ProviderError?
        for credential in candidates {
            do {
                return try await read(credential)
            } catch let error as ProviderError {
                // A key that is turned down may have a browser sign-in behind it.
                guard case .sessionExpired = error else { throw error }
                rejected = rejected ?? error
            }
        }
        if let rejected { throw rejected }
        if config.credential(for: id) == nil {
            if ClaudeWebSession.needsAuthorization(.commandCode) {
                throw ProviderError.needsAuthorization(hint: ClaudeWebSession.authorizationHint)
            }
            if let browser = ClaudeWebSession.lockedBrowser(for: id, config: config) {
                throw ProviderError.needsAuthorization(hint: ClaudeWebSession.lockedHint(browser))
            }
        }
        throw ProviderError.notConfigured(hint: id.setupHint)
    }

    /// The browsers' commandcode.ai sign-in is sealed with a key not read
    /// yet. Quiet: it never asks.
    public static func needsAuthorization() -> Bool { ClaudeWebSession.needsAuthorization(.commandCode) }

    /// The keychain dialog for the browser's cookie key. A button's, only.
    public static func authorizeAsync() async -> Bool {
        await Task.detached(priority: .userInitiated) { ClaudeWebSession.authorize(.commandCode) }.value
    }

    // MARK: Asking

    func read(_ credential: Credential) async throws -> UsageSnapshot {
        var prefixes: [String]
        var headers = ["Accept": "application/json"]
        let account: String?, source: String
        switch credential {
        case let .apiKey(key, name):
            prefixes = ["/v1", "/alpha"]
            headers["Authorization"] = "Bearer \(key)"
            account = name
            source = name == nil ? L10n.t("API key", "API Key") : L10n.t("Command Code CLI", "Command Code CLI")
        case let .cookie(header, browser):
            prefixes = ["/internal"]
            headers["Cookie"] = header
            headers["Origin"] = "https://commandcode.ai"
            headers["Referer"] = "https://commandcode.ai/"
            headers["User-Agent"] = QwenProvider.browserAgent
            account = nil
            source = browser ?? "Cookie"
        }
        var credits: HTTPResponse?
        var prefix = prefixes[0]
        for candidate in prefixes {
            prefix = candidate
            let response = try await send("GET", Self.api.appendingPathComponent(candidate + "/billing/credits"), headers, nil, 15)
            credits = response
            if response.status != 404 { break }
        }
        guard let credits else { throw ProviderError.badResponse }
        if credits.status == 401 || credits.status == 403 {
            throw ProviderError.sessionExpired(Self.rejectedHint(credential))
        }
        if credits.status == 429 { throw ProviderError.rateLimited }
        // The plan's name and the month's end; the figures stand without them.
        let plan = try? await send("GET", Self.api.appendingPathComponent(prefix + "/billing/subscriptions"), headers, nil, 6)
        var snapshot = try Self.parse(try credits.requireOK().data, subscription: plan.flatMap { $0.status == 200 ? $0.data : nil })
        snapshot.account = account
        snapshot.source = source
        return snapshot
    }

    static func rejectedHint(_ credential: Credential) -> String {
        switch credential {
        case .apiKey(_, account: nil):
            L10n.t("Command Code did not accept the API key. Create another in Command Code Studio → API keys.",
                   "Command Code 不接受这个 API Key。在 Command Code Studio → API keys 里新建一个。")
        case .apiKey:
            L10n.t("Command Code did not accept the CLI's sign-in. Run `cmd login` again.",
                   "Command Code 不接受 CLI 的登录。重新运行 `cmd login`。")
        case .cookie:
            L10n.t("The commandcode.ai sign-in was not accepted. Open commandcode.ai in the browser and sign in again.",
                   "commandcode.ai 的登录没有被接受。在浏览器里打开 commandcode.ai 并重新登录。")
        }
    }

    // MARK: Reading the answer

    /// The monthly grant by plan, for an answer that does not give it.
    static let grants: [String: (name: String, usd: Double)] = [
        "individual-go": ("Go", 10), "individual-go-v1": ("Go", 10),
        "individual-goat": ("GOAT", 70),
        "individual-pro": ("Pro", 30), "individual-pro-v1": ("Pro", 80),
        "individual-max": ("Max", 150), "individual-ultra": ("Ultra", 300),
    ]

    /// `GET …/billing/credits`:
    /// `{"credits":{"monthlyCredits":7.69,"purchasedCredits":0,"monthlyCreditsGranted":10},
    ///   "windowLimits":{"fiveHour":{"used":0.5,"cap":14,"resetAt":<ms>},"weekly":{…}}}`,
    /// dollars left, used and capped. `…/billing/subscriptions`:
    /// `{"success":true,"data":{"planId":"individual-goat","currentPeriodEnd":…}}`.
    public static func parse(_ data: Data, subscription: Data? = nil) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let credits = root["credits"] as? [String: Any],
              let left = ProviderJSON.number(credits["monthlyCredits"])
        else { throw ProviderError.badResponse }
        let limits = root["windowLimits"] as? [String: Any] ?? credits["windowLimits"] as? [String: Any] ?? [:]

        var windows: [UsageWindow] = []
        for (key, seconds) in [("fiveHour", 18_000), ("weekly", 604_800)] {
            guard let limit = limits[key] as? [String: Any],
                  let cap = ProviderJSON.number(limit["cap"]), cap > 0 else { continue }
            let used = max(0, ProviderJSON.number(limit["used"]) ?? 0)
            windows.append(UsageWindow(
                title: WindowTitle.forSeconds(seconds),
                usedPercent: used / cap * 100,
                detail: "\(QuotaFormat.usd(used)) / \(QuotaFormat.usd(cap))",
                resetsAt: QwenProvider.date(limit["resetAt"]),
                windowSeconds: seconds))
        }

        var planID: String?, periodEnd: Date?
        if let subscription, let answer = ProviderJSON.object(subscription) as? [String: Any],
           answer["success"] as? Bool == true, let plan = answer["data"] as? [String: Any]
        {
            planID = ProviderJSON.string(plan["planId"])?.lowercased()
            periodEnd = QwenProvider.date(plan["currentPeriodEnd"])
        }
        let known = planID.flatMap { grants[$0] }
        let granted = ProviderJSON.number(credits["monthlyCreditsGranted"]).flatMap { $0 > 0 ? $0 : nil } ?? known?.usd
        if let granted {
            let used = min(granted, max(0, granted - left))
            windows.append(UsageWindow(
                title: L10n.t("Monthly credits", "每月额度"),
                usedPercent: used / granted * 100,
                detail: L10n.t("\(QuotaFormat.usd(max(0, left))) of \(QuotaFormat.usd(granted)) left",
                               "剩 \(QuotaFormat.usd(max(0, left)))，共 \(QuotaFormat.usd(granted))"),
                resetsAt: periodEnd,
                windowSeconds: 2_592_000))
        } else if left > 0 {
            var window = UsageWindow(title: L10n.t("Monthly credits", "每月额度"))
            window.id = "commandcode-monthly"
            window.credit = CreditAmount(amount: QuotaFormat.usd(left))
            windows.append(window)
        }
        // Bought credit beside the bars, only when there is some.
        if let bought = ProviderJSON.number(credits["purchasedCredits"]), bought > 0 {
            var window = UsageWindow(title: L10n.t("Top-up credits", "充值额度"))
            window.id = "commandcode-top-up"
            window.credit = CreditAmount(amount: QuotaFormat.usd(bought))
            window.extra = true
            windows.append(window)
        }
        guard !windows.isEmpty else {
            throw ProviderError.usageUnavailable(L10n.t(
                "Command Code reports no limits for this account; a free account has none.",
                "Command Code 没有返回这个账号的额度；免费账号没有额度。"))
        }
        return UsageSnapshot(planName: known?.name ?? planID, windows: windows)
    }
}
