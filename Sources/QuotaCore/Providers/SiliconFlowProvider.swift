import Foundation

// MARK: - SiliconFlow 硅基流动

/// SiliconFlow's prepaid balance.
///
/// One field takes either:
///
/// - an API key (`sk-…`): `GET /v1/user/info`, asked of the China host
///   (api.siliconflow.cn, CNY) first and the international one
///   (api.siliconflow.com, USD) when China turns it away. China retired that
///   endpoint on 2026-08-14 (HTTP 410 or code 20092), so a China key now
///   reads only through the console;
/// - a Cookie header from cloud.siliconflow.cn: the console's own wallet
///   read, the only way left to a China (CNY) balance (CodexBar's
///   siliconflow-web plugin).
public struct SiliconFlowProvider: QuotaProvider {
    public let id = ProviderID.siliconflow

    static let china = "https://api.siliconflow.cn"
    static let international = "https://api.siliconflow.com"
    static let console = "https://cloud.siliconflow.cn"

    public func isConfigured(config: ConfigStore) -> Bool { config.credential(for: id) != nil }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let raw = config.credential(for: id) else { throw ProviderError.notConfigured(hint: id.setupHint) }
        switch Self.credential(raw) {
        case let .apiKey(key): return try await Self.fetchAPI(key: key)
        case let .cookie(cookie): return try await Self.fetchConsole(cookie: cookie)
        }
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        guard let raw = config.credential(for: id) else { return nil }
        switch Self.credential(raw) {
        case .apiKey: return ProviderSourceInfo(summary: L10n.t("API key", "API Key"))
        case .cookie:
            return ProviderSourceInfo(
                summary: L10n.t("Console Cookie · China (cloud.siliconflow.cn)", "控制台 Cookie · 国内版（cloud.siliconflow.cn）"),
                consoleURL: URL(string: "\(Self.console)/me/expensebill"))
        }
    }

    enum Credential: Equatable {
        case apiKey(String)
        case cookie(String)
    }

    /// A Cookie header is `name=value` pairs; a key is one token.
    static func credential(_ raw: String) -> Credential {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("bearer ") { value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        if !value.hasPrefix("sk-"), let cookie = QwenProvider.normalizeCookie(value), cookie.contains("=") {
            return .cookie(cookie)
        }
        return .apiKey(value)
    }

    static let retiredHint = L10n.t(
        "SiliconFlow China no longer gives the balance to an API key. Paste the Cookie header from cloud.siliconflow.cn (signed in) in Settings.",
        "硅基流动国内版已不再通过 API Key 提供余额。请在设置里粘贴 cloud.siliconflow.cn 登录后的 Cookie 头。")

    // MARK: API key

    static func fetchAPI(key: String) async throws -> UsageSnapshot {
        let headers = ["Authorization": "Bearer \(key)", "Accept": "application/json"]
        var chinaRetired = false
        var failure: Error = ProviderError.unauthorized
        // A key belongs to one region; the other answers 401 for it.
        for (origin, currency) in [(china, "CNY"), (international, "USD")] {
            do {
                let response = try await HTTP.get(URL(string: "\(origin)/v1/user/info")!, headers: headers)
                if response.status == 410 { throw Refusal.retired }
                return try parse(response.requireOK().data, currency: currency)
            } catch Refusal.retired {
                if origin == china { chinaRetired = true }
                failure = ProviderError.unavailable(retiredHint)
            } catch ProviderError.unauthorized {
                failure = ProviderError.unauthorized
            }
        }
        // The China key was recognised, just no longer answered: say what works.
        if chinaRetired { throw ProviderError.notConfigured(hint: retiredHint) }
        throw failure
    }

    enum Refusal: Error { case retired }

    /// `{"code":20000,"message":"OK","status":true,"data":{"balance":"0.88",
    /// "chargeBalance":"88.00","totalBalance":"88.88","status":"normal"}}`.
    /// `totalBalance` is the balance, `chargeBalance` what was topped up and
    /// `balance` the gifted part. A negative total is kept: an account can
    /// be overdue. There is no limit, so no percentage.
    public static func parse(_ data: Data, currency: String) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        switch QwenProvider.number(root["code"]) {
        case 20092: throw Refusal.retired
        case 30014: throw ProviderError.unauthorized
        case 20000: break
        default: throw ProviderError.badResponse
        }
        guard let info = root["data"] as? [String: Any], let total = QwenProvider.number(info["totalBalance"]), total.isFinite
        else { throw ProviderError.badResponse }
        let gift = QwenProvider.number(info["balance"]) ?? 0
        let balance = AccountBalance(
            currency: currency, total: total,
            paid: QwenProvider.number(info["chargeBalance"]),
            granted: gift > 0 ? gift : nil)
        var windows = DeepSeekProvider.balanceWindows([balance], canCallAPI: nil)
        if let status = ProviderJSON.string(info["status"]), status != "normal", !windows.isEmpty {
            windows[0].detail = (windows[0].detail ?? "") + L10n.t(" · account \(status)", " · 账号状态 \(status)")
        }
        return UsageSnapshot(
            planName: L10n.t("Pay as you go", "按量付费"),
            windows: windows,
            balance: BalanceSheet(balances: [balance], representedWindowIDs: windows.map(\.id)))
    }

    // MARK: China console

    /// The billing page names the account's subject only in its
    /// `x-subject-id` response header; the wallet read wants it back.
    static func fetchConsole(cookie: String) async throws -> UsageSnapshot {
        let page = "\(console)/me/expensebill"
        let subject = try await subjectID(page: URL(string: page)!, cookie: cookie)
        let response = try await HTTP.get(URL(string: "\(console)/walletd-server/api/v1/subject/profile/peek")!, headers: [
            "Cookie": cookie, "Accept": "application/json", "Referer": page, "x-subject-id": subject,
            "User-Agent": QwenProvider.browserAgent,
        ])
        // A signed-out session is sent to account.siliconflow.cn/login.
        if let host = response.url?.host, host != "cloud.siliconflow.cn" { throw ProviderError.unauthorized }
        return try parseConsole(response.requireOK().data)
    }

    /// `HTTPResponse` keeps no headers, so this one request is made here —
    /// without following redirects, so the Cookie never reaches the sign-in
    /// host and a redirect there reads as signed out.
    static func subjectID(page: URL, cookie: String) async throws -> String {
        var request = URLRequest(url: page)
        request.timeoutInterval = 20
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue(QwenProvider.browserAgent, forHTTPHeaderField: "User-Agent")
        let http: HTTPURLResponse
        do {
            let (_, response) = try await URLSession.shared.data(for: request, delegate: NoRedirect())
            guard let response = response as? HTTPURLResponse else { throw ProviderError.badResponse }
            http = response
        } catch let error as ProviderError {
            throw error
        } catch {
            throw ProviderError.network(error.localizedDescription)
        }
        if (300..<400).contains(http.statusCode) { throw ProviderError.unauthorized }
        _ = try HTTPResponse(status: http.statusCode, data: Data()).requireOK()
        guard let subject = validSubject(http.value(forHTTPHeaderField: "x-subject-id")) else { throw ProviderError.unauthorized }
        return subject
    }

    static func validSubject(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), (1...128).contains(raw.count),
              raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        return raw
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// `{"code":20000,"data":{"financialInfo":{"balance":"12345000000000",…}}}` —
    /// whole numbers of 10⁻¹² yuan, as strings. Only `balance` is shown:
    /// `available`, `recharged` and `used` are not what the console leads with.
    public static func parseConsole(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any], QwenProvider.number(root["code"]) == 20000,
              let financial = (root["data"] as? [String: Any])?["financialInfo"] as? [String: Any],
              let total = picoYuan(financial["balance"])
        else { throw ProviderError.badResponse }
        let balance = AccountBalance(currency: "CNY", total: total)
        let windows = DeepSeekProvider.balanceWindows([balance], canCallAPI: nil)
        return UsageSnapshot(
            planName: L10n.t("Pay as you go", "按量付费"),
            windows: windows,
            balance: BalanceSheet(balances: [balance], representedWindowIDs: windows.map(\.id)))
    }

    /// Splits the digits rather than dividing a number too long for a Double.
    static func picoYuan(_ value: Any?) -> Double? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        let negative = text.hasPrefix("-")
        let digits = negative ? String(text.dropFirst()) : text
        guard (1...30).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let padded = String(repeating: "0", count: max(0, 13 - digits.count)) + digits
        guard let amount = Double("\(negative ? "-" : "")\(padded.dropLast(12)).\(padded.suffix(12))") else { return nil }
        return amount
    }
}
