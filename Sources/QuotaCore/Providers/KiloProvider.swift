import Foundation

// MARK: - Kilo Code

/// Kilo Code's prepaid credits and Kilo Pass, from the tRPC batch app.kilo.ai
/// itself calls. Endpoint, procedures and fields follow CodexBar's (MIT) Kilo
/// provider; the organization scope it offers is left out, so this reads the
/// personal account.
///
/// The Kilo CLI's sign-in (`kilo auth login`, ~/.local/share/kilo/auth.json)
/// comes first; a pasted Kilo API key is the fallback, and is tried as well
/// when that sign-in is turned down. The VS Code extension keeps its token in
/// the editor's encrypted secret storage, which is not read.
public struct KiloProvider: QuotaProvider {
    public let id = ProviderID.kilo

    static let procedures = ["user.getCreditBlocks", "kiloPass.getState"]

    static var batchURL: URL {
        let input = Dictionary(uniqueKeysWithValues: procedures.indices.map { (String($0), ["json": NSNull()]) })
        let inputJSON = String(decoding: (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        var components = URLComponents(string: "https://app.kilo.ai/api/trpc/" + procedures.joined(separator: ","))!
        components.queryItems = [URLQueryItem(name: "batch", value: "1"), URLQueryItem(name: "input", value: inputJSON)]
        return components.url!
    }

    static func authFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".local/share/kilo/auth.json")
    }

    static func cliToken(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        guard let data = try? Data(contentsOf: authFile(home: home)) else { return nil }
        return parseAuthFile(data)
    }

    /// `{"kilo":{"type":"oauth","access":"…"}}`.
    static func parseAuthFile(_ data: Data) -> String? {
        ProviderJSON.string(((ProviderJSON.object(data) as? [String: Any])?["kilo"] as? [String: Any])?["access"])
    }

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || Self.cliToken() != nil
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let pasted = config.credential(for: id)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ConfigStore.readsKeptKey(for: id), let token = Self.cliToken() {
            do {
                return try await Self.fetch(token: token)
            } catch ProviderError.unauthorized {
                if let pasted, !pasted.isEmpty, pasted != token { return try await Self.fetch(token: pasted) }
                throw ProviderError.sessionExpired(L10n.t(
                    "The Kilo CLI's sign-in is no longer accepted. Run `kilo auth login` again.",
                    "Kilo CLI 的登录已失效。请重新运行 `kilo auth login`。"))
            }
        }
        guard let pasted, !pasted.isEmpty else { throw ProviderError.notConfigured(hint: id.setupHint) }
        return try await Self.fetch(token: pasted)
    }

    static func fetch(token: String) async throws -> UsageSnapshot {
        let response = try await HTTP.get(batchURL, headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"])
        // A batch with one failing procedure answers 207 or the failing
        // status; the body says which, so only a refusal is decided here.
        switch response.status {
        case 401, 403: throw ProviderError.unauthorized
        case 429: throw ProviderError.rateLimited
        case 500...: throw ProviderError.http(response.status)
        default: return try parse(response.data)
        }
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        let pasted = config.credential(for: id) != nil
        if Self.cliToken() != nil {
            return ProviderSourceInfo(
                summary: L10n.t("Kilo CLI sign-in on this Mac", "Kilo CLI 本机登录"),
                note: pasted
                    ? L10n.t("The pasted API key is used only if the CLI's sign-in is turned down.",
                             "粘贴的 API Key 只在 CLI 的登录被拒绝时使用。")
                    : nil)
        }
        return pasted ? ProviderSourceInfo(summary: L10n.t("Pasted API key", "粘贴的 API Key")) : nil
    }

    /// The batch reply: one entry per procedure, in order, each
    /// `{"result":{"data":{"json":…}}}` (or `data` without `json`) or
    /// `{"error":{"json":{"message":…,"data":{"code":"UNAUTHORIZED"}}}}`.
    ///
    /// Credit blocks carry micro-dollars (`amount_mUsd`, `balance_mUsd`); the
    /// pass state carries dollars for the current period.
    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) else { throw ProviderError.badResponse }
        let entries: [[String: Any]]
        if let list = root as? [[String: Any]] {
            entries = list
        } else if let single = root as? [String: Any], single["result"] != nil || single["error"] != nil {
            entries = [single]
        } else {
            throw ProviderError.badResponse
        }
        var payloads: [Any?] = []
        for entry in entries.prefix(procedures.count) {
            if let error = entry["error"] {
                let text = String(describing: error).lowercased()
                if text.contains("unauthorized") || text.contains("forbidden") { throw ProviderError.unauthorized }
                throw ProviderError.badResponse
            }
            payloads.append(resultPayload(entry))
        }
        while payloads.count < procedures.count { payloads.append(nil) }

        var windows: [UsageWindow] = []
        var balances: [AccountBalance] = []
        var represented: [String] = []
        if let credits = creditFigures(payloads[0]) {
            let credit = UsageWindow(
                title: L10n.t("Credits", "额度"),
                usedPercent: credits.total > 0 ? ProviderJSON.percent(used: credits.total - credits.remaining, total: credits.total) : nil,
                detail: credits.total > 0
                    ? L10n.t("\(money(credits.remaining)) left of \(money(credits.total))", "剩余 \(money(credits.remaining)) / 共 \(money(credits.total))")
                    : L10n.t("\(money(credits.remaining)) left", "剩余 \(money(credits.remaining))"))
            windows.append(credit)
            represented.append(credit.id)
            balances.append(AccountBalance(currency: "USD", total: credits.remaining))
        }
        let subscription = subscriptionState(payloads[1])
        if let subscription, let base = QwenProvider.number(subscription["currentPeriodBaseCreditsUsd"]) {
            let used = max(0, QwenProvider.number(subscription["currentPeriodUsageUsd"]) ?? 0)
            let bonus = max(0, QwenProvider.number(subscription["currentPeriodBonusCreditsUsd"]) ?? 0)
            let total = max(0, base) + bonus
            let reset = ["nextBillingAt", "nextRenewalAt", "renewsAt", "renewAt"].lazy.compactMap { QwenProvider.date(subscription[$0]) }.first
            var detail = "\(money(used)) / \(money(max(0, base)))"
            if bonus > 0 { detail += L10n.t(" (+ \(money(bonus)) bonus)", "（另有赠送 \(money(bonus))）") }
            windows.append(UsageWindow(
                title: "Kilo Pass",
                usedPercent: total > 0 ? ProviderJSON.percent(used: used, total: total) : 100,
                detail: detail,
                resetsAt: reset))
        }
        guard !windows.isEmpty else { throw ProviderError.badResponse }
        return UsageSnapshot(
            planName: subscription.map(planName),
            windows: windows,
            balance: balances.isEmpty ? nil : BalanceSheet(balances: balances, representedWindowIDs: represented))
    }

    static func resultPayload(_ entry: [String: Any]) -> Any? {
        guard let result = entry["result"] as? [String: Any] else { return nil }
        if let data = result["data"] as? [String: Any] {
            if let json = data["json"] { return json is NSNull ? nil : json }
            return data
        }
        if let json = result["json"] { return json is NSNull ? nil : json }
        return nil
    }

    /// Sums the blocks; an account with none reports only its total balance.
    static func creditFigures(_ payload: Any?) -> (total: Double, remaining: Double)? {
        guard let object = payload as? [String: Any] else { return nil }
        if let blocks = object["creditBlocks"] as? [[String: Any]], !blocks.isEmpty {
            let amounts = blocks.compactMap { QwenProvider.number($0["amount_mUsd"]) }
            let balances = blocks.compactMap { QwenProvider.number($0["balance_mUsd"]) }
            if !amounts.isEmpty || !balances.isEmpty {
                let total = max(0, amounts.reduce(0, +) / 1_000_000)
                let remaining = max(0, balances.reduce(0, +) / 1_000_000)
                return (amounts.isEmpty ? remaining : total, remaining)
            }
        }
        guard let balance = QwenProvider.number(object["totalBalance_mUsd"]) else { return nil }
        let remaining = max(0, balance / 1_000_000)
        return (remaining, remaining)
    }

    /// `{"subscription":{…}}`, `{"subscription":null}` for no pass, or the
    /// subscription's fields at the top.
    static func subscriptionState(_ payload: Any?) -> [String: Any]? {
        guard let object = payload as? [String: Any] else { return nil }
        if let subscription = object["subscription"] as? [String: Any] { return subscription }
        if object["subscription"] is NSNull { return nil }
        let keys = ["currentPeriodUsageUsd", "currentPeriodBaseCreditsUsd", "currentPeriodBonusCreditsUsd", "tier"]
        return keys.contains { object[$0] != nil } ? object : nil
    }

    static func planName(_ subscription: [String: Any]) -> String {
        switch ProviderJSON.string(subscription["tier"]) {
        case "tier_19": "Kilo Pass Starter"
        case "tier_49": "Kilo Pass Pro"
        case "tier_199": "Kilo Pass Expert"
        case let tier?: tier
        case nil: "Kilo Pass"
        }
    }

    static func money(_ value: Double) -> String { "$" + String(format: "%.2f", max(0, value)) }
}
