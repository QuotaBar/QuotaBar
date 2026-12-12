import Foundation
import QuotaModel

// MARK: - The Gemini app

/// The Gemini app's own limits, the 5-hour and the weekly one shown at
/// gemini.google.com/usage. Google counts them apart from Antigravity's, and
/// they may belong to another account, so they are a card of their own.
///
/// Read with a browser's Google sign-in, or a Cookie header pasted in
/// Settings, through the request the usage page itself makes (undocumented;
/// its shape follows steipete/CodexBar's, MIT). A Google sign-in opens far
/// more than Gemini, so: for a card that is off QuotaBar only looks whether a
/// sign-in is there, never at it, and first launch never turns the card on; the cookies go to gemini.google.com alone, with
/// redirects not followed; and they are held for the one request.
public struct GeminiAppProvider: QuotaProvider {
    public let id = ProviderID.geminiApp
    /// Tests answer in its place. Never one that follows redirects.
    var send: HTTPSend = { method, url, headers, body, timeout in
        try await HTTP.send(method, url, headers: headers, body: body, timeout: timeout, followRedirects: false)
    }

    public init() {}

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || !ClaudeWebSession.sources(.gemini).isEmpty
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        if config.credential(for: id) != nil {
            return ProviderSourceInfo(summary: L10n.t("Cookie in Settings", "设置里的 Cookie"))
        }
        let names = ClaudeWebSession.detectedNames(.gemini)
        guard !names.isEmpty else { return nil }
        return ProviderSourceInfo(summary: L10n.t(
            "Google sign-in · \(names.joined(separator: ", "))",
            "Google 登录 · \(names.joined(separator: "、"))"))
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        if let pasted = config.credential(for: id) {
            guard let session = Self.session(pasted: pasted) else {
                throw ProviderError.notConfigured(hint: id.credentialHint ?? id.setupHint)
            }
            var snapshot = try await read(session)
            snapshot.source = "Cookie"
            return snapshot
        }
        // A kept key that is not a sign-in must not read as the browser's.
        if ConfigStore.readsKeptKey(for: id) { throw ProviderError.notConfigured(hint: id.credentialHint ?? id.setupHint) }
        var refused = false, rejected = false
        for source in ClaudeWebSession.sources(.gemini) {
            switch ClaudeWebSession.read(source, interactive: false, site: .gemini) {
            case .refused: refused = true
            case .missing: continue
            case let .session(session):
                do {
                    var snapshot = try await read(session)
                    snapshot.source = source.name
                    return snapshot
                } catch ProviderError.sessionExpired {
                    // An old sign-in in one browser; another may be current.
                    // Anything else is Google's answer, and asking again with
                    // the next browser would not change it.
                    rejected = true
                }
            }
        }
        if refused { throw ProviderError.needsAuthorization(hint: ClaudeWebSession.authorizationHint) }
        if rejected { throw ProviderError.sessionExpired(Self.expiredHint) }
        throw ProviderError.notConfigured(hint: id.setupHint)
    }

    public static func needsAuthorization() -> Bool { ClaudeWebSession.needsAuthorization(.gemini) }

    /// The keychain dialog for the browser's cookie key. A button's, only.
    public static func authorizeAsync() async -> Bool {
        await Task.detached(priority: .userInitiated) { ClaudeWebSession.authorize(.gemini) }.value
    }

    static var expiredHint: String {
        L10n.t(
            "The Google sign-in was not accepted. Open gemini.google.com/usage in the browser and sign in again.",
            "Google 登录没有被接受。在浏览器里打开 gemini.google.com/usage 并重新登录。")
    }

    /// A pasted `Cookie:` header or its value, cut down to the sign-in.
    static func session(pasted: String) -> ClaudeWebSession.Session? {
        var text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("cookie:") { text = String(text.dropFirst(7)) }
        var cookies: [String: String] = [:]
        for pair in text.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == 2, ClaudeWebSession.Site.gemini.wanted.contains(parts[0]) { cookies[parts[0]] = parts[1] }
        }
        guard cookies[ClaudeWebSession.Site.gemini.sessionCookie]?.isEmpty == false else { return nil }
        return ClaudeWebSession.Session(cookies: cookies, names: ClaudeWebSession.Site.gemini.wanted)
    }

    // MARK: Asking

    /// `UsagePageQuery`, as the usage page's own script names it.
    static let signature = "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg="
    static let variables = #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]},"includeUsageLimits":true}"#

    /// A browser can be signed in to several Google accounts at once; the
    /// first may have no Gemini limits of its own (a Workspace one).
    static let accounts = ["", "/u/1", "/u/2", "/u/3"]

    static func url(account: String) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return URL(string: "https://gemini.google.com\(account)/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
            + "?query_signature=\(encoded(signature))&variables=\(encoded(variables))")!
    }

    func read(_ session: ClaudeWebSession.Session) async throws -> UsageSnapshot {
        let headers = [
            "Cookie": session.header, "User-Agent": QwenProvider.browserAgent,
            "Accept": "application/json", "Referer": "https://gemini.google.com/usage",
        ]
        for account in Self.accounts {
            let response = try await send("GET", Self.url(account: account), headers, nil, 20)
            if let snapshot = try Self.parse(response) { return snapshot }
        }
        throw ProviderError.sessionExpired(Self.expiredHint)
    }

    // MARK: Reading the answer

    /// The limits; nil when this account may not see any, which is also what
    /// Google says to a sign-in that is over.
    static func parse(_ response: HTTPResponse) throws -> UsageSnapshot? {
        if (300...399).contains(response.status) {
            let target = response.header("Location").flatMap { URL(string: $0) }
            if target?.path.hasPrefix("/sorry") == true {
                throw ProviderError.unavailable(L10n.t(
                    "Google wants to check the browser first. Open gemini.google.com/usage, finish the check, then refresh.",
                    "Google 要求先验证浏览器。打开 gemini.google.com/usage 完成验证，再刷新。"))
            }
            if target?.host == "accounts.google.com" { throw ProviderError.sessionExpired(expiredHint) }
            throw ProviderError.http(response.status)
        }
        if response.status == 401 || response.status == 403 { throw ProviderError.sessionExpired(expiredHint) }
        return try parse(try response.requireOK().data)
    }

    static func parse(_ data: Data) throws -> UsageSnapshot? {
        var text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // A page in place of the data is the sign-in page.
        if text.hasPrefix("<") { throw ProviderError.sessionExpired(expiredHint) }
        if text.hasPrefix(")]}'") { text = String(text.dropFirst(4)) }
        guard let chunks = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]] else {
            throw ProviderError.badResponse
        }
        // The answer comes in chunks, and any of them may carry the limits.
        for chunk in chunks {
            guard let viewer = (chunk["data"] as? [String: Any])?["viewer"] as? [String: Any] else { continue }
            let gate = "if_can_see_usage_limits"
            let places: [(holder: [String: Any]?, path: [String])] = [
                (viewer[gate] as? [String: Any], ["viewer", gate]), (viewer, ["viewer"]),
            ]
            for place in places {
                guard let usage = (place.holder?["rpcs"] as? [String: Any])?["getUsageInfo"] else { continue }
                if let usage = usage as? [String: Any] { return try snapshot(usage) }
                guard isDenied(chunk, where: { $0 == place.path + ["rpcs", "getUsageInfo"] }) else { throw ProviderError.badResponse }
                return nil
            }
            if viewer[gate] is NSNull, isDenied(chunk, where: { $0.starts(with: ["viewer", gate]) }) { return nil }
        }
        // `viewer: null` is nobody signed in; anything else is a new shape.
        if chunks.contains(where: { ($0["data"] as? [String: Any])?["viewer"] is NSNull }) {
            throw ProviderError.sessionExpired(expiredHint)
        }
        throw ProviderError.badResponse
    }

    /// There are errors where `matches` says, and each is gRPC 7 (no
    /// permission) or 16 (not signed in). Errors elsewhere in the page's
    /// request say nothing about the limits.
    private static func isDenied(_ chunk: [String: Any], where matches: ([String]) -> Bool) -> Bool {
        let errors = (chunk["errors"] as? [[String: Any]] ?? []).filter { error in
            matches((error["path"] as? [Any] ?? []).map { $0 as? String ?? "" })
        }
        return !errors.isEmpty && errors.allSatisfy { error in
            let status = (error["extensions"] as? [String: Any])?["status"] as? [String: Any]
            return [7, 16].contains(status?["code"] as? Int)
        }
    }

    private static func snapshot(_ usage: [String: Any]) throws -> UsageSnapshot {
        guard let pools = usage["pools"] as? [[String: Any]] else { throw ProviderError.badResponse }
        let windows = [("GXU_FIVE_HOURLY", 18_000), ("GXU_WEEKLY", 604_800)].compactMap { type, seconds -> UsageWindow? in
            guard let pool = pools.first(where: { $0["poolType"] as? String == type }),
                  let used = (pool["percentageUsed"] as? NSNumber)?.doubleValue, used.isFinite, used >= 0
            else { return nil }
            return UsageWindow(
                title: WindowTitle.forSeconds(seconds),
                usedPercent: min(used * 100, 100),
                resetsAt: LocalCredentials.parseFlexibleISO((pool["gxu"] as? [String: Any])?["windowRefreshesAt"] as? String),
                windowSeconds: seconds)
        }
        guard !windows.isEmpty else {
            throw ProviderError.usageUnavailable(L10n.t(
                "This Google account reports no Gemini limits.", "这个 Google 账号没有返回 Gemini 额度。"))
        }
        // The other tiers' names are not known, so they are not guessed at.
        return UsageSnapshot(planName: usage["subscriptionTier"] as? String == "TIER1" ? "Pro" : nil, windows: windows)
    }
}
