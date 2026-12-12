import Foundation
import QuotaModel

/// The Claude Console's own wallet: the organization's prepaid API credit,
/// the grants it is made of, and what has been spent this month (UTC).
///
/// Separate from the Claude card, which reads the Claude plan's limits and
/// shows only the API credit the plan gives (`ClaudeConsoleCredits`). This
/// card is for people who pay for the API: the whole balance, bought credit
/// included, and the month's spend.
///
/// Billing reads only with the Console's browser sign-in — an API key cannot,
/// and the Admin API is not open to individual accounts. A Cookie header
/// pasted in Settings comes first, then the browsers' platform.claude.com
/// sign-ins, never with a keychain dialog. Endpoints as in
/// steipete/CodexBar's Claude Platform provider, read-only and undocumented:
/// `/api/organizations`, `/prepaid/credits` (required), `/current_spend`
/// (optional: a failure keeps the balance).
public struct ClaudePlatformProvider: QuotaProvider {
    public let id = ProviderID.claudePlatform

    public init() {}

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || !ClaudeWebSession.sources(.console).isEmpty
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        if config.credential(for: id) != nil {
            return ProviderSourceInfo(summary: L10n.t("Cookie in Settings", "设置里的 Cookie"))
        }
        let names = ClaudeConsoleCredits.detectedNames
        guard !names.isEmpty else { return nil }
        return ProviderSourceInfo(summary: L10n.t(
            "platform.claude.com sign-in · \(names.joined(separator: ", "))",
            "platform.claude.com 登录 · \(names.joined(separator: "、"))"))
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        if let pasted = config.credential(for: id), let session = Self.session(pasted: pasted) {
            var snapshot = try await Self.read(session)
            snapshot.source = L10n.t("Cookie", "Cookie")
            return snapshot
        }
        // A kept key that is not a sign-in must not read as the browser's.
        if ConfigStore.readsKeptKey(for: id) { throw ProviderError.notConfigured(hint: id.credentialHint ?? id.setupHint) }
        let sources = ClaudeWebSession.sources(.console)
        guard !sources.isEmpty else {
            if let browser = ClaudeWebSession.lockedBrowser(for: id, config: config) {
                throw ProviderError.needsAuthorization(hint: ClaudeWebSession.lockedHint(browser))
            }
            throw ProviderError.notConfigured(hint: id.setupHint)
        }
        var refused = false, rejected = false
        var failure: Error?
        for source in sources {
            switch ClaudeWebSession.read(source, interactive: false, site: .console) {
            case .refused: refused = true
            case .missing: continue
            case let .session(session):
                do {
                    var snapshot = try await Self.read(session)
                    snapshot.source = source.name
                    return snapshot
                } catch ProviderError.unauthorized {
                    // An old sign-in in one browser; another may be current.
                    rejected = true
                } catch {
                    failure = failure ?? error
                }
            }
        }
        if let failure { throw failure }
        if rejected { throw ProviderError.sessionExpired(Self.expiredHint) }
        if refused { throw ProviderError.needsAuthorization(hint: ClaudeWebSession.authorizationHint) }
        throw ProviderError.notConfigured(hint: id.setupHint)
    }

    static var expiredHint: String {
        L10n.t(
            "The platform.claude.com sign-in was not accepted. Open platform.claude.com in the browser and sign in again.",
            "platform.claude.com 的登录没有被接受。在浏览器里打开 platform.claude.com 并重新登录。")
    }

    /// A pasted `Cookie:` header, the header's value, or a bare `sessionKey`.
    static func session(pasted: String) -> ClaudeWebSession.Session? {
        var text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("cookie:") { text = String(text.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        guard !text.isEmpty else { return nil }
        var cookies: [String: String] = [:]
        if text.contains("=") {
            for pair in text.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[0].isEmpty { cookies[parts[0]] = parts[1] }
            }
        } else {
            cookies["sessionKey"] = text
        }
        guard cookies["sessionKey"]?.isEmpty == false else { return nil }
        return ClaudeWebSession.Session(cookies: cookies)
    }

    /// The first API organization whose billing this member may read.
    static func read(_ session: ClaudeWebSession.Session, now: Date = .now) async throws -> UsageSnapshot {
        let origin = ClaudeConsoleCredits.origin
        let headers = [
            "Cookie": session.header, "User-Agent": ClaudeWebSession.userAgent, "Accept": "application/json",
        ]
        let list = try await HTTP.get(URL(string: "\(origin)/api/organizations")!, headers: headers).requireOK()
        guard let organizations = ClaudeConsoleCredits.organizations(list.data) else { throw ProviderError.badResponse }
        guard !organizations.isEmpty else {
            throw ProviderError.noPlan(L10n.t(
                "This account has no Claude Console API organization. Create one at platform.claude.com.",
                "这个账号没有 Claude Console 的 API 组织。可以在 platform.claude.com 创建一个。"))
        }
        var denied = false
        for organization in organizations {
            let base = "\(origin)/api/organizations/\(organization.id)"
            let credits = try await HTTP.get(URL(string: "\(base)/prepaid/credits")!, headers: headers)
            // 403: no billing access in this one; another may grant it.
            if credits.status == 403 { denied = true; continue }
            _ = try credits.requireOK()
            let spend = try? await HTTP.get(URL(string: "\(base)/current_spend")!, headers: headers)
            return try parse(
                credits: credits.data,
                spend: spend?.status == 200 ? spend?.data : nil,
                organization: organization.name,
                now: now)
        }
        if denied {
            throw ProviderError.usageUnavailable(L10n.t(
                "This member may not read billing in any of the account's Console organizations.",
                "这个成员在账号的所有 Console 组织里都没有查看账单的权限。"))
        }
        throw ProviderError.badResponse
    }

    // MARK: Parsing

    /// `/prepaid/credits` (`amount` is the whole balance, in minor units of
    /// `10^balance.credits.exponent`) and `/current_spend`
    /// (`{"amount":4321,"resets_at":…}`, same units). A spend that is missing
    /// or will not parse costs that row, not the balance.
    public static func parse(credits: Data, spend: Data? = nil, organization: String? = nil, now: Date = .now) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(credits) as? [String: Any],
              let scale = scale(root),
              let total = ProviderJSON.integer(root["amount"]),
              let grants = ClaudeConsoleCredits.grants(credits, now: now)
        else { throw ProviderError.badResponse }
        let balance = Double(max(total, 0)) / scale

        var windows: [UsageWindow] = []
        let balanceWindow = UsageWindow(
            title: L10n.t("API credit balance", "API 额度余额"),
            detail: QuotaFormat.usd(balance))
        windows.append(balanceWindow)

        // The plan's own grant first, then the one that runs out soonest; a
        // spent grant is in the balance's history, not a row.
        let shown = grants
            .filter { $0.remaining > 0 }
            .sorted { lhs, rhs in
                if lhs.isSubscription != rhs.isSubscription { return lhs.isSubscription }
                return (lhs.expiresAt ?? .distantFuture) < (rhs.expiresAt ?? .distantFuture)
            }
            .prefix(12)
        for (index, grant) in shown.enumerated() { windows.append(window(grant, index: index)) }

        if let spent = spend.flatMap({ monthSpend($0, scale: scale) }) {
            var row = UsageWindow(
                title: L10n.t("Spend this month", "本月花费"),
                detail: QuotaFormat.usd(spent.amount),
                note: L10n.t(
                    "API spend since the start of the month (UTC), as the Claude Console's billing page counts it.",
                    "本月（UTC）以来的 API 花费，与 Claude Console 账单页一致。"))
            row.id = "console-spend"
            row.resetsAt = spent.resetsAt
            windows.append(row)
        }

        let given = grants.filter { !$0.purchased }.reduce(0) { $0 + $1.remaining }
        let bought = grants.filter(\.purchased).reduce(0) { $0 + $1.remaining }
        return UsageSnapshot(
            account: organization,
            windows: windows,
            fetchedAt: now,
            balance: BalanceSheet(
                balances: [AccountBalance(
                    currency: "USD",
                    total: balance,
                    paid: bought > 0 ? bought : nil,
                    granted: given > 0 ? given : nil)],
                representedWindowIDs: [balanceWindow.id]))
    }

    static func window(_ grant: ClaudeConsoleCredits.Grant, index: Int) -> UsageWindow {
        let used = max(grant.granted - grant.remaining, 0)
        let day = grant.expiresAt.map(ClaudeConsoleCredits.utcDay)
        let title: String = if grant.isSubscription {
            L10n.t("Plan API credit", "订阅附送额度")
        } else if grant.purchased {
            L10n.t("Purchased credit", "购买的额度")
        } else {
            grant.name ?? L10n.t("Bonus credit", "赠送额度")
        }
        var detail = "\(QuotaFormat.usd(used)) / \(QuotaFormat.usd(grant.granted))"
        if let day { detail += L10n.t(" · expires \(day) (UTC)", " · \(day)（UTC）到期") }
        var window = UsageWindow(
            title: title,
            usedPercent: grant.granted > 0 ? used / grant.granted * 100 : nil,
            detail: detail)
        window.id = "platform-grant-\(index)"
        window.credit = CreditAmount(
            amount: QuotaFormat.usd(grant.remaining),
            caption: L10n.t(
                "Used \(QuotaFormat.usd(used)) of \(QuotaFormat.usd(grant.granted))",
                "已用 \(QuotaFormat.usd(used)) / \(QuotaFormat.usd(grant.granted))"),
            expiresAt: grant.expiresAt)
        return window
    }

    static func monthSpend(_ data: Data, scale: Double) -> (amount: Double, resetsAt: Date?)? {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let amount = ProviderJSON.integer(root["amount"]), amount >= 0
        else { return nil }
        return (Double(amount) / scale, Dates.parseISO(root["resets_at"] as? String))
    }

    /// `10^exponent`, 2 when the reply does not say; nil for a currency
    /// other than dollars or an exponent out of range.
    static func scale(_ root: [String: Any]) -> Double? {
        if let currency = root["currency"] as? String, currency.uppercased() != "USD" { return nil }
        var exponent = 2
        if let reported = ((root["balance"] as? [String: Any])?["credits"] as? [String: Any])?["exponent"],
           !(reported is NSNull)
        {
            guard let value = ProviderJSON.integer(reported), (0...4).contains(value) else { return nil }
            exponent = value
        }
        return pow(10, Double(exponent))
    }

    /// A JSON whole number, not a boolean.
}
