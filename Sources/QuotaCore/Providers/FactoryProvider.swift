import Foundation

// MARK: - Factory Droid

/// Factory's Droid: the 5-hour, weekly and monthly token limits of accounts
/// on token-rate-limit billing, or the Standard and Premium token allowances
/// of the billing period on the older plans. Read with a Factory API key —
/// pasted, or `FACTORY_API_KEY` in `~/.factory/.env`, where the Droid CLI
/// reads it too — or a pasted app.factory.ai Cookie or bearer token.
/// Endpoints and fields follow CodexBar (MIT).
public struct FactoryProvider: QuotaProvider {
    public let id = ProviderID.factory

    static let api = URL(string: "https://api.factory.ai")!
    static let app = URL(string: "https://app.factory.ai")!

    struct Credentials: Equatable {
        var cookie: String?
        var bearer: String?
    }

    /// What was pasted: a Cookie header (whose `access-token` is also a
    /// bearer), an `Authorization: Bearer …` line, or a bare key or JWT.
    static func credentials(_ raw: String?) -> Credentials? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let token = AugmentProvider.capture(#"(?i)(?:authorization\s*:\s*)?bearer\s+([A-Za-z0-9._~+/=-]+)"#, in: raw).first {
            return Credentials(bearer: token)
        }
        if let cookie = QwenProvider.normalizeCookie(raw), cookie.contains("=") {
            return Credentials(cookie: cookie, bearer: QwenProvider.cookieValue("access-token", in: cookie))
        }
        guard !raw.contains(" "), !raw.contains(";") else { return nil }
        return Credentials(bearer: raw)
    }

    static var dotEnv: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".factory/.env")
    }

    /// `FACTORY_API_KEY=…` (or `export FACTORY_API_KEY=…`) in a dotenv file.
    static func apiKey(fromDotEnv contents: String) -> String? {
        for raw in contents.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let equals = line.firstIndex(of: "="),
                  line[..<equals].trimmingCharacters(in: .whitespaces) == "FACTORY_API_KEY"
            else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func localKey() -> String? {
        ProviderJSON.string(ProcessInfo.processInfo.environment["FACTORY_API_KEY"])
            ?? (try? String(contentsOf: dotEnv, encoding: .utf8)).flatMap(apiKey(fromDotEnv:))
    }

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || Self.localKey() != nil
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        let local = Self.localKey() != nil
        if let pasted = Self.credentials(config.credential(for: id)) {
            return ProviderSourceInfo(
                summary: pasted.cookie != nil
                    ? L10n.t("Pasted app.factory.ai Cookie", "粘贴的 app.factory.ai Cookie")
                    : L10n.t("Pasted Factory key or token", "粘贴的 Factory 密钥或令牌"),
                note: local ? L10n.t("Used before FACTORY_API_KEY on this Mac.", "优先于本机的 FACTORY_API_KEY 使用。") : nil)
        }
        guard local else { return nil }
        return ProviderSourceInfo(summary: L10n.t("FACTORY_API_KEY in ~/.factory/.env", "~/.factory/.env 里的 FACTORY_API_KEY"))
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let credentials: Credentials
        if let raw = config.credential(for: id) {
            guard let pasted = Self.credentials(raw) else { throw ProviderError.notConfigured(hint: id.setupHint) }
            credentials = pasted
        } else if let key = Self.localKey() {
            credentials = Credentials(bearer: key)
        } else {
            throw ProviderError.notConfigured(hint: id.setupHint)
        }
        // A key or token answers at the API host; a web session at the app's.
        // A refusal says more than a later host's 404, so it is the one kept.
        let hosts = credentials.cookie == nil ? [Self.api, Self.app] : [Self.app, Self.api]
        var kept: Error?
        for host in hosts {
            do {
                return try await fetch(base: host, credentials: credentials)
            } catch {
                if kept.map({ !Self.isRefusal($0) }) ?? true { kept = error }
            }
        }
        throw kept ?? ProviderError.unauthorized
    }

    static func isRefusal(_ error: Error) -> Bool {
        if case ProviderError.unauthorized = error { return true }
        return false
    }

    private func fetch(base: URL, credentials: Credentials) async throws -> UsageSnapshot {
        var headers = [
            "Accept": "application/json", "Content-Type": "application/json",
            "Origin": "https://app.factory.ai", "Referer": "https://app.factory.ai/", "x-factory-client": "web-app",
        ]
        if let cookie = credentials.cookie { headers["Cookie"] = cookie }
        if let bearer = credentials.bearer { headers["Authorization"] = "Bearer \(bearer)" }

        let auth = try await HTTP.get(base.appendingPathComponent("api/app/auth/me"), headers: headers).requireOK().data
        // Only accounts moved to token-rate-limit billing have these.
        let limits = try? await HTTP.get(Self.api.appendingPathComponent("api/billing/limits"), headers: headers).requireOK().data
        if let limits, Self.usesRateLimits(limits) {
            return try Self.parse(auth: auth, limits: limits, usage: nil)
        }
        var components = URLComponents(url: base.appendingPathComponent("api/organization/subscription/usage"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "useCache", value: "true")]
        if let user = Self.userID(auth: auth, bearer: credentials.bearer) {
            components.queryItems?.append(URLQueryItem(name: "userId", value: user))
        }
        let usage = try await HTTP.get(components.url!, headers: headers).requireOK().data
        return try Self.parse(auth: auth, limits: nil, usage: usage)
    }

    static func usesRateLimits(_ limits: Data) -> Bool {
        guard let root = ProviderJSON.object(limits) as? [String: Any] else { return false }
        return root["usesTokenRateLimitsBilling"] as? Bool == true && root["limits"] is [String: Any]
    }

    /// The profile's id, else the bearer JWT's subject.
    static func userID(auth: Data, bearer: String?) -> String? {
        let profile = (ProviderJSON.object(auth) as? [String: Any])?["userProfile"] as? [String: Any]
        if let id = ProviderJSON.string(profile?["id"]) { return id }
        guard let bearer else { return nil }
        let parts = bearer.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload) else { return nil }
        return ProviderJSON.string((ProviderJSON.object(data) as? [String: Any])?["sub"])
    }

    // MARK: Parsing

    /// `GET /api/app/auth/me` for the plan and organisation, and either
    /// `GET /api/billing/limits` (token-rate-limit billing) or
    /// `GET /api/organization/subscription/usage` (Standard and Premium).
    public static func parse(auth: Data?, limits: Data?, usage: Data?, now: Date = .now) throws -> UsageSnapshot {
        let me = auth.flatMap(ProviderJSON.object) as? [String: Any]
        let organization = me?["organization"] as? [String: Any]
        let subscription = organization?["subscription"] as? [String: Any]
        let tier = ProviderJSON.string(subscription?["factoryTier"])
        let planName = ProviderJSON.string((((subscription?["orbSubscription"] as? [String: Any])?["plan"]) as? [String: Any])?["name"])
        let plan = planName ?? tier.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let org = ProviderJSON.string(organization?["name"])

        var windows: [UsageWindow] = []
        if let limits, let root = ProviderJSON.object(limits) as? [String: Any],
           root["usesTokenRateLimitsBilling"] as? Bool == true, let pools = root["limits"] as? [String: Any],
           let standard = pools["standard"] as? [String: Any]
        {
            windows += rateWindows(standard, scope: nil, now: now)
            // Core is a second pool, shown only once it has been drawn on.
            if let core = pools["core"] as? [String: Any], hasUsage(core) {
                windows += rateWindows(core, scope: "Core", now: now)
            }
            if let cents = QwenProvider.number(root["extraUsageBalanceCents"]), cents > 0 {
                var extra = UsageWindow(title: L10n.t("Extra usage", "额外用量"))
                extra.id = "factory-extra-usage"
                extra.credit = CreditAmount(amount: QuotaFormat.usd(cents / 100))
                extra.extra = true
                windows.append(extra)
            }
            guard !windows.isEmpty else { throw ProviderError.badResponse }
        } else {
            guard let usage, let root = ProviderJSON.object(usage) as? [String: Any],
                  let data = root["usage"] as? [String: Any]
            else { throw ProviderError.badResponse }
            let end = QwenProvider.date(data["endDate"])
            for (key, title) in [("standard", L10n.t("Standard tokens", "标准 Token")), ("premium", L10n.t("Premium tokens", "高级 Token"))] {
                guard let pool = data[key] as? [String: Any], let window = tokenWindow(pool, title: title, resetsAt: end) else { continue }
                windows.append(window)
            }
            guard !windows.isEmpty else { throw ProviderError.badResponse }
        }
        return UsageSnapshot(planName: plan, account: org, windows: windows)
    }

    static func rateWindows(_ pool: [String: Any], scope: String?, now: Date) -> [UsageWindow] {
        [("fiveHour", 18_000), ("weekly", 604_800), ("monthly", 2_592_000)].compactMap { key, seconds in
            guard let window = pool[key] as? [String: Any], let used = QwenProvider.number(window["usedPercent"]) else { return nil }
            let left = QwenProvider.number(window["secondsRemaining"]).flatMap { $0 > 0 ? $0 : nil }
            let end = QwenProvider.date(window["windowEnd"])
            let reset = left.map { now.addingTimeInterval($0) } ?? end.flatMap { $0 > now ? $0 : nil }
            // Factory leaves the last figure behind once a short window has
            // run out; its own page shows that as reset, and so does this.
            let stale = reset == nil && end != nil && left == nil
            let title = key == "monthly" ? L10n.t("Monthly", "每月") : WindowTitle.forSeconds(seconds)
            return UsageWindow(
                title: scope.map { "\($0) · \(title)" } ?? title,
                usedPercent: stale ? 0 : min(max(used, 0), 100),
                resetsAt: reset,
                windowSeconds: key == "monthly" ? nil : seconds,
                scope: scope)
        }
    }

    static func hasUsage(_ pool: [String: Any]) -> Bool {
        ["fiveHour", "weekly", "monthly"].contains { key in
            guard let window = pool[key] as? [String: Any] else { return false }
            return (QwenProvider.number(window["usedPercent"]) ?? 0) > 0 || window["windowEnd"] != nil || window["secondsRemaining"] != nil
        }
    }

    /// Allowances past a trillion tokens stand for unlimited.
    static let unlimited = 1_000_000_000_000.0

    static func tokenWindow(_ pool: [String: Any], title: String, resetsAt: Date?) -> UsageWindow? {
        let used = QwenProvider.number(pool["userTokens"]) ?? 0
        let allowance = QwenProvider.number(pool["totalAllowance"]) ?? 0
        let ratio = QwenProvider.number(pool["usedRatio"])
        let reliable = allowance > 0 && allowance <= unlimited
        if allowance > unlimited {
            return UsageWindow(
                title: title,
                detail: L10n.t("Unlimited · \(QuotaFormat.grouped(used)) tokens used", "不限量 · 已用 \(QuotaFormat.grouped(used)) Token"),
                resetsAt: resetsAt)
        }
        // The server's ratio knows plan limits the allowance may not show;
        // 0 beside tokens used against a real allowance is not believed.
        var percent: Double?
        if let ratio, ratio.isFinite, !(ratio == 0 && used > 0 && reliable) {
            if ratio >= -0.001, ratio <= 1.001 {
                percent = ratio * 100
            } else if !reliable, ratio >= -0.1, ratio <= 100.1 {
                percent = ratio
            }
        }
        if percent == nil, reliable { percent = ProviderJSON.percent(used: used, total: allowance) }
        guard percent != nil || reliable else { return nil }
        return UsageWindow(
            title: title,
            usedPercent: percent.map { min(max($0, 0), 100) },
            detail: reliable ? "\(QuotaFormat.grouped(used)) / \(QuotaFormat.grouped(allowance))" : nil,
            resetsAt: resetsAt)
    }
}
