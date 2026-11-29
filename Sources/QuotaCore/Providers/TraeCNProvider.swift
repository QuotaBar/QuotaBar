import Foundation

// MARK: - Trae CN

/// Trae CN's (trae.cn, ByteDance's China edition of the Trae IDE) credits.
///
/// Read with the Trae CN app's own sign-in when it is on this Mac — the
/// `iCubeAuthInfo` entry the IDE keeps in its VS Code storage carries a
/// Cloud-IDE JWT, which the entitlement endpoint takes as it is, so Trae CN
/// need not be open. A pasted trae.cn Cookie is the fallback: it is traded
/// for a short-lived token first (`GetUserToken`), as the dashboard does
/// (CodexBar's TraeCN plugin). The token is never kept.
public struct TraeCNProvider: QuotaProvider {
    public let id = ProviderID.trae

    static let api = "https://api.trae.cn"
    static let site = "https://www.trae.cn"

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || Self.appSignIn() != nil
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        // The app's sign-in renews itself while Trae CN is used, so it comes
        // first; a stale pasted Cookie must not shadow it.
        var appFailure: Error?
        if !ConfigStore.readsKeptKey(for: id), let signIn = Self.appSignIn() {
            do {
                return try await Self.entitlements(token: signIn.token, api: signIn.api, account: signIn.account)
            } catch ProviderError.unauthorized {
                appFailure = ProviderError.sessionExpired(L10n.t(
                    "Trae CN's sign-in is no longer accepted. Open Trae CN once so it renews, or sign in again.",
                    "Trae 国内版的登录已失效。请打开一次 Trae 国内版让它续期，或重新登录。"))
            }
        }
        if let raw = config.credential(for: id) {
            return try await Self.fetchWeb(cookie: QwenProvider.cookieHeader(raw, for: id))
        }
        throw appFailure ?? ProviderError.notConfigured(hint: id.setupHint)
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        let pasted = config.credential(for: id) != nil
        if Self.appSignIn() != nil {
            return ProviderSourceInfo(
                summary: L10n.t("Trae CN app sign-in on this Mac", "Trae 国内版应用本机登录"),
                note: pasted
                    ? L10n.t("A pasted Cookie is saved but is used only if the app's sign-in is turned down.",
                             "已保存粘贴的 Cookie，只在应用登录失效时才用。")
                    : nil)
        }
        return pasted ? ProviderSourceInfo(summary: L10n.t("Pasted Cookie", "粘贴的 Cookie")) : nil
    }

    // MARK: The app's own sign-in

    struct AppSignIn: Equatable {
        var token: String
        /// The API host the sign-in belongs to, when it is a trae.cn one.
        var api: String
        var account: String?
    }

    static let authKey = "iCubeAuthInfo://icube.cloudide"

    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Trae CN/User/globalStorage")
    }

    /// The sign-in from `storage.json`, else from `state.vscdb` — Trae
    /// versions have kept it in either. Files only: no keychain, no prompt.
    static func appSignIn() -> AppSignIn? {
        let storage = supportDirectory.appendingPathComponent("storage.json")
        if let data = try? Data(contentsOf: storage), let root = ProviderJSON.object(data) as? [String: Any],
           let signIn = appSignIn(authInfo: root[authKey]) {
            return signIn
        }
        let database = supportDirectory.appendingPathComponent("state.vscdb").path
        let rows = SQLiteRead.rows(inFile: database, query: "SELECT value FROM ItemTable WHERE key = '\(authKey)' LIMIT 1;")
        return appSignIn(authInfo: rows.first?.first ?? nil)
    }

    /// The auth entry, stored as a JSON string (or, read back, an object):
    /// `{"token":"…","refreshToken":"…","expiredAt":"…","host":"https://api.trae.cn",
    /// "account":{"username":"…","email":"…"}}`. One that has run out is
    /// left for Trae CN to renew rather than sent.
    static func appSignIn(authInfo value: Any?, now: Date = .now) -> AppSignIn? {
        var info = value as? [String: Any]
        if info == nil, let text = value as? String {
            info = ProviderJSON.object(Data(text.utf8)) as? [String: Any]
        }
        guard let info, let token = ProviderJSON.string(info["token"] ?? info["accessToken"]) else { return nil }
        if let expiry = QwenProvider.date(info["expiredAt"] ?? info["expireAt"]), expiry < now { return nil }
        let account = info["account"] as? [String: Any]
        let name = ProviderJSON.string(account?["email"]) ?? ProviderJSON.string(account?["username"])
            ?? ProviderJSON.string(info["email"]) ?? ProviderJSON.string(info["nickName"])
        return AppSignIn(token: token, api: apiHost(ProviderJSON.string(info["host"])), account: name)
    }

    /// The token goes only to a trae.cn API host; anything else (an
    /// international sign-in's host, a missing one) means the default.
    static func apiHost(_ raw: String?) -> String {
        guard let raw, let url = URL(string: raw), url.scheme == "https", let host = url.host?.lowercased(),
              host == "trae.cn" || host.hasSuffix(".trae.cn")
        else { return api }
        return "https://\(host)"
    }

    // MARK: Requests

    static func entitlements(token: String, api: String = api, cookie: String? = nil, account: String? = nil) async throws -> UsageSnapshot {
        var headers = [
            "Authorization": "Cloud-IDE-JWT \(token)", "Accept": "application/json",
            "Origin": site, "Referer": "\(site)/",
        ]
        if let cookie { headers["Cookie"] = cookie }
        let response = try await HTTP.post(
            URL(string: "\(api)/trae/api/v2/pay/user_current_entitlement_list")!,
            headers: headers,
            jsonBody: #"{"require_usage":true,"full_data":true}"#).requireOK()
        return try parse(response.data, account: account)
    }

    /// The dashboard's own exchange: the Cookie buys a token for this one
    /// read, sent only back to api.trae.cn.
    static func fetchWeb(cookie: String) async throws -> UsageSnapshot {
        let headers = ["Cookie": cookie, "Origin": site, "Referer": "\(site)/", "Accept": "application/json",
                       "User-Agent": QwenProvider.browserAgent]
        let response = try await HTTP.post(URL(string: "\(api)/cloudide/api/v3/common/GetUserToken")!, headers: headers).requireOK()
        guard let token = token(response.data) else { throw ProviderError.badResponse }
        return try await entitlements(token: token, cookie: cookie)
    }

    /// `{"Result":{"Token":"…"}}`.
    static func token(_ data: Data) -> String? {
        let result = (ProviderJSON.object(data) as? [String: Any])?["Result"] as? [String: Any]
        return ProviderJSON.string(result?["Token"])
    }

    // MARK: Parsing

    /// `{"is_credits_billing":true,"usage_summary":{"total_amount":10000,"consumed_amount":2000},
    /// "user_entitlement_pack_list":[{"group_type":0,"status":1,"display_desc":"Pro",…}]}`.
    ///
    /// The summary is every credit pack together. Packs expire on their own
    /// dates, so there is no single reset to show, and none is invented.
    /// `code: 1001` is a signed-out session.
    public static func parse(_ data: Data, account: String? = nil) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        if QwenProvider.number(root["code"]) == 1001 { throw ProviderError.unauthorized }
        guard (root["is_credits_billing"] as? Bool) == true else {
            throw ProviderError.usageUnavailable(L10n.t(
                "Signed in, but this Trae CN account is not billed in credits, so there are none to read.",
                "已登录，但这个 Trae 国内版账号不按额度计费，没有可读的额度。"))
        }
        guard let summary = root["usage_summary"] as? [String: Any],
              let total = QwenProvider.number(summary["total_amount"]), total >= 0, total.isFinite,
              let used = QwenProvider.number(summary["consumed_amount"]), used >= 0, used.isFinite
        else { throw ProviderError.badResponse }

        let remaining = max(0, total - used)
        // Whole numbers stay whole; a fractional one puts all three at two places.
        let fractional = [used, total, remaining].contains { $0.rounded() != $0 }
        func credits(_ value: Double) -> String { String(format: fractional ? "%.2f" : "%.0f", value) }

        // The membership pack (group 0, active) names the plan.
        let packs = root["user_entitlement_pack_list"] as? [[String: Any]] ?? []
        let membership = packs.first { pack in
            QwenProvider.number(pack["group_type"]) == 0 && (pack["status"] == nil || QwenProvider.number(pack["status"]) == 1)
        }
        let plan = ProviderJSON.string(membership?["display_desc"])

        return UsageSnapshot(
            planName: plan,
            account: account,
            windows: [UsageWindow(
                title: L10n.t("Credits", "额度"),
                usedPercent: ProviderJSON.percent(used: used, total: total),
                detail: L10n.t("\(credits(used)) / \(credits(total)) credits · \(credits(remaining)) left",
                               "\(credits(used)) / \(credits(total)) 点 · 剩余 \(credits(remaining))"))])
    }
}
