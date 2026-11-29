import Foundation
import Security

// MARK: - Zed

/// Zed's edit predictions and, from the billing page, token spend. Endpoints
/// and fields follow CodexBar's (MIT) Zed provider.
///
/// The Zed editor's own sign-in comes first: it keeps the user id and access
/// token as an internet password for https://zed.dev in the login keychain,
/// and `cloud.zed.dev/client/users/me` takes them as `<id> <token>`. That item
/// trusts Zed alone, so macOS asks once before QuotaBar may read it — never
/// from a background read; `authorize()` is the one read that may ask. A
/// pasted zed.dev Cookie is the fallback and reads the billing page instead,
/// which also has the month's token spend.
public struct ZedProvider: QuotaProvider {
    public let id = ProviderID.zed

    static let keychainServer = "https://zed.dev"
    static let editorURL = URL(string: "https://cloud.zed.dev/client/users/me")!
    static let billingURL = URL(string: "https://cloud.zed.dev/frontend/billing/usage")!

    struct EditorSignIn: Equatable {
        let userID: String
        let token: String
        var authorization: String { "\(userID) \(token)" }
    }

    public enum SignInState: Sendable, Equatable { case missing, needsAuthorization, available }

    // MARK: Keychain

    /// Whether the item is there, from its attributes alone: those are not
    /// guarded by the item's access list, so this never asks.
    static func hasKeychainItem() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrServer as String: keychainServer,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = LocalCredentials.KeychainUI.withoutPrompts { SecItemCopyMatching(query as CFDictionary, &result) }
        return status == errSecSuccess || status == errSecInteractionNotAllowed || status == errSecAuthFailed
    }

    static func lookup(interactive: Bool) -> (state: SignInState, signIn: EditorSignIn?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrServer as String: keychainServer,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status: OSStatus = interactive
            ? LocalCredentials.KeychainUI.withPrompts { SecItemCopyMatching(query as CFDictionary, &result) }
            : LocalCredentials.KeychainUI.withoutPrompts { SecItemCopyMatching(query as CFDictionary, &result) }
        switch status {
        case errSecSuccess:
            let item = result as? [String: Any]
            guard let signIn = signIn(account: item?[kSecAttrAccount as String] as? String, password: item?[kSecValueData as String] as? Data)
            else { return (.missing, nil) }
            return (.available, signIn)
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            return (.needsAuthorization, nil)
        default:
            return (.missing, nil)
        }
    }

    /// The account is Zed's numeric user id, the password its access token.
    static func signIn(account: String?, password: Data?) -> EditorSignIn? {
        guard let account = account?.trimmingCharacters(in: .whitespacesAndNewlines), !account.isEmpty,
              let password, let token = String(data: password, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else { return nil }
        return EditorSignIn(userID: account, token: token)
    }

    /// Never asks. For Settings: whether the Allow button is needed.
    public static func signInState() -> SignInState {
        hasKeychainItem() ? lookup(interactive: false).state : .missing
    }

    /// The one read that may show the keychain dialog, from a button.
    @discardableResult
    public static func authorize() -> Bool {
        lookup(interactive: true).state == .available
    }

    public static func authorizeAsync() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: authorize()) }
        }
    }

    public static var authorizationHint: String {
        L10n.t(
            "Zed keeps its sign-in in the keychain, and macOS asks before another app may read it. Press “Allow keychain access” and choose Always Allow in the dialog.",
            "Zed 把登录保存在钥匙串里，macOS 会在其他应用读取前询问一次。点「授权钥匙串访问」，在弹窗里选「始终允许」。")
    }

    // MARK: Provider

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || Self.hasKeychainItem()
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let lookup: (state: SignInState, signIn: EditorSignIn?) = !ConfigStore.readsKeptKey(for: id) && Self.hasKeychainItem()
            ? Self.lookup(interactive: false) : (.missing, nil)
        if let signIn = lookup.signIn {
            do {
                let response = try await HTTP.get(Self.editorURL, headers: [
                    "Authorization": signIn.authorization, "Accept": "application/json",
                ]).requireOK()
                return try Self.parse(response.data)
            } catch ProviderError.unauthorized where config.credential(for: id) == nil {
                throw ProviderError.sessionExpired(L10n.t(
                    "Zed's sign-in is no longer accepted. Open Zed and sign in again.",
                    "Zed 的登录已失效。请打开 Zed 重新登录。"))
            } catch ProviderError.unauthorized {
                // Fall through to the pasted Cookie.
            }
        }
        if let raw = config.credential(for: id) {
            let cookie = try QwenProvider.cookieHeader(raw, for: id)
            let response = try await HTTP.get(Self.billingURL, headers: ["Cookie": cookie, "Accept": "application/json"]).requireOK()
            return try Self.parseBilling(response.data)
        }
        if lookup.state == .needsAuthorization { throw ProviderError.needsAuthorization(hint: Self.authorizationHint) }
        throw ProviderError.notConfigured(hint: id.setupHint)
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        let pasted = config.credential(for: id) != nil
        if Self.hasKeychainItem() {
            return ProviderSourceInfo(
                summary: L10n.t("Zed editor sign-in on this Mac", "Zed 编辑器本机登录"),
                note: pasted
                    ? L10n.t("The pasted Cookie is used only if Zed's sign-in cannot be read or is turned down.",
                             "粘贴的 Cookie 只在读不到 Zed 的登录或登录被拒绝时使用。")
                    : nil)
        }
        return pasted ? ProviderSourceInfo(summary: L10n.t("Pasted Cookie", "粘贴的 Cookie")) : nil
    }

    // MARK: Parsing

    /// `users/me`: `plan.plan_v3` ("zed_pro"), `plan.usage.edit_predictions`
    /// with `limit` a number, `{"limited":n}` or "unlimited", and the
    /// subscription period the count resets with.
    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let plan = root["plan"] as? [String: Any],
              let predictions = (plan["usage"] as? [String: Any])?["edit_predictions"] as? [String: Any]
        else { throw ProviderError.badResponse }
        let period = plan["subscription_period"] as? [String: Any]
        let periodEnd = (period?["ended_at"] as? String).flatMap(Dates.parseISO)
        var windows = [try predictionsWindow(predictions, unlimitedWhenNull: false, resetsAt: periodEnd)]
        if (plan["has_overdue_invoices"] as? Bool) == true {
            windows.append(UsageWindow(
                title: L10n.t("Billing", "账单"),
                detail: L10n.t("Overdue invoices", "有逾期账单"),
                note: L10n.t("Zed has paused paid features until the overdue invoice is paid.",
                             "付清逾期账单前，Zed 会暂停付费功能。")))
        }
        let user = root["user"] as? [String: Any]
        return UsageSnapshot(
            planName: (plan["plan_v3"] as? String).map(planName),
            account: ProviderJSON.string(user?["github_login"]),
            windows: windows)
    }

    /// The billing page: `plan` as a string, `current_usage.edit_predictions`
    /// (a null limit is unlimited here) and `token_spend` in cents.
    public static func parseBilling(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let usage = root["current_usage"] as? [String: Any],
              let predictions = usage["edit_predictions"] as? [String: Any]
        else { throw ProviderError.badResponse }
        var windows = [try predictionsWindow(predictions, unlimitedWhenNull: true, resetsAt: nil)]
        if let spend = usage["token_spend"] as? [String: Any], let spentCents = QwenProvider.number(spend["spend_in_cents"]) {
            let spent = max(0, spentCents / 100)
            let cap = QwenProvider.number(spend["limit_in_cents"]).map { max(0, $0 / 100) }
            windows.append(UsageWindow(
                title: L10n.t("Token spend", "Token 花费"),
                usedPercent: cap.flatMap { ProviderJSON.percent(used: spent, total: $0) },
                detail: cap.map { L10n.t("$\(String(format: "%.2f", spent)) of $\(String(format: "%.2f", $0))",
                                         "$\(String(format: "%.2f", spent)) / $\(String(format: "%.2f", $0))") }
                    ?? L10n.t("$\(String(format: "%.2f", spent)) spent", "已花费 $\(String(format: "%.2f", spent))")))
        }
        return UsageSnapshot(planName: (root["plan"] as? String).map(planName), windows: windows)
    }

    static func predictionsWindow(_ predictions: [String: Any], unlimitedWhenNull: Bool, resetsAt: Date?) throws -> UsageWindow {
        let title = L10n.t("Edit predictions", "编辑预测")
        guard let used = QwenProvider.number(predictions["used"]), used >= 0 else { throw ProviderError.badResponse }
        let raw = predictions["limit"]
        let isUnlimited = (raw as? String) == "unlimited" || (unlimitedWhenNull && (raw == nil || raw is NSNull))
        if isUnlimited {
            return UsageWindow(title: title, detail: L10n.t("Unlimited on this plan", "此套餐不限量"), resetsAt: resetsAt)
        }
        guard let limit = QwenProvider.number((raw as? [String: Any])?["limited"] ?? raw), limit >= 0 else { throw ProviderError.badResponse }
        return UsageWindow(
            title: title,
            usedPercent: limit > 0 ? ProviderJSON.percent(used: used, total: limit) : 100,
            detail: L10n.t("\(Int(min(used, limit))) / \(Int(limit)) predictions", "\(Int(min(used, limit))) / \(Int(limit)) 次预测"),
            resetsAt: resetsAt)
    }

    /// "zed_pro_trial" → "Zed Pro Trial".
    static func planName(_ raw: String) -> String {
        raw.split(whereSeparator: { $0 == "_" || $0 == " " })
            .map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
            .joined(separator: " ")
    }
}
