import Foundation
import QuotaModel

/// The OpenAI API Platform organization (platform.openai.com): what is left
/// of its credit and what it spends — not ChatGPT or Codex limits.
///
/// The Codex card already reads one thing here: the API credit a ChatGPT
/// plan pays into a linked organization, matched by its deadline
/// (`CodexAPICredits`). This card is the whole organization instead — every
/// grant together, and the spend of every key — so it takes the same keys
/// (`CodexAPICredits.keys`) but never shows the plan's grant as a row of its
/// own.
///
/// Two ways in, as in steipete/CodexBar's OpenAI provider, each kept when it
/// answers:
/// 1. An organization Admin key (`sk-admin-…`): `/v1/organization/costs` and
///    `/v1/organization/usage/completions`, daily over the last 31 days (UTC).
/// 2. Any key: `/v1/dashboard/billing/credit_grants`, the balance. Not in
///    OpenAI's public reference, and newer project keys may not read it.
public struct OpenAIAPIProvider: QuotaProvider {
    public let id = ProviderID.openai

    public init() {}

    /// A key pasted on this card, else the Codex card's API key setting and
    /// the keys found on this Mac (environment, `~/.codex/auth.json`, shell
    /// start-up files), Admin keys first.
    static func keys(config: ConfigStore) -> [CodexAPICredits.APIKey] {
        if let pasted = config.credential(for: .openai)?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty {
            return [CodexAPICredits.APIKey(value: pasted, source: L10n.t("Settings", "设置"))]
        }
        return CodexAPICredits.keys(saved: config.openAIKey)
    }

    public func isConfigured(config: ConfigStore) -> Bool { !Self.keys(config: config).isEmpty }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        guard let key = Self.keys(config: config).first else { return nil }
        return ProviderSourceInfo(
            summary: key.isAdmin
                ? L10n.t("Admin key · \(key.source)", "Admin Key · \(key.source)")
                : L10n.t("API key · \(key.source)", "API Key · \(key.source)"),
            note: key.isAdmin
                ? nil
                : L10n.t(
                    "An ordinary key reads the credit balance at most. An organization Admin key (sk-admin-…) also reads spend and requests.",
                    "普通 Key 最多只能读到额度余额。组织的 Admin Key（sk-admin-…）还能读到花费和请求数。"))
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let keys = Self.keys(config: config)
        guard !keys.isEmpty else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let now = Date()
        var failure: Error?

        var usage: (costs: [Data], completions: [Data])?
        for key in keys where key.isAdmin {
            do {
                let costs = try await Self.pages("/v1/organization/costs", key: key, now: now)
                // Requests and tokens are extras; the spend stands without them.
                let completions = (try? await Self.pages("/v1/organization/usage/completions", key: key, now: now)) ?? []
                usage = (costs, completions)
                break
            } catch {
                failure = failure ?? error
            }
        }

        var grants: Data?
        for key in keys {
            guard let response = try? await HTTP.get(
                URL(string: "https://api.openai.com/v1/dashboard/billing/credit_grants")!, headers: Self.headers(key))
            else { continue }
            if response.status == 200 { grants = response.data; break }
            // An Admin key is not meant to read this; its refusal says nothing.
            guard !key.isAdmin else { continue }
            if response.status == 401 {
                failure = ProviderError.unauthorized
            } else if failure == nil, response.status != 403, response.status != 404 {
                failure = ProviderError.http(response.status)
            }
        }

        guard usage != nil || grants != nil else {
            if let error = failure as? ProviderError, case .unauthorized = error { throw error }
            if keys.contains(where: \.isAdmin), let failure { throw failure }
            throw ProviderError.usageUnavailable(L10n.t(
                "This key cannot read the organization's billing. Use an organization Admin key (platform.openai.com → Settings → Admin keys).",
                "这个 Key 读不到组织的账单。请改用组织的 Admin Key（platform.openai.com → Settings → Admin keys）。"))
        }
        var snapshot = try Self.parse(costs: usage?.costs ?? [], completions: usage?.completions ?? [], grants: grants, now: now)
        snapshot.source = keys.first?.source
        return snapshot
    }

    private static func headers(_ key: CodexAPICredits.APIKey) -> [String: String] {
        ["Authorization": "Bearer \(key.value)", "Accept": "application/json", "User-Agent": "QuotaBar"]
    }

    /// The 31 UTC days ending today, every page.
    static func pages(_ path: String, key: CodexAPICredits.APIKey, now: Date) async throws -> [Data] {
        let start = startOfDay(now).addingTimeInterval(-30 * 86_400)
        var out: [Data] = []
        var page: String?
        for _ in 0..<6 {
            var components = URLComponents(string: "https://api.openai.com\(path)")!
            components.queryItems = [
                URLQueryItem(name: "start_time", value: String(Int(start.timeIntervalSince1970))),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "limit", value: "31"),
            ] + (page.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
            let response = try await HTTP.get(components.url!, headers: headers(key)).requireOK()
            out.append(response.data)
            guard let root = ProviderJSON.object(response.data) as? [String: Any],
                  root["has_more"] as? Bool == true,
                  let next = root["next_page"] as? String, !next.isEmpty, next != page
            else { return out }
            page = next
        }
        return out
    }

    // MARK: Parsing

    /// One UTC day's figures.
    struct Day: Equatable {
        var cost = 0.0
        var requests = 0
        var tokens = 0
    }

    /// `costs` and `completions`: pages of
    /// `{"data":[{"start_time":…,"end_time":…,"results":[…]}],"has_more":false}`,
    /// cost results carrying `amount.value` in dollars, completion results
    /// `num_model_requests`, `input_tokens` and `output_tokens`. `grants`:
    /// `{"total_granted":…,"total_used":…,"total_available":…,"grants":{"data":[…]}}`.
    public static func parse(costs: [Data], completions: [Data] = [], grants: Data? = nil, now: Date = .now) throws -> UsageSnapshot {
        var days: [Date: Day] = [:]
        var sawCosts = false
        for page in costs {
            guard let buckets = buckets(page) else { throw ProviderError.badResponse }
            sawCosts = true
            for (start, results) in buckets {
                for result in results {
                    guard let amount = result["amount"] as? [String: Any],
                          (amount["currency"] as? String ?? "usd").lowercased() == "usd",
                          let value = number(amount["value"])
                    else { continue }
                    days[start, default: Day()].cost += value
                }
            }
        }
        for page in completions {
            guard let buckets = buckets(page) else { continue }
            for (start, results) in buckets {
                for result in results {
                    days[start, default: Day()].requests += Int(number(result["num_model_requests"]) ?? 0)
                    days[start, default: Day()].tokens += Int((number(result["input_tokens"]) ?? 0) + (number(result["output_tokens"]) ?? 0))
                }
            }
        }
        let balance = grants.flatMap { creditBalance($0, now: now) }
        guard sawCosts || balance != nil else { throw ProviderError.badResponse }

        var windows: [UsageWindow] = []
        var represented: [String] = []
        var balances: [AccountBalance] = []
        if let balance {
            let row = UsageWindow(
                title: L10n.t("Credit balance", "额度余额"),
                detail: L10n.t(
                    "\(QuotaFormat.usd(balance.available)) left of \(QuotaFormat.usd(balance.granted))",
                    "剩余 \(QuotaFormat.usd(balance.available)) / 共 \(QuotaFormat.usd(balance.granted))"))
            windows.append(row)
            represented.append(row.id)
            balances.append(AccountBalance(currency: "USD", total: balance.available, granted: balance.granted))
            // Only the deadline nearest; a ChatGPT plan's grant is the Codex
            // card's row, so grants are not listed one by one here.
            if let next = balance.nextExpiring {
                var expiring = UsageWindow(title: L10n.t("Next credit to expire", "最先到期的额度"))
                expiring.id = "openai-expiring-credit"
                expiring.credit = CreditAmount(
                    amount: QuotaFormat.usd(next.remaining),
                    caption: L10n.t("Of \(QuotaFormat.usd(balance.available)) in all", "共 \(QuotaFormat.usd(balance.available))"),
                    expiresAt: next.expiresAt)
                windows.append(expiring)
            }
        }

        var usage: [KeyUsagePeriod: KeyUsageFigures] = [:]
        var chart: [KeyUsagePeriod: [UsageBucket]] = [:]
        if sawCosts {
            let today = startOfDay(now)
            func figures(since start: Date) -> KeyUsageFigures {
                let kept = days.filter { $0.key >= start && $0.key <= now }.values
                let requests = kept.reduce(0) { $0 + $1.requests }, tokens = kept.reduce(0) { $0 + $1.tokens }
                return KeyUsageFigures(
                    costs: [Money(currency: "USD", amount: kept.reduce(0) { $0 + $1.cost })],
                    requests: completions.isEmpty ? nil : requests,
                    tokens: completions.isEmpty ? nil : tokens)
            }
            func series(_ count: Int) -> [UsageBucket] {
                (0..<count).reversed().map { back in
                    let start = today.addingTimeInterval(-Double(back) * 86_400)
                    let day = days[start] ?? Day()
                    return UsageBucket(
                        start: start,
                        costs: [Money(currency: "USD", amount: day.cost)],
                        requests: completions.isEmpty ? nil : day.requests,
                        tokens: completions.isEmpty ? nil : day.tokens)
                }
            }
            usage[.today] = figures(since: today)
            usage[.last7] = figures(since: today.addingTimeInterval(-6 * 86_400))
            usage[.last30] = figures(since: today.addingTimeInterval(-29 * 86_400))
            chart[.last7] = series(7)
            chart[.last30] = series(30)

            let month = startOfMonth(now)
            let spent = days.filter { $0.key >= month && $0.key <= now }.values.reduce(0) { $0 + $1.cost }
            var row = UsageWindow(
                title: L10n.t("Spend this month", "本月花费"),
                detail: QuotaFormat.usd(spent),
                resetsAt: nextMonth(now),
                note: L10n.t(
                    "The organization's API spend since the start of the month (UTC), every key and project.",
                    "组织本月（UTC）以来的 API 花费，包括所有 Key 和项目。"))
            row.id = "openai-month-spend"
            windows.append(row)
        }

        return UsageSnapshot(
            windows: windows,
            fetchedAt: now,
            balance: BalanceSheet(
                balances: balances,
                usage: usage,
                chart: chart,
                keysNote: sawCosts ? nil : L10n.t(
                    "An organization Admin key (sk-admin-…) also shows spend, requests and tokens.",
                    "填组织的 Admin Key（sk-admin-…）还能看到花费、请求数和 token 数。"),
                representedWindowIDs: represented))
    }

    /// Each bucket's UTC day and its results; nil for a page that is not one.
    static func buckets(_ data: Data) -> [(Date, [[String: Any]])]? {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let list = root["data"] as? [[String: Any]]
        else { return nil }
        return list.compactMap { bucket in
            guard let seconds = number(bucket["start_time"]) else { return nil }
            let start = startOfDay(Date(timeIntervalSince1970: seconds))
            return (start, bucket["results"] as? [[String: Any]] ?? [])
        }
    }

    struct CreditBalance: Equatable {
        var granted: Double
        var used: Double
        var available: Double
        var nextExpiring: (remaining: Double, expiresAt: Date)?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.granted == rhs.granted && lhs.used == rhs.used && lhs.available == rhs.available
                && lhs.nextExpiring?.remaining == rhs.nextExpiring?.remaining
                && lhs.nextExpiring?.expiresAt == rhs.nextExpiring?.expiresAt
        }
    }

    /// `credit_grants`; `expires_at` is in Unix seconds. A grant already
    /// past its deadline or spent is not the next to expire.
    static func creditBalance(_ data: Data, now: Date = .now) -> CreditBalance? {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let granted = number(root["total_granted"]),
              let available = number(root["total_available"])
        else { return nil }
        let used = number(root["total_used"]) ?? max(granted - available, 0)
        let list = ((root["grants"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
        let next = list.compactMap { grant -> (remaining: Double, expiresAt: Date)? in
            guard let seconds = number(grant["expires_at"]), let amount = number(grant["grant_amount"]) else { return nil }
            let expires = Date(timeIntervalSince1970: seconds)
            let remaining = amount - (number(grant["used_amount"]) ?? 0)
            guard expires > now, remaining > 0 else { return nil }
            return (remaining, expires)
        }.min { $0.expiresAt < $1.expiresAt }
        return CreditBalance(granted: granted, used: max(used, 0), available: max(available, 0), nextExpiring: next)
    }

    // MARK: UTC calendar

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func startOfDay(_ date: Date) -> Date { utc.startOfDay(for: date) }

    static func startOfMonth(_ date: Date) -> Date {
        utc.date(from: utc.dateComponents([.year, .month], from: date)) ?? startOfDay(date)
    }

    static func nextMonth(_ date: Date) -> Date? { utc.date(byAdding: .month, value: 1, to: startOfMonth(date)) }

    private static func number(_ value: Any?) -> Double? {
        if let text = value as? String { return Double(text).flatMap { $0.isFinite ? $0 : nil } }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
            return number.doubleValue
        }
        return nil
    }
}
