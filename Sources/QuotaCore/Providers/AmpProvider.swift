import Foundation

// MARK: - Amp

/// Amp's free daily allowance, its monthly subscription pools and the
/// individual and workspace credit balances. Something pasted comes first:
/// an access token (ampcode.com → Settings) asks the same balance call the
/// CLI makes; a Cookie with `session` reads the settings page. Otherwise the
/// Amp CLI the owner has signed in answers `amp usage`. Endpoints and the
/// text layouts follow CodexBar (MIT).
public struct AmpProvider: QuotaProvider {
    public let id = ProviderID.amp

    static let balanceURL = URL(string: "https://ampcode.com/api/internal?userDisplayBalanceInfo")!
    static let settingsURL = URL(string: "https://ampcode.com/settings")!

    enum Pasted: Equatable {
        case token(String)
        case cookie(String)
    }

    /// A Cookie header carries `session=`; anything else is a token.
    static func pasted(_ raw: String?) -> Pasted? {
        guard let raw, let value = QwenProvider.normalizeCookie(raw) else { return nil }
        if let session = QwenProvider.cookieValue("session", in: value) { return .cookie("session=\(session)") }
        var token = value
        if token.lowercased().hasPrefix("bearer ") { token = String(token.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        return token.contains("=") || token.contains(" ") ? nil : .token(token)
    }

    /// `AMP_API_KEY` reaches QuotaBar only when it was started from a shell
    /// that has it.
    static var environmentToken: String? {
        ProviderJSON.string(ProcessInfo.processInfo.environment["AMP_API_KEY"])
    }

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || Self.environmentToken != nil || ToolRunner.locate("amp") != nil
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        let cli = ToolRunner.locate("amp") != nil
        switch Self.pasted(config.credential(for: id)) {
        case .token: return ProviderSourceInfo(
            summary: L10n.t("Pasted Amp access token", "粘贴的 Amp 访问令牌"),
            note: cli ? L10n.t("Used before the Amp CLI's sign-in.", "优先于 Amp CLI 的登录使用。") : nil)
        case .cookie: return ProviderSourceInfo(
            summary: L10n.t("Pasted ampcode.com Cookie", "粘贴的 ampcode.com Cookie"),
            note: cli ? L10n.t("Used before the Amp CLI's sign-in.", "优先于 Amp CLI 的登录使用。") : nil)
        case nil:
            if Self.environmentToken != nil { return ProviderSourceInfo(summary: L10n.t("AMP_API_KEY", "AMP_API_KEY")) }
            return cli ? ProviderSourceInfo(summary: L10n.t("Amp CLI sign-in on this Mac", "本机 Amp CLI 登录")) : nil
        }
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        if let raw = config.credential(for: id) {
            switch Self.pasted(raw) {
            case let .token(token): return try await fetchAPI(token: token)
            case let .cookie(cookie): return try await fetchSettingsPage(cookie: cookie)
            case nil: throw ProviderError.notConfigured(hint: id.setupHint)
            }
        }
        if let token = Self.environmentToken { return try await fetchAPI(token: token) }
        guard let path = ToolRunner.locate("amp") else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let result = await Task.detached { ToolRunner.run(path, ["usage"], timeout: 15) }.value
        guard let result else { throw ProviderError.network(L10n.t("amp timed out", "amp 超时")) }
        if result.output.isEmpty, result.status != 0 { throw ProviderError.notConfigured(hint: id.setupHint) }
        return try Self.parse(displayText: String(decoding: result.output, as: UTF8.self))
    }

    private func fetchAPI(token: String) async throws -> UsageSnapshot {
        let body = #"{"method":"userDisplayBalanceInfo","params":{}}"#
        let response = try await HTTP.post(Self.balanceURL, headers: [
            "Authorization": "Bearer \(token)", "Accept": "application/json",
        ], jsonBody: body)
        // The token goes to ampcode.com only; a reply from anywhere else is not Amp's.
        guard response.url?.host.map({ $0 == "ampcode.com" || $0.hasSuffix(".ampcode.com") }) ?? true else {
            throw ProviderError.unauthorized
        }
        return try Self.parseAPI(try response.requireOK().data)
    }

    private func fetchSettingsPage(cookie: String) async throws -> UsageSnapshot {
        let response = try await HTTP.get(Self.settingsURL, headers: [
            "Cookie": cookie, "Accept": "text/html,application/xhtml+xml", "User-Agent": QwenProvider.browserAgent,
        ]).requireOK()
        // An expired session is sent on to the sign-in page.
        if let url = response.url, url.path.contains("login") || url.host == "auth.ampcode.com" { throw ProviderError.unauthorized }
        return try Self.parse(html: String(decoding: response.data, as: UTF8.self))
    }

    // MARK: Parsing

    /// `{"ok":true,"result":{"displayText":"…"}}` — the same text `amp usage` prints.
    public static func parseAPI(_ data: Data, now: Date = .now) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        guard root["ok"] as? Bool == true else {
            let error = root["error"] as? [String: Any]
            if error?["code"] as? String == "auth-required" { throw ProviderError.unauthorized }
            throw ProviderError.network(ProviderJSON.string(error?["message"]) ?? L10n.t("Amp answered with an error.", "Amp 返回了错误。"))
        }
        guard let text = ProviderJSON.string((root["result"] as? [String: Any])?["displayText"]) else { throw ProviderError.badResponse }
        return try parse(displayText: text, now: now)
    }

    private static let amount = #"([0-9][0-9,]*(?:\.[0-9]+)?)"#

    /// The balance text, in the layouts Amp has printed:
    ///
    ///     Signed in as user@example.com (team)
    ///     Amp Free: $4.71/$10 remaining (replenishes +$0.42/hour)
    ///     Amp Free: 61% remaining today (resets daily)
    ///     Amp Megawatt Tier: agent usage $18.57 of $20 remaining (93%), orb usage 732.8h of 750h a1.small orb hours remaining (98%) - period 2026-09-13 to 2026-10-13, resets upon renewal in 27 days
    ///     Subscription Gigawatt: 73% other usage and 91% orb usage remaining - resets upon renewal in 1 month
    ///     Individual credits: $17.23 remaining
    ///     Workspace meow: $5.33 remaining
    ///     Workspace Acme: usage paid by your enterprise
    public static func parse(displayText: String, now: Date = .now) throws -> UsageSnapshot {
        let text = stripANSI(displayText).replacingOccurrences(of: "**", with: "")
        let identity = captures(#"(?im)^\s*Signed in as\s+([^\s(]+)(?:\s+\(([^\r\n)]+)\))?\s*$"#, in: text)
        var windows: [UsageWindow] = []
        var plan: String?

        // Monthly Tier: the dollars are exact, the percentage beside them rounded.
        if let tier = captures(#"(?im)^\s*Amp\s+([^\r\n]+?)\s+Tier:\s*agent\s+usage\s+\$"# + amount + #"\s+of\s+\$"# + amount
                + #"\s+remaining\b([^\r\n]*?)resets\s+upon\s+renewal\s+in\s+([0-9][0-9,]*)\s+(days?|months?)\b"#, in: text),
           let remaining = number(tier[1]), let limit = number(tier[2]), limit > 0
        {
            plan = tier[0]
            let period = tierPeriod(tier[3])
            let reset = period?.end ?? number(tier[4]).flatMap { renewal(Int($0), unit: tier[5], now: now) }
            let seconds = period.map { Int($0.end.timeIntervalSince($0.start)) }
            windows.append(UsageWindow(
                title: L10n.t("Agent usage", "Agent 用量"),
                usedPercent: ProviderJSON.percent(used: limit - remaining, total: limit),
                detail: L10n.t("\(QuotaFormat.usd(remaining)) of \(QuotaFormat.usd(limit)) left",
                               "剩余 \(QuotaFormat.usd(remaining)) / \(QuotaFormat.usd(limit))"),
                resetsAt: reset, windowSeconds: seconds))
            if let orb = captures(#"(?i)\borb\s+usage\s+"# + amount + #"h\s+of\s+"# + amount + #"h\s+a1\.small\s+orb\s+hours\s+remaining\b"#, in: tier[3]),
               let left = number(orb[0]), let hours = number(orb[1]), hours > 0
            {
                windows.append(UsageWindow(
                    title: L10n.t("Orb hours", "Orb 时长"),
                    usedPercent: ProviderJSON.percent(used: hours - left, total: hours),
                    detail: L10n.t("\(hourText(left)) of \(QuotaFormat.grouped(hours))h left",
                                   "剩余 \(hourText(left)) / \(QuotaFormat.grouped(hours))h"),
                    resetsAt: reset, windowSeconds: seconds))
            }
        } else if let subscription = [#"(?im)^\s*Subscription\s+(.+?):"#, #"(?im)^\s*Amp\s+(.+?)\s+Subscription:"#].lazy.compactMap({
            captures($0 + #"\s*"# + amount + #"\s*%\s+other\s+usage\s+and\s+"# + amount
                + #"\s*%\s+orb\s+usage\s+remaining\s*-\s*resets\s+upon\s+renewal\s+in\s+([0-9][0-9,]*)\s+(days?|months?)"#, in: text)
        }).first, let other = number(subscription[1]), let orb = number(subscription[2]) {
            // The older Subscription line gives rounded percentages left.
            plan = subscription[0]
            let reset = number(subscription[3]).flatMap { renewal(Int($0), unit: subscription[4], now: now) }
            windows.append(UsageWindow(title: L10n.t("Other usage", "其他用量"), usedPercent: 100 - min(max(other, 0), 100), resetsAt: reset))
            windows.append(UsageWindow(title: L10n.t("Orb usage", "Orb 用量"), usedPercent: 100 - min(max(orb, 0), 100), resetsAt: reset))
        }

        if let free = captures(#"(?im)^\s*Amp Free:\s*\$?"# + amount + #"\s*/\s*\$?"# + amount
            + #"\s+remaining(?:\s*\(replenishes\s*\+\$?"# + amount + #"\s*/\s*hour\))?"#, in: text),
            let remaining = number(free[0]), let quota = number(free[1]), quota > 0
        {
            // Dollars that refill by the hour: full again once what is used has come back.
            let hourly = number(free[2]) ?? 0
            let used = max(0, quota - remaining)
            windows.append(UsageWindow(
                title: "Amp Free",
                usedPercent: ProviderJSON.percent(used: used, total: quota),
                detail: L10n.t("\(QuotaFormat.usd(remaining)) of \(QuotaFormat.usd(quota)) left",
                               "剩余 \(QuotaFormat.usd(remaining)) / \(QuotaFormat.usd(quota))"),
                resetsAt: hourly > 0 && used > 0 ? now.addingTimeInterval(used / hourly * 3600) : nil,
                windowSeconds: hourly > 0 ? Int(max(1, (quota / hourly).rounded())) * 3600 : nil))
        } else if let free = captures(#"(?im)^\s*Amp Free:\s*"# + amount + #"\s*%\s+remaining"#, in: text), let left = number(free[0]) {
            // The daily allowance starts over at 8 pm in New York.
            windows.append(UsageWindow(
                title: "Amp Free", usedPercent: 100 - min(max(left, 0), 100),
                resetsAt: nextFreeReset(after: now), windowSeconds: 86_400))
        }

        func balance(_ title: String, id: String, _ value: Double) -> UsageWindow {
            var window = UsageWindow(title: title)
            window.id = id
            window.credit = CreditAmount(amount: QuotaFormat.usd(value))
            window.extra = true
            return window
        }
        if let credits = captures(#"(?im)^\s*Individual credits:\s*\$?"# + amount + #"\s+remaining"#, in: text).flatMap({ number($0[0]) }) {
            windows.append(balance(L10n.t("Individual credits", "个人额度"), id: "amp-individual", credits))
        }
        for workspace in allCaptures(#"(?im)^\s*Workspace\s+(.+?):\s*\$?"# + amount + #"\s+remaining"#, in: text) {
            guard let value = number(workspace[1]) else { continue }
            windows.append(balance(L10n.t("Workspace \(workspace[0])", "工作区 \(workspace[0])"), id: "amp-workspace-\(workspace[0])", value))
        }
        // An enterprise pays; there is no figure to show, only that it is so.
        let enterprise = allCaptures(#"(?im)^\s*Workspace\s+(.+?):\s*usage\s+paid\s+by\s+your\s+enterprise\b"#, in: text).map { $0[0] }
        for name in enterprise {
            windows.append(UsageWindow(
                title: L10n.t("Workspace \(name)", "工作区 \(name)"),
                detail: L10n.t("Paid by your enterprise", "由企业支付")))
        }

        guard !windows.isEmpty else {
            if identity == nil, looksSignedOut(text) { throw ProviderError.unauthorized }
            throw ProviderError.badResponse
        }
        let hasFree = windows.contains { $0.title == "Amp Free" }
        return UsageSnapshot(
            planName: plan ?? (hasFree ? "Amp Free" : enterprise.isEmpty ? nil : "Enterprise"),
            account: identity.flatMap { ProviderJSON.string($0[0]) },
            windows: windows)
    }

    /// The settings page's own data, for a pasted Cookie: the free tier only,
    /// `freeTierUsage: {quota, used, hourlyReplenishment, windowHours}`.
    public static func parse(html: String, now: Date = .now) throws -> UsageSnapshot {
        for token in ["freeTierUsage", "getFreeTierUsage"] {
            guard let object = object(after: token, in: html),
                  let quota = field("quota", in: object), quota > 0,
                  let used = field("used", in: object),
                  let hourly = field("hourlyReplenishment", in: object)
            else { continue }
            let hours = field("windowHours", in: object)
            return UsageSnapshot(planName: "Amp Free", windows: [UsageWindow(
                title: "Amp Free",
                usedPercent: ProviderJSON.percent(used: used, total: quota),
                detail: L10n.t("\(QuotaFormat.usd(max(0, quota - used))) of \(QuotaFormat.usd(quota)) left",
                               "剩余 \(QuotaFormat.usd(max(0, quota - used))) / \(QuotaFormat.usd(quota))"),
                resetsAt: hourly > 0 && used > 0 ? now.addingTimeInterval(used / hourly * 3600) : nil,
                windowSeconds: hours.map { Int($0 * 3600) })])
        }
        if looksSignedOut(html) { throw ProviderError.unauthorized }
        throw ProviderError.badResponse
    }

    // MARK: Helpers

    static func nextFreeReset(after date: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: "America/New_York") else { return nil }
        calendar.timeZone = zone
        return calendar.nextDate(after: date, matching: DateComponents(hour: 20), matchingPolicy: .nextTime)
    }

    /// `period 2026-09-13 to 2026-10-13`: day dates, taken at UTC midnight.
    static func tierPeriod(_ text: String) -> (start: Date, end: Date)? {
        guard let days = captures(#"\bperiod\s+(\d{4}-\d{2}-\d{2})\s+to\s+(\d{4}-\d{2}-\d{2})\b"#, in: text) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let start = formatter.date(from: days[0]), let end = formatter.date(from: days[1]), end > start else { return nil }
        return (start, end)
    }

    static func renewal(_ value: Int, unit: String, now: Date) -> Date? {
        guard value >= 0, value < 10_000 else { return nil }
        if unit.lowercased().hasPrefix("month") {
            return Calendar(identifier: .gregorian).date(byAdding: .month, value: value, to: now)
        }
        return now.addingTimeInterval(TimeInterval(value) * 86_400)
    }

    /// Whole hours, rounded down; under an hour but not none reads "< 1h".
    static func hourText(_ hours: Double) -> String {
        hours > 0 && hours < 1 ? "< 1h" : "\(Int(hours.rounded(.down)))h"
    }

    static func number(_ text: String) -> Double? { Double(text.replacingOccurrences(of: ",", with: "")) }

    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }

    static func looksSignedOut(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["sign in", "log in", "login"].contains(where: lower.contains)
    }

    /// The `{…}` that follows `token`, braces inside strings skipped.
    static func object(after token: String, in text: String) -> String? {
        guard let range = text.range(of: token), let open = text[range.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        var index = open
        while index < text.endIndex {
            let char = text[index]
            if inString {
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return String(text[open...index]) }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// `key: 12.5` or `"key":12.5`, in JSON or in the page's script.
    static func field(_ key: String, in text: String) -> Double? {
        captures(#"\b"# + NSRegularExpression.escapedPattern(for: key) + #"\b"?\s*:\s*([0-9]+(?:\.[0-9]+)?)"#, in: text).flatMap { Double($0[0]) }
    }

    static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return groups(match, in: text)
    }

    static func allCaptures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { groups($0, in: text) }
    }

    private static func groups(_ match: NSTextCheckingResult, in text: String) -> [String] {
        (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) } ?? ""
        }
    }
}
