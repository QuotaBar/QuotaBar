import Foundation

// MARK: - Cline (ClinePass)

/// ClinePass's 5-hour, weekly and monthly limits, from the endpoint the Cline
/// CLI and extension read. Endpoint and fields follow CodexBar's (MIT)
/// ClinePass plugin.
///
/// The sign-in Cline keeps on this Mac (`cline auth`, shared with the
/// extension under ~/.cline/data) comes first; a pasted Cline API key is the
/// fallback, and is tried as well when that sign-in is turned down.
public struct ClineProvider: QuotaProvider {
    public let id = ProviderID.cline

    static let usageURL = URL(string: "https://api.cline.bot/api/v1/users/me/plan/usage-limits")!

    /// What Cline saved: an OAuth session (sent as `workos:<token>`, the way
    /// Cline's own `getApiKey` sends it) or a key typed into Cline.
    struct LocalSignIn: Equatable {
        let token: String
        let isOAuth: Bool
    }

    static func settingsFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".cline/data/settings/providers.json")
    }

    static func localSignIn(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> LocalSignIn? {
        guard let data = try? Data(contentsOf: settingsFile(home: home)) else { return nil }
        return parseSignIn(data)
    }

    /// `providers.cline.settings`: the OAuth access token wins over a key kept
    /// in the same entry, as it does in Cline.
    static func parseSignIn(_ data: Data) -> LocalSignIn? {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let cline = (root["providers"] as? [String: Any])?["cline"] as? [String: Any],
              let settings = cline["settings"] as? [String: Any]
        else { return nil }
        let auth = settings["auth"] as? [String: Any]
        if let access = ProviderJSON.string(auth?["accessToken"]) {
            return LocalSignIn(token: access.hasPrefix("workos:") ? access : "workos:\(access)", isOAuth: true)
        }
        guard let key = ProviderJSON.string(settings["apiKey"]) ?? ProviderJSON.string(auth?["apiKey"]) else { return nil }
        return LocalSignIn(token: key, isOAuth: false)
    }

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || Self.localSignIn() != nil
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let pasted = config.credential(for: id)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ConfigStore.readsKeptKey(for: id), let local = Self.localSignIn() {
            do {
                return try await Self.fetch(token: local.token)
            } catch ProviderError.unauthorized {
                if let pasted, !pasted.isEmpty, pasted != local.token { return try await Self.fetch(token: pasted) }
                // Cline renews its OAuth session when it is used; QuotaBar
                // only reads it.
                throw ProviderError.sessionExpired(L10n.t(
                    "Cline's sign-in is no longer accepted. Use Cline once, or run `cline auth`, to renew it.",
                    "Cline 的登录已失效。请用一次 Cline 或运行 `cline auth` 续期。"))
            }
        }
        guard let pasted, !pasted.isEmpty else { throw ProviderError.notConfigured(hint: id.setupHint) }
        return try await Self.fetch(token: pasted)
    }

    static func fetch(token: String) async throws -> UsageSnapshot {
        let response = try await HTTP.get(usageURL, headers: [
            "Authorization": "Bearer \(token)", "Accept": "application/json",
        ]).requireOK()
        return try parse(response.data)
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        let pasted = config.credential(for: id) != nil
        if let local = Self.localSignIn() {
            return ProviderSourceInfo(
                summary: local.isOAuth
                    ? L10n.t("Cline sign-in on this Mac", "Cline 本机登录")
                    : L10n.t("API key saved in Cline", "Cline 里保存的 API Key"),
                note: pasted
                    ? L10n.t("The pasted API key is used only if Cline's sign-in is turned down.",
                             "粘贴的 API Key 只在 Cline 的登录被拒绝时使用。")
                    : nil)
        }
        return pasted ? ProviderSourceInfo(summary: L10n.t("Pasted API key", "粘贴的 API Key")) : nil
    }

    /// `{"success":true,"data":{"limits":[{"type":"five_hour","percentUsed":12.5,"resetsAt":"…"}]}}`.
    /// Types other than the three known windows are left out.
    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              (root["success"] as? Bool) == true,
              let limits = (root["data"] as? [String: Any])?["limits"] as? [[String: Any]]
        else { throw ProviderError.badResponse }
        let known: [(type: String, title: String, seconds: Int)] = [
            ("five_hour", L10n.t("5-hour window", "5 小时窗口"), 18_000),
            ("weekly", L10n.t("Weekly window", "周窗口"), 604_800),
            ("monthly", L10n.t("Monthly window", "月窗口"), 2_592_000),
        ]
        let windows = known.compactMap { entry -> UsageWindow? in
            guard let limit = limits.first(where: { ($0["type"] as? String) == entry.type }),
                  let used = QwenProvider.number(limit["percentUsed"]), used.isFinite
            else { return nil }
            return UsageWindow(
                title: entry.title,
                usedPercent: used,
                resetsAt: (limit["resetsAt"] as? String).flatMap(Dates.parseISO),
                windowSeconds: entry.seconds)
        }
        // Signed in, but nothing metered: no ClinePass on this account.
        guard !windows.isEmpty else {
            throw ProviderError.noPlan(L10n.t("This Cline account has no ClinePass.", "这个 Cline 账号没有订阅 ClinePass。"))
        }
        return UsageSnapshot(planName: "ClinePass", windows: windows)
    }
}
