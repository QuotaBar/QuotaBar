import Foundation

// MARK: - Augment

/// Augment Code's monthly credits. Read through the Auggie CLI the owner has
/// signed in (`auggie account status`), or with a pasted app.augmentcode.com
/// Cookie, which is used first when there is one. Endpoints and fields follow
/// CodexBar (MIT).
public struct AugmentProvider: QuotaProvider {
    public let id = ProviderID.augment

    static let base = "https://app.augmentcode.com"

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || ToolRunner.locate("auggie") != nil
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        let cli = ToolRunner.locate("auggie") != nil
        if config.credential(for: id) != nil {
            return ProviderSourceInfo(
                summary: L10n.t("Pasted app.augmentcode.com Cookie", "粘贴的 app.augmentcode.com Cookie"),
                note: cli ? L10n.t("Used before the Auggie CLI's sign-in.", "优先于 Auggie CLI 的登录使用。") : nil)
        }
        guard cli else { return nil }
        return ProviderSourceInfo(summary: L10n.t("Auggie CLI sign-in on this Mac", "本机 Auggie CLI 登录"))
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        if let raw = config.credential(for: id) {
            return try await fetchWeb(cookie: try QwenProvider.cookieHeader(raw, for: id))
        }
        guard let path = ToolRunner.locate("auggie") else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let result = await Task.detached { ToolRunner.run(path, ["account", "status"], timeout: 15) }.value
        guard let result else { throw ProviderError.network(L10n.t("auggie timed out", "auggie 超时")) }
        // Signed out, the CLI says so on standard error, which is not kept.
        if result.output.isEmpty, result.status != 0 { throw ProviderError.notConfigured(hint: id.setupHint) }
        return try Self.parseCLI(String(decoding: result.output, as: UTF8.self))
    }

    private func fetchWeb(cookie: String) async throws -> UsageSnapshot {
        let headers = ["Accept": "application/json", "Cookie": cookie]
        let credits = try await HTTP.get(URL(string: Self.base + "/api/credits")!, headers: headers).requireOK().data
        // The plan and the cycle's end only; the credits stand without them.
        let subscription = try? await HTTP.get(URL(string: Self.base + "/api/subscription")!, headers: headers).requireOK().data
        return try Self.parse(credits: credits, subscription: subscription)
    }

    // MARK: Parsing

    /// `GET /api/credits` and, when it answered, `GET /api/subscription`.
    public static func parse(credits: Data, subscription: Data? = nil) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(credits) as? [String: Any] else { throw ProviderError.badResponse }
        let remaining = QwenProvider.number(root["usageUnitsRemaining"])
        let used = QwenProvider.number(root["usageUnitsConsumedThisBillingCycle"])
        let limit: Double? = QwenProvider.number(root["usageUnitsAvailable"]).flatMap { $0 > 0 ? $0 : nil }
            ?? remaining.flatMap { left in used.map { left + $0 } }
        guard remaining != nil || used != nil else { throw ProviderError.badResponse }
        let plan = subscription.flatMap(ProviderJSON.object) as? [String: Any]
        return snapshot(
            remaining: remaining, used: used, limit: limit,
            resetsAt: Dates.parseISO(plan?["billingPeriodEnd"] as? String),
            plan: ProviderJSON.string(plan?["planName"]), account: ProviderJSON.string(plan?["email"]))
    }

    /// `auggie account status`, in either layout the CLI has printed:
    ///
    ///     Max Plan 450,000 credits / month
    ///     11,657 remaining · 953,170 / 964,827 credits used
    ///     2 days remaining in this billing cycle (ends 1/8/2026)
    ///
    ///     319,054 credits remaining                     Max Plan
    ///     450,000 credits / month
    ///     9 days remaining in this billing cycle (ends 6/9/2026)
    public static func parseCLI(_ output: String) throws -> UsageSnapshot {
        if output.contains("Authentication failed") || output.contains("auggie login") { throw ProviderError.unauthorized }
        func count(_ text: String) -> Double? { Double(text.replacingOccurrences(of: ",", with: "")) }
        var perMonth: Double?, remaining: Double?, used: Double?, total: Double?, ends: Date?, plan: String?
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let hit = capture(#"([\d,]+)\s+credits\s*/\s*month"#, in: line).first.flatMap(count) {
                perMonth = hit
            }
            if line.contains("billing cycle") {
                if let day = capture(#"ends\s+(\d{1,2}/\d{1,2}/\d{4})"#, in: line).first {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = "M/d/yyyy"
                    ends = formatter.date(from: day)
                }
                continue
            }
            if let hit = capture(#"([\d,]+)\s+credits\s+remaining"#, in: line).first.flatMap(count) {
                remaining = hit
            } else if line.contains("credits used") {
                remaining = capture(#"([\d,]+)\s+remaining"#, in: line).first.flatMap(count) ?? remaining
                let pair = capture(#"([\d,]+)\s*/\s*([\d,]+)\s+credits used"#, in: line).compactMap(count)
                if pair.count == 2 { used = pair[0]; total = pair[1] }
            }
            if let name = capture(#"\b([A-Z][A-Za-z]*\s+Plan)\b"#, in: line).first { plan = name }
        }
        guard let remaining, let limit = total ?? perMonth, limit > 0 else { throw ProviderError.badResponse }
        return snapshot(remaining: remaining, used: used ?? max(0, limit - remaining), limit: limit,
                        resetsAt: ends, plan: plan, account: nil)
    }

    static func snapshot(remaining: Double?, used: Double?, limit: Double?, resetsAt: Date?, plan: String?, account: String?) -> UsageSnapshot {
        let spent = used ?? limit.flatMap { total in remaining.map { total - $0 } }
        let detail: String? = remaining.map { left in
            limit.map { L10n.t("\(QuotaFormat.grouped(left)) of \(QuotaFormat.grouped($0)) credits left",
                               "剩余 \(QuotaFormat.grouped(left)) / \(QuotaFormat.grouped($0)) 点") }
                ?? L10n.t("\(QuotaFormat.grouped(left)) credits left", "剩余 \(QuotaFormat.grouped(left)) 点")
        }
        return UsageSnapshot(planName: plan, account: account, windows: [UsageWindow(
            title: L10n.t("Monthly credits", "每月额度"),
            usedPercent: spent.flatMap { value in limit.flatMap { ProviderJSON.percent(used: value, total: $0) } },
            detail: detail,
            resetsAt: resetsAt)])
    }

    static func capture(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return [] }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
