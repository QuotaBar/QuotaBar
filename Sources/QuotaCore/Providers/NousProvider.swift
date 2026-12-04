import Foundation

// MARK: - Nous Portal

/// Nous Research's portal for the Hermes inference API: the daily, weekly
/// and monthly usage windows of the current plans (Plus, Ultra), the monthly
/// credit grant of the older ones, and purchased credits on top of either.
///
/// Read with the access token Hermes Agent keeps after `hermes auth add
/// nous`, in `~/.hermes/auth.json` or its cross-profile copy
/// `shared/nous_auth.json` (`HERMES_HOME` in place of `~/.hermes`), or one
/// pasted or set as `NOUS_PORTAL_ACCESS_TOKEN`. The token lasts about an
/// hour and is never renewed here: Hermes rotates its refresh token on every
/// use and revokes the whole sign-in on a replay, so renewing beside it would
/// sign it out. Any `hermes` run renews it. Endpoint, fields and the token's
/// trusted host follow CodexBar (MIT) and Hermes Agent's `usage_gauges.py`.
public struct NousProvider: QuotaProvider {
    public let id = ProviderID.nous

    public init() {}

    static let defaultPortal = URL(string: "https://portal.nousresearch.com")!

    struct Credential: Equatable {
        var token: String
        var portal: URL
        var expiresAt: Date?
        /// The file it came from; nil for a pasted or environment token.
        var file: String?

        func isExpired(now: Date) -> Bool {
            guard let expiresAt else { return false }
            return expiresAt.timeIntervalSince(now) <= 30
        }
    }

    // MARK: Where the token is

    static func hermesHome(_ environment: [String: String]) -> URL {
        if let custom = ProviderJSON.string(environment["HERMES_HOME"]) {
            return URL(fileURLWithPath: NSString(string: custom).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes", isDirectory: true)
    }

    /// A custom `HERMES_HOME` is the only place looked: another profile's
    /// sign-in is never read in its stead.
    static func authFiles(_ environment: [String: String]) -> [URL] {
        let root = hermesHome(environment)
        return ["auth.json", "shared/nous_auth.json"].map { root.appendingPathComponent($0) }
    }

    /// The three shapes Hermes writes: `providers.nous`, a
    /// `credential_pool.nous` list, or the state object alone. From a pool,
    /// the entry Hermes itself would use: the latest agent-key expiry, then
    /// the latest access-token expiry, then the lowest priority.
    static func stored(_ data: Data) -> (token: String, portal: String?, expiresAt: Date?)? {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { return nil }
        func entry(_ state: [String: Any]) -> (token: String, portal: String?, expiresAt: Date?)? {
            guard let token = ProviderJSON.string(state["access_token"]) else { return nil }
            let expiry = LocalCredentials.parseFlexibleISO(state["expires_at"] as? String) ?? jwtExpiry(token)
            return (token, ProviderJSON.string(state["portal_base_url"]), expiry)
        }
        if let nous = (root["providers"] as? [String: Any])?["nous"] as? [String: Any], let found = entry(nous) {
            return found
        }
        if let pool = (root["credential_pool"] as? [String: Any])?["nous"] as? [[String: Any]] {
            let ranked = pool.compactMap { state -> (found: (token: String, portal: String?, expiresAt: Date?), agent: Double, access: Double, priority: Int)? in
                guard let found = entry(state) else { return nil }
                let agent = LocalCredentials.parseFlexibleISO(state["agent_key_expires_at"] as? String)?.timeIntervalSince1970 ?? 0
                return (found, agent, found.expiresAt?.timeIntervalSince1970 ?? 0, state["priority"] as? Int ?? 0)
            }
            let best = ranked.max { a, b in
                if a.agent != b.agent { return a.agent < b.agent }
                if a.access != b.access { return a.access < b.access }
                return a.priority > b.priority
            }
            if let best { return best.found }
        }
        return entry(root)
    }

    static func jwtExpiry(_ token: String) -> Date? {
        guard let exp = LocalCredentials.jwtPayload(token)?["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    /// Where the token may go: an `https` origin and nothing more, set by the
    /// person (`NOUS_PORTAL_BASE_URL`), else the one Hermes saved if it is
    /// nousresearch.com or under it, else the default portal. A saved address
    /// anywhere else is not followed, so an edited file cannot send the
    /// token away.
    static func portal(_ environment: [String: String], saved: String?) -> URL {
        for key in ["NOUS_PORTAL_BASE_URL", "HERMES_PORTAL_BASE_URL"] {
            if let url = ProviderJSON.string(environment[key]).flatMap(httpsOrigin) { return url }
        }
        if let url = saved.flatMap(httpsOrigin), let host = url.host?.lowercased(),
           host == "nousresearch.com" || host.hasSuffix(".nousresearch.com")
        {
            return url
        }
        return defaultPortal
    }

    static func httpsOrigin(_ raw: String) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard let parts = URLComponents(string: value), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty
        else { return nil }
        return parts.url
    }

    enum Lookup: Equatable {
        case found(Credential)
        /// Hermes' sign-in is there, but its hour is up.
        case expired(String)
        case none
    }

    /// Something pasted first, then `NOUS_PORTAL_ACCESS_TOKEN`, then Hermes'
    /// files, the first whose token has not run out.
    static func lookup(pasted: String?, environment: [String: String] = ProcessInfo.processInfo.environment, now: Date = .now) -> Lookup {
        let given = pasted.flatMap(bareToken) ?? ProviderJSON.string(environment["NOUS_PORTAL_ACCESS_TOKEN"])
        if let given {
            return .found(Credential(token: given, portal: portal(environment, saved: nil), expiresAt: jwtExpiry(given)))
        }
        var expired: String?
        for file in authFiles(environment) {
            guard let data = try? Data(contentsOf: file), let saved = stored(data) else { continue }
            let credential = Credential(
                token: saved.token, portal: portal(environment, saved: saved.portal), expiresAt: saved.expiresAt, file: file.path)
            if credential.isExpired(now: now) {
                expired = expired ?? file.path
                continue
            }
            return .found(credential)
        }
        return expired.map(Lookup.expired) ?? .none
    }

    /// A token, or an `Authorization: Bearer …` line.
    static func bareToken(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let token = TextMatch.first(#"(?i)(?:authorization\s*:\s*)?bearer\s+([A-Za-z0-9._~+/=-]+)"#, in: value)?.first {
            value = token
        }
        return value.isEmpty || value.contains(" ") ? nil : value
    }

    static var expiredHint: String {
        L10n.t(
            "The Nous Portal sign-in Hermes Agent saved has run out (it lasts an hour). Run `hermes` once and it is renewed.",
            "Hermes Agent 保存的 Nous Portal 登录已过期（有效期一小时）。运行一次 `hermes` 即可续期。")
    }

    // MARK: QuotaProvider

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || ProviderJSON.string(ProcessInfo.processInfo.environment["NOUS_PORTAL_ACCESS_TOKEN"]) != nil
            || Self.authFiles(ProcessInfo.processInfo.environment).contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        if config.credential(for: id) != nil {
            return ProviderSourceInfo(summary: L10n.t("Pasted Nous Portal token", "粘贴的 Nous Portal 令牌"))
        }
        switch Self.lookup(pasted: nil) {
        case let .found(credential):
            guard credential.file != nil else {
                return ProviderSourceInfo(summary: "NOUS_PORTAL_ACCESS_TOKEN")
            }
            return ProviderSourceInfo(summary: L10n.t("Hermes Agent sign-in", "Hermes Agent 的登录"))
        case .expired:
            return ProviderSourceInfo(
                summary: L10n.t("Hermes Agent sign-in", "Hermes Agent 的登录"),
                note: L10n.t("Run `hermes` to renew it.", "运行 `hermes` 续期。"))
        case .none:
            return nil
        }
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let credential: Credential
        switch Self.lookup(pasted: config.credential(for: id)) {
        case let .found(found):
            credential = found
        case .expired:
            throw ProviderError.sessionExpired(Self.expiredHint)
        case .none:
            throw ProviderError.notConfigured(hint: id.setupHint)
        }
        if credential.isExpired(now: .now) {
            throw ProviderError.sessionExpired(Self.expiredHint)
        }
        let response = try await HTTP.get(
            credential.portal.appendingPathComponent("api/oauth/account"),
            headers: ["Authorization": "Bearer \(credential.token)", "Accept": "application/json"])
        if response.status == 401 { throw ProviderError.sessionExpired(Self.expiredHint) }
        return try Self.parse(try response.requireOK().data)
    }

    // MARK: Reading the answer

    /// `GET /api/oauth/account`. `usage_window.gauges` carries the windows:
    /// `{"id":"week","scope":"all","used_bp":3915,"resets_at_ms":…}`, where
    /// `used_bp` is basis points used. A gauge is taken on Hermes' own rules —
    /// an integer from 0 to 10000, scope `all` or `top_tier`, each id once —
    /// and one that breaks them is left out rather than failing the card.
    /// Without windows, the older monthly grant is the bar.
    public static func parse(_ data: Data, now: Date = .now) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any], root["error"] == nil else { throw ProviderError.badResponse }
        let subscription = root["subscription"] as? [String: Any] ?? [:]
        let access = root["paid_service_access"] as? [String: Any] ?? [:]
        let user = root["user"] as? [String: Any] ?? [:]
        let organization = root["organisation"] as? [String: Any] ?? [:]

        var windows = gaugeWindows(root["usage_window"])
        let hasGauges = !windows.isEmpty
        let monthly = QwenProvider.number(subscription["monthly_credits"])
        let remaining = QwenProvider.number(subscription["credits_remaining"])
            ?? QwenProvider.number(access["subscription_credits_remaining"])
        let renewal = QwenProvider.date(subscription["current_period_end"])

        if !hasGauges, let monthly, monthly > 0, let remaining {
            let used = max(0, monthly - max(0, remaining))
            windows.append(UsageWindow(
                title: L10n.t("Monthly credits", "每月额度"),
                usedPercent: min(100, used / monthly * 100),
                detail: L10n.t("\(QuotaFormat.usd(max(0, remaining))) of \(QuotaFormat.usd(monthly)) left",
                               "剩 \(QuotaFormat.usd(max(0, remaining)))，共 \(QuotaFormat.usd(monthly))"),
                resetsAt: renewal,
                windowSeconds: 2_592_000))
        }

        // Balances beside the bars: rollover, bought and the total usable,
        // each only when there is something in it, so no row reads "$0.00".
        let purchased = QwenProvider.number(root["purchased_credits_remaining"])
            ?? QwenProvider.number(access["purchased_credits_remaining"])
        let rows: [(String, String, Double?)] = [
            ("nous-rollover", L10n.t("Rollover credits", "结转额度"), QwenProvider.number(subscription["rollover_credits"])),
            ("nous-top-up", L10n.t("Top-up credits", "充值额度"), purchased),
            ("nous-total", L10n.t("Total usable", "可用总额"), QwenProvider.number(access["total_usable_credits"])),
        ]
        for (id, title, amount) in rows {
            guard let amount, amount > 0 else { continue }
            var window = UsageWindow(title: title)
            window.id = id
            window.credit = CreditAmount(amount: QuotaFormat.usd(amount))
            window.extra = true
            windows.append(window)
        }
        guard !windows.isEmpty else { throw ProviderError.badResponse }

        let plan = ProviderJSON.string(subscription["plan"])
            ?? (access["has_active_subscription"] as? Bool == true ? L10n.t("Subscription", "订阅") : nil)
        let account = ProviderJSON.string(user["email"]) ?? ProviderJSON.string(organization["name"])
        return UsageSnapshot(planName: plan, account: account, windows: windows)
    }

    static func gaugeWindows(_ value: Any?) -> [UsageWindow] {
        guard let gauges = (value as? [String: Any])?["gauges"] as? [Any] else { return [] }
        let lengths = ["day": 86_400, "week": 604_800, "month": 2_592_000]
        var seen = Set<String>()
        var main: [(Int, UsageWindow)] = []
        var other: [UsageWindow] = []
        for case let gauge as [String: Any] in gauges {
            guard let id = ProviderJSON.string(gauge["id"]), !seen.contains(id),
                  let scope = gauge["scope"] as? String, scope == "all" || scope == "top_tier",
                  let used = basisPoints(gauge["used_bp"])
            else { continue }
            seen.insert(id)
            let reset = (gauge["resets_at_ms"] as? NSNumber).map(\.doubleValue).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
            if scope == "all", let seconds = lengths[id] {
                main.append((seconds, UsageWindow(
                    title: WindowTitle.forSeconds(seconds), usedPercent: Double(used) / 100, resetsAt: reset, windowSeconds: seconds)))
            } else {
                let title = id == "top_tier"
                    ? L10n.t("Large models (monthly)", "大模型（每月）")
                    : ProviderJSON.string(gauge["label"]) ?? id
                var window = UsageWindow(title: title, usedPercent: Double(used) / 100, resetsAt: reset, scope: title)
                window.id = "nous-\(id)"
                other.append(window)
            }
        }
        return main.sorted { $0.0 < $1.0 }.map(\.1) + other
    }

    /// A whole number of basis points from 0 to 10000, and nothing else.
    static func basisPoints(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let raw = number.doubleValue
        guard raw.rounded() == raw, raw >= 0, raw <= 10_000 else { return nil }
        return Int(raw)
    }
}
