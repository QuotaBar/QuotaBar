import Foundation

// MARK: - Providers added in 0.5
//
// Endpoints and fields follow CodexBar's (MIT) working implementations of the
// same services. Only Copilot could be exercised against a live account while
// these were written; the rest are marked experimental in Settings until an
// owner's account confirms them.

// MARK: - Shared helpers

/// Regular-expression groups out of a CLI's output or a page: each group's
/// text, trimmed, "" for a group that took no part.
enum TextMatch {
    static func first(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return groups(match, in: text)
    }

    static func all(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { groups($0, in: text) }
    }

    private static func groups(_ match: NSTextCheckingResult, in text: String) -> [String] {
        (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) } ?? ""
        }
    }
}

enum ProviderJSON {
    static func object(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data)
    }

    /// A finite number, from a JSON number or a numeric string. Not a JSON
    /// true or false — those are NSNumbers too — and not "inf" or "nan",
    /// which `Int(_:)` would trap on further down.
    static func number(_ value: Any?) -> Double? {
        let parsed: Double?
        switch value {
        case let number as NSNumber:
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            parsed = number.doubleValue
        case let string as String: parsed = Double(string.trimmingCharacters(in: .whitespaces))
        default: parsed = nil
        }
        return parsed.flatMap { $0.isFinite ? $0 : nil }
    }

    /// A whole JSON number — not a string, a boolean or a fraction.
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) < 1e15 else { return nil }
        return Int(double)
    }


    static func string(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    /// The first value under any of `keys`, searched depth-first.
    static func first(_ keys: [String], in value: Any) -> Any? {
        if let dictionary = value as? [String: Any] {
            for key in keys { if let hit = dictionary[key], !(hit is NSNull) { return hit } }
            for child in dictionary.values { if let hit = first(keys, in: child) { return hit } }
        } else if let array = value as? [Any] {
            for child in array { if let hit = first(keys, in: child) { return hit } }
        }
        return nil
    }

    static func percent(used: Double, total: Double) -> Double? {
        guard total > 0 else { return nil }
        return min(max(used / total * 100, 0), 100)
    }
}

/// Runs a command-line tool the owner already has signed in, and returns its
/// standard output. Looks where Homebrew, npm, cargo and the tools' own
/// installers put binaries; a GUI app does not inherit the shell's PATH.
enum ToolRunner {
    static let searchPaths: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "\(home)/.local/bin", "\(home)/bin",
                "\(home)/.cargo/bin", "\(home)/go/bin", "\(home)/.npm-global/bin", "\(home)/.volta/bin",
                "\(home)/.arkcli/bin", "\(home)/.bun/bin"]
    }()

    static func locate(_ name: String) -> String? {
        let fm = FileManager.default
        return searchPaths.map { "\($0)/\(name)" }.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Launched from the Dock or Finder, QuotaBar has no proxy variables in
    /// its environment even when the Mac reaches the internet only through a
    /// proxy, and a CLI asked for a quota then sits out its whole timeout
    /// (codex-island #140, for agy). A proxy already in the environment is
    /// left alone; otherwise the one set in QuotaBar, else the fixed one
    /// macOS is configured with, is handed over as `HTTPS_PROXY`.
    static func proxyEnvironment(
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        configured: ProxySpec? = HTTP.configuredProxy,
        system: () -> String? = SystemProxy.https) -> [String: String]
    {
        let present = ["HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"]
            .contains { !(inherited[$0] ?? "").isEmpty }
        guard !present, let proxy = configured?.url ?? system() else { return [:] }
        return ["HTTPS_PROXY": proxy, "https_proxy": proxy]
    }

    static func run(
        _ path: String, _ arguments: [String], timeout: TimeInterval = 20, in directory: URL? = nil,
        environment overrides: [String: String] = [:],
        errorsTo errors: FileHandle = .nullDevice) -> (status: Int32, output: Data)?
    {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (searchPaths + [environment["PATH"] ?? ""]).joined(separator: ":")
        environment["NO_COLOR"] = "1"
        environment.merge(proxyEnvironment(inherited: environment)) { current, _ in current }
        environment.merge(overrides) { _, override in override }
        process.environment = environment
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchTime.now() + timeout
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        let reader = DispatchQueue(label: "bar.quota.tool")
        var output = Data()
        let readDone = DispatchSemaphore(value: 0)
        reader.async {
            output = stdout.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }
        if done.wait(timeout: deadline) == .timedOut {
            process.terminate()
            return nil
        }
        _ = readDone.wait(timeout: .now() + 2)
        return (process.terminationStatus, output)
    }
}

// MARK: - 阿里云百炼

/// The Bailian CLI reports personal Token Plans only, not a team's.
///
/// A saved Cookie selects a specific Coding Plan account. Never fall back
/// to a different account signed in to bl if that Cookie stops working.
struct AlibabaProvider: QuotaProvider {
    let id = ProviderID.alibaba

    func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || ToolRunner.locate("bl") != nil
    }

    func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        if config.credential(for: id) != nil {
            return ProviderSourceInfo(
                summary: "Coding Plan · Cookie",
                consoleURL: URL(string: "https://bailian.console.aliyun.com/cn-beijing/?tab=model#/efm/coding_plan"))
        }
        return ProviderSourceInfo(summary: "Token Plan · Bailian CLI (bl)")
    }

    func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        if config.credential(for: id) != nil {
            return try await AlibabaCodingPlanProvider().fetch(config: config)
        }
        guard let path = ToolRunner.locate("bl") else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let result = await Task.detached {
            ToolRunner.run(path, ["usage", "token-plan", "--output", "json"],
                           environment: ["BAILIAN_CALLER_TYPE": "script", "BAILIAN_CALLER_NAME": "QuotaBar"])
        }.value
        guard let result else { throw ProviderError.network(L10n.t("bl timed out", "bl 超时")) }
        return try Self.parseTokenPlan(result.output, status: result.status)
    }

    static func parseTokenPlan(_ data: Data, status: Int32 = 0) throws -> UsageSnapshot {
        // bl writes errors to stderr. Use its exit code without displaying
        // the CLI's diagnostics, which may contain account details.
        if status == 3 {
            throw ProviderError.signedOut(L10n.t(
                "Sign in to Bailian with `bl auth login --oauth`; for the international site, add `--console-site international`.",
                "请运行 `bl auth login --oauth` 登录百炼；国际站加上 `--console-site international`。"))
        }
        // bl's own codes for a timeout and for no connection.
        if status == 5 || status == 6 {
            throw ProviderError.network(L10n.t("bl could not reach Alibaba Cloud", "bl 连不上阿里云"))
        }
        guard status == 0 else {
            throw ProviderError.unavailable(L10n.t(
                "Bailian CLI exited with code \(status). Check `bl usage token-plan --output json` in Terminal.",
                "百炼 CLI 退出码为 \(status)。请在终端运行 `bl usage token-plan --output json` 查看详情。"))
        }
        guard let usage = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        if usage["hasQuotaData"] as? Bool == false {
            throw ProviderError.usageUnavailable(L10n.t(
                "Bailian reported no Token Plan usage figures. Check the subscription in the console.",
                "百炼没有返回 Token Plan 用量数据，请在控制台查看订阅。"))
        }

        // bl returns ratios and optional reset timestamps for each reported
        // period. Some subscriptions only have a monthly window.
        let units = ["Hour": 3600, "Day": 86_400, "Week": 604_800, "Month": 2_592_000]
        var windows: [UsageWindow] = []
        for (key, value) in usage {
            guard let parts = TextMatch.first(#"^per([0-9]+)(Hour|Day|Week|Month)Percentage$"#, in: key),
                  let count = Int(parts[0]), let unit = units[parts[1]], count > 0, count <= Int.max / unit,
                  let ratio = ProviderJSON.number(value), ratio >= 0 else { continue }
            let seconds = count * unit
            windows.append(UsageWindow(
                title: WindowTitle.forSeconds(seconds),
                usedPercent: ratio * 100,
                resetsAt: QwenProvider.date(usage["per\(parts[0])\(parts[1])ResetTime"]),
                windowSeconds: seconds))
        }
        guard !windows.isEmpty else { throw ProviderError.badResponse }
        windows.sort { ($0.windowSeconds ?? 0) < ($1.windowSeconds ?? 0) }
        return UsageSnapshot(planName: "Token Plan", windows: windows)
    }
}

/// Alibaba Cloud Model Studio (百炼) Coding Plan: 5-hour, weekly and monthly
/// request quotas from the console's own gateway, signed in by cookie. China
/// mainland first, then the international console.
public struct AlibabaCodingPlanProvider: QuotaProvider {
    public let id = ProviderID.alibaba

    struct Region {
        let console: String
        let referer: String
        let gateway: String
        let action: String
        let commodity: String
        let regionID: String
        let site: String

        static let china = Region(
            console: "https://bailian.console.aliyun.com",
            referer: "https://bailian.console.aliyun.com/cn-beijing/?tab=model",
            gateway: "https://bailian-cs.console.aliyun.com",
            action: "BroadScopeAspnGateway",
            commodity: "sfm_codingplan_public_cn",
            regionID: "cn-beijing",
            site: "BAILIAN_ALIYUN")
        static let international = Region(
            console: "https://modelstudio.console.alibabacloud.com",
            referer: "https://modelstudio.console.alibabacloud.com/ap-southeast-1/?tab=coding-plan",
            gateway: "https://bailian-singapore-cs.alibabacloud.com",
            action: "IntlBroadScopeAspnGateway",
            commodity: "sfm_codingplan_public_intl",
            regionID: "ap-southeast-1",
            site: "MODELSTUDIO_ALIBABACLOUD")
    }

    /// The name the console's own subscription page calls it by; the older
    /// `broadscope-bailian` spelling still answered in September 2026.
    static let api = "zeldaEasy.bailian-commerce.codingPlan.queryCodingPlanInstanceInfoV2"

    public func isConfigured(config: ConfigStore) -> Bool { config.credential(for: id) != nil }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let cookie = try QwenProvider.cookieHeader(config.credential(for: id), for: id)
        // The cookie belongs to one site; the other one's failure says
        // nothing about it. The error kept is the one that says most: no
        // plan, then anything but a refusal, then the refusal.
        var kept: Error = ProviderError.unauthorized
        func rank(_ error: Error) -> Int {
            switch error as? ProviderError {
            case .noPlan: 3
            case .unauthorized: 1
            default: 2
            }
        }
        for region in [Region.china, .international] {
            do {
                return try await fetch(region: region, cookie: cookie)
            } catch {
                if rank(error) > rank(kept) { kept = error }
            }
        }
        throw kept
    }

    private func fetch(region: Region, cookie: String) async throws -> UsageSnapshot {
        let page = try? await HTTP.get(URL(string: region.referer)!, headers: [
            "Cookie": cookie, "Accept": "text/html,application/xhtml+xml", "User-Agent": QwenProvider.browserAgent,
        ])
        guard let secToken = page.flatMap({ QwenProvider.secToken(inHTML: String(decoding: $0.data, as: UTF8.self)) })
            ?? QwenProvider.cookieValue("sec_token", in: cookie)
        else {
            // Sent to the sign-in host: the session is over. Still on the
            // console with no token in the page: the page changed, which is
            // not the owner's to fix by signing in again.
            let host = page?.url?.host ?? ""
            if page == nil || ["signin", "login", "passport"].contains(where: host.contains) { throw ProviderError.unauthorized }
            throw ProviderError.badResponse
        }

        var components = URLComponents(string: region.gateway + "/data/api.json")!
        components.queryItems = [
            URLQueryItem(name: "action", value: region.action),
            URLQueryItem(name: "product", value: "sfm_bailian"),
            URLQueryItem(name: "api", value: Self.api),
            URLQueryItem(name: "_v", value: "undefined"),
        ]
        var cornerstone: [String: Any] = [
            "feTraceId": UUID().uuidString.lowercased(), "feURL": region.referer, "protocol": "V2",
            "console": "ONE_CONSOLE", "productCode": "p_efm", "domain": URL(string: region.console)?.host ?? "",
            "consoleSite": region.site, "userNickName": "", "userPrincipalName": "", "xsp_lang": "zh-CN",
        ]
        if let anonymous = QwenProvider.cookieValue("cna", in: cookie) { cornerstone["X-Anonymous-Id"] = anonymous }
        let params: [String: Any] = [
            "Api": Self.api, "V": "1.0",
            "Data": [
                "queryCodingPlanInstanceInfoRequest": ["commodityCode": region.commodity, "onlyLatestOne": true],
                "cornerstoneParam": cornerstone,
            ],
        ]
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "params", value: String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)),
            URLQueryItem(name: "region", value: region.regionID),
            URLQueryItem(name: "sec_token", value: secToken),
        ]
        var headers = [
            "Content-Type": "application/x-www-form-urlencoded", "Accept": "*/*", "Cookie": cookie,
            "X-Requested-With": "XMLHttpRequest", "User-Agent": QwenProvider.browserAgent,
            "Origin": region.console, "Referer": region.referer,
        ]
        if let csrf = QwenProvider.cookieValue("login_aliyunid_csrf", in: cookie) ?? QwenProvider.cookieValue("csrf", in: cookie) {
            headers["x-xsrf-token"] = csrf
            headers["x-csrf-token"] = csrf
        }
        let response = try await HTTP.post(components.url!, headers: headers, jsonBody: form.percentEncodedQuery ?? "").requireOK()
        return try Self.parse(response.data)
    }

    /// The gateway nests the plan's JSON, sometimes as a string; the quota
    /// object is wherever its counters are.
    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let raw = ProviderJSON.object(data) else { throw ProviderError.badResponse }
        let root = QwenProvider.expandEmbeddedJSON(raw)
        let text = String(decoding: data, as: UTF8.self)
        let counters: Set<String> = ["per5HourTotalQuota", "perWeekTotalQuota", "perBillMonthTotalQuota", "perFiveHourTotalQuota", "perMonthTotalQuota"]
        guard let quota = QwenProvider.findObject(containingAnyOf: counters, in: root) else {
            // Only the gateway's own sign-in codes. Any reply with "login"
            // anywhere in it used to count, and read as an expired session.
            if ["ConsoleNeedLogin", "NeedLogin", "NotLogin"].contains(where: text.contains) { throw ProviderError.unauthorized }
            // Signed in, no plan: `"codingPlanInstanceInfos": []`.
            if let instances = QwenProvider.findObject(containingAnyOf: ["codingPlanInstanceInfos"], in: root)?["codingPlanInstanceInfos"] as? [Any],
               instances.isEmpty
            {
                throw ProviderError.noPlan(L10n.t(
                    "This account has no Coding Plan. For Token Plan, clear the Cookie in Settings and run `bl auth login --oauth`.",
                    "这个账号没有订阅 Coding Plan。要读取 Token Plan，请在设置中清除 Cookie，并运行 `bl auth login --oauth`。"))
            }
            throw ProviderError.badResponse
        }
        func window(_ title: String, _ used: [String], _ total: [String], _ reset: [String], seconds: Int) -> UsageWindow? {
            guard let totalValue = total.lazy.compactMap({ QwenProvider.number(quota[$0]) }).first, totalValue > 0 else { return nil }
            let usedValue = used.lazy.compactMap { QwenProvider.number(quota[$0]) }.first
            return UsageWindow(
                title: title,
                usedPercent: usedValue.flatMap { ProviderJSON.percent(used: $0, total: totalValue) },
                detail: usedValue.map { L10n.t("\(Int($0)) / \(Int(totalValue)) requests", "\(Int($0)) / \(Int(totalValue)) 次请求") },
                resetsAt: reset.lazy.compactMap { QwenProvider.date(quota[$0]) }.first,
                windowSeconds: seconds)
        }
        let windows = [
            window(L10n.t("5-hour window", "5 小时窗口"), ["per5HourUsedQuota", "perFiveHourUsedQuota"], ["per5HourTotalQuota", "perFiveHourTotalQuota"], ["per5HourQuotaNextRefreshTime", "perFiveHourQuotaNextRefreshTime"], seconds: 18_000),
            window(L10n.t("Weekly window", "周窗口"), ["perWeekUsedQuota"], ["perWeekTotalQuota"], ["perWeekQuotaNextRefreshTime"], seconds: 604_800),
            window(L10n.t("Monthly window", "月窗口"), ["perBillMonthUsedQuota", "perMonthUsedQuota"], ["perBillMonthTotalQuota", "perMonthTotalQuota"], ["perBillMonthQuotaNextRefreshTime", "perMonthQuotaNextRefreshTime"], seconds: 2_592_000),
        ].compactMap { $0 }
        guard !windows.isEmpty else { throw ProviderError.badResponse }
        let plan = ProviderJSON.first(["planName", "instanceName", "packageName"], in: root).flatMap(ProviderJSON.string)
        return UsageSnapshot(planName: plan, windows: windows)
    }
}

// MARK: - 火山方舟 Coding Plan

/// Volcengine Ark (火山方舟, Doubao) Coding and Agent Plans, read through the
/// official `arkcli` the owner has signed in with (`arkcli auth login`).
public struct VolcengineArkProvider: QuotaProvider {
    public let id = ProviderID.volcengine

    public func isConfigured(config: ConfigStore) -> Bool { ToolRunner.locate("arkcli") != nil }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let path = ToolRunner.locate("arkcli") else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let result = await Task.detached { ToolRunner.run(path, ["usage", "plan", "--format", "json"]) }.value
        guard let result else { throw ProviderError.network(L10n.t("arkcli timed out", "arkcli 超时")) }
        return try Self.parse(result.output)
    }

    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        if let method = (root["viewer"] as? [String: Any])?["auth_method"] as? String, method.lowercased() == "none" {
            throw ProviderError.unauthorized
        }
        let products: [String: String] = [
            "coding-plan": "Coding Plan", "agent-plan": "Agent Plan",
            "coding-plan-team": L10n.t("Coding Plan · team", "Coding Plan · 团队"),
            "agent-plan-team": L10n.t("Agent Plan · team", "Agent Plan · 团队"),
        ]
        var windows: [UsageWindow] = []
        var plans: [String] = []
        for item in root["items"] as? [[String: Any]] ?? [] {
            guard let product = (item["product"] as? String)?.lowercased(), let name = products[product],
                  (item["subscribed"] as? Bool) != false
            else { continue }
            let periods = item["periods"] as? [[String: Any]] ?? []
            if !periods.isEmpty { plans.append(name) }
            for period in periods {
                let label = (period["label"] as? String ?? "").lowercased()
                let seconds = label.contains("week") ? 604_800 : label.contains("month") ? 2_592_000 : 18_000
                let title = WindowTitle.forSeconds(seconds)
                windows.append(UsageWindow(
                    title: product == "coding-plan" ? title : "\(name) · \(title)",
                    // Already in percentage points: 0.448829 is under half a percent (#13).
                    usedPercent: QwenProvider.number(period["percent"]).map { min(max($0, 0), 100) },
                    resetsAt: QwenProvider.date(period["reset_at"]),
                    windowSeconds: seconds,
                    scope: product == "coding-plan" ? nil : name))
            }
        }
        guard !windows.isEmpty else { throw ProviderError.badResponse }
        return UsageSnapshot(planName: plans.first, windows: windows)
    }
}

// MARK: - 智谱 GLM Coding Plan（国内站）

/// Zhipu's GLM Coding Plan on bigmodel.cn: the same quota endpoint as z.ai,
/// on the China host.
public struct ZhipuProvider: QuotaProvider {
    public let id = ProviderID.zhipu

    public func isConfigured(config: ConfigStore) -> Bool { config.credential(for: id) != nil }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let key = config.credential(for: id) else { throw ProviderError.notConfigured(hint: id.setupHint) }
        return try await ZaiProvider.fetchQuota(host: "https://open.bigmodel.cn", key: key)
    }
}

// MARK: - GitHub Copilot

/// Copilot's monthly premium requests, chat and completions, from the
/// endpoint the editors read. Signed in through the GitHub CLI the owner
/// already uses (`gh auth token`), or a pasted token.
public struct CopilotProvider: QuotaProvider {
    public let id = ProviderID.copilot

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || ToolRunner.locate("gh") != nil
    }

    static func token(config: ConfigStore) async -> String? {
        if let manual = config.credential(for: .copilot) { return manual.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let gh = ToolRunner.locate("gh") else { return nil }
        let result = await Task.detached { ToolRunner.run(gh, ["auth", "token"], timeout: 10) }.value
        guard let result, result.status == 0 else { return nil }
        let token = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let token = await Self.token(config: config) else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let response = try await HTTP.get(URL(string: "https://api.github.com/copilot_internal/user")!, headers: [
            "Authorization": "token \(token)",
            "Accept": "application/json",
            "Editor-Version": "vscode/1.96.2",
            "Editor-Plugin-Version": "copilot-chat/0.26.7",
            "User-Agent": "GitHubCopilotChat/0.26.7",
            "X-Github-Api-Version": "2025-04-01",
        ])
        if response.status == 404 {
            throw ProviderError.noPlan(L10n.t("This GitHub account has no Copilot.", "这个 GitHub 账号没有 Copilot。"))
        }
        return try Self.parse(try response.requireOK().data)
    }

    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        let reset = (root["quota_reset_date_utc"] as? String).flatMap(Dates.parseISO)
            ?? (root["quota_reset_date"] as? String).flatMap(day)
            ?? (root["limited_user_reset_date"] as? String).flatMap(day)
        let titles: [String: String] = [
            "premium_interactions": L10n.t("Premium requests", "高级请求"),
            "chat": L10n.t("Chat", "聊天"),
            "completions": L10n.t("Completions", "代码补全"),
        ]
        var windows: [UsageWindow] = []
        var premiumUnreadable = false
        let snapshots = root["quota_snapshots"] as? [String: Any] ?? [:]
        for key in ["premium_interactions", "chat", "completions"] {
            guard let snapshot = snapshots[key] as? [String: Any], (snapshot["unlimited"] as? Bool) != true else { continue }
            let entitlement = QwenProvider.number(snapshot["entitlement"]) ?? 0
            let remaining = QwenProvider.number(snapshot["remaining"])
            // Token billing can report overage while keeping a full legacy
            // quota and no credits used: that reading says nothing true.
            if key == "premium_interactions", root["token_based_billing"] as? Bool == true,
               (QwenProvider.number(snapshot["overage_count"]) ?? 0) > 0,
               (QwenProvider.number(snapshot["credits_used"]) ?? 0) == 0,
               QwenProvider.number(snapshot["percent_remaining"]) == 100,
               entitlement > 0, remaining == entitlement { premiumUnreadable = true; continue }
            let percentRemaining = QwenProvider.number(snapshot["percent_remaining"])
                ?? remaining.flatMap { entitlement > 0 ? $0 / entitlement * 100 : nil }
            guard let percentRemaining, entitlement > 0 || snapshot["percent_remaining"] != nil else { continue }
            windows.append(UsageWindow(
                title: titles[key] ?? key,
                usedPercent: min(max(100 - percentRemaining, 0), 100),
                detail: remaining.map { L10n.t("\(Int($0)) of \(Int(entitlement)) left", "剩余 \(Int($0)) / \(Int(entitlement))") },
                resetsAt: reset))
        }
        // The free plan reports what is left and what the month allows separately.
        if windows.isEmpty, let left = root["limited_user_quotas"] as? [String: Any], let monthly = root["monthly_quotas"] as? [String: Any] {
            for key in ["chat", "completions"] {
                guard let total = QwenProvider.number(monthly[key]), total > 0, let remaining = QwenProvider.number(left[key]) else { continue }
                windows.append(UsageWindow(
                    title: titles[key] ?? key,
                    usedPercent: ProviderJSON.percent(used: total - remaining, total: total),
                    detail: L10n.t("\(Int(remaining)) of \(Int(total)) left", "剩余 \(Int(remaining)) / \(Int(total))"),
                    resetsAt: reset))
            }
        }
        let sku = (root["access_type_sku"] as? String)?.lowercased() ?? ""
        if windows.isEmpty, premiumUnreadable {
            windows.append(UsageWindow(title: titles["premium_interactions"]!, detail: L10n.t("Usage not reported", "暂未报告用量")))
        }
        if windows.isEmpty {
            windows.append(UsageWindow(
                title: L10n.t("Subscription", "订阅"),
                detail: sku.contains("ended")
                    ? L10n.t("Subscription ended", "订阅已结束")
                    : L10n.t("Unlimited on this plan", "此套餐不限量")))
        }
        let plan = (root["copilot_plan"] as? String).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return UsageSnapshot(planName: plan, account: root["login"] as? String, windows: windows)
    }

    private static func day(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(string.prefix(10)))
    }
}

// MARK: - OpenRouter

/// OpenRouter credits and, when the key has one, its spending limit.
public struct OpenRouterProvider: QuotaProvider {
    public let id = ProviderID.openrouter

    public func isConfigured(config: ConfigStore) -> Bool { config.credential(for: id) != nil }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let key = config.credential(for: id)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw ProviderError.notConfigured(hint: id.setupHint)
        }
        let headers = ["Authorization": "Bearer \(key)", "Accept": "application/json", "X-Title": "QuotaBar", "HTTP-Referer": "https://quota.bar"]
        // A provisioning key lists every key with its spend but may not be
        // let read the credits, and an ordinary key reads the credits but not
        // the list: ask for all three and keep what answers.
        var failure: Error = ProviderError.badResponse
        func read(_ path: String) async -> Data? {
            do {
                return try await HTTP.get(URL(string: "https://openrouter.ai/api/v1/\(path)")!, headers: headers).requireOK().data
            } catch {
                failure = error
                return nil
            }
        }
        let credits = await read("credits")
        let creditsFailure = failure
        let keyInfo = await read("key")
        let keyList = await read("keys")
        guard credits != nil || keyList != nil else { throw credits == nil ? creditsFailure : failure }
        return try Self.parse(credits: credits, key: keyInfo, keys: keyList)
    }

    public static func parse(credits: Data?, key: Data?, keys: Data? = nil) throws -> UsageSnapshot {
        var windows: [UsageWindow] = []
        var balances: [AccountBalance] = []
        var represented: [String] = []
        var creditsUsed: Double?
        if let credits {
            guard let body = ProviderJSON.object(credits) as? [String: Any], let data = body["data"] as? [String: Any],
                  let total = QwenProvider.number(data["total_credits"]), let used = QwenProvider.number(data["total_usage"])
            else { throw ProviderError.badResponse }
            let credit = UsageWindow(
                title: L10n.t("Credits", "额度"),
                usedPercent: ProviderJSON.percent(used: used, total: total),
                detail: L10n.t("$\(String(format: "%.2f", max(0, total - used))) left of $\(String(format: "%.2f", total))",
                               "剩余 $\(String(format: "%.2f", max(0, total - used))) / 共 $\(String(format: "%.2f", total))"))
            windows.append(credit)
            represented.append(credit.id)
            balances.append(AccountBalance(currency: "USD", total: max(0, total - used), paid: total))
            creditsUsed = used
        }
        var current: APIKeyUsage?
        if let keyBody = key.flatMap(ProviderJSON.object) as? [String: Any], let info = keyBody["data"] as? [String: Any] {
            current = keyUsage(info, id: "current")
            if let limit = QwenProvider.number(info["limit"]), limit > 0 {
                let remaining = QwenProvider.number(info["limit_remaining"]) ?? limit
                windows.append(UsageWindow(
                    title: L10n.t("Key limit", "密钥额度"),
                    usedPercent: ProviderJSON.percent(used: limit - remaining, total: limit),
                    detail: L10n.t("$\(String(format: "%.2f", remaining)) left of $\(String(format: "%.2f", limit))",
                                   "剩余 $\(String(format: "%.2f", remaining)) / 共 $\(String(format: "%.2f", limit))"),
                    resetsAt: QwenProvider.date(info["limit_reset"])))
            }
            let daily = QwenProvider.number(info["usage_daily"]), weekly = QwenProvider.number(info["usage_weekly"]), monthly = QwenProvider.number(info["usage_monthly"])
            if daily != nil || weekly != nil || monthly != nil {
                func money(_ value: Double?) -> String { value.map { "$" + String(format: "%.2f", $0) } ?? "—" }
                let spent = UsageWindow(
                    title: L10n.t("Spend", "花费"),
                    detail: L10n.t("Today \(money(daily)) · week \(money(weekly)) · month \(money(monthly))",
                                   "今日 \(money(daily)) · 本周 \(money(weekly)) · 本月 \(money(monthly))"))
                windows.append(spent)
                represented.append(spent.id)
            }
        }

        // `GET /keys` answers a provisioning key only: every key the account
        // has, with its spend today, this week and this month (UTC).
        var listed: [APIKeyUsage]?
        if let body = keys.flatMap(ProviderJSON.object) as? [String: Any], let entries = body["data"] as? [[String: Any]] {
            listed = entries.enumerated().map { index, entry in
                keyUsage(entry, id: ProviderJSON.string(entry["hash"]) ?? "key-\(index)")
            }
        }
        guard !windows.isEmpty || listed != nil else { throw ProviderError.badResponse }

        let shown = listed ?? current.map { [$0] }
        var usage: [KeyUsagePeriod: KeyUsageFigures] = [:]
        for period in KeyUsagePeriod.allCases {
            let total = (shown ?? []).compactMap { $0.usage[period]?.costs.first?.amount }.reduce(0, +)
            usage[period] = KeyUsageFigures(costs: total > 0 ? [Money(currency: "USD", amount: total)] : [])
        }
        // Everything the account ever spent, when the credits could be read.
        if let spentEver = creditsUsed { usage[.all] = KeyUsageFigures(costs: [Money(currency: "USD", amount: spentEver)]) }
        return UsageSnapshot(
            windows: windows,
            balance: BalanceSheet(
                balances: balances,
                usage: usage,
                keys: shown,
                keysNote: listed == nil
                    ? L10n.t(
                        "This is the key in Settings. Paste a provisioning key (openrouter.ai → Settings → Provisioning Keys) to see every key.",
                        "这里只有设置里填的这个 Key。改填管理密钥（openrouter.ai → Settings → Provisioning Keys）可以看到所有 Key。")
                    : nil,
                representedWindowIDs: represented))
    }

    /// One key from `/key` or `/keys`: name or label, and dollars spent per
    /// period. OpenRouter counts dollars, not requests, and counts them by
    /// its own UTC day, week and month — so its seven and thirty days are
    /// this week and this month.
    static func keyUsage(_ info: [String: Any], id: String) -> APIKeyUsage {
        var usage: [KeyUsagePeriod: KeyUsageFigures] = [:]
        for (period, field) in [(KeyUsagePeriod.today, "usage_daily"), (.last7, "usage_weekly"), (.last30, "usage_monthly"), (.all, "usage")] {
            if let value = QwenProvider.number(info[field]), value > 0 {
                usage[period] = KeyUsageFigures(costs: [Money(currency: "USD", amount: value)])
            }
        }
        return APIKeyUsage(
            id: id,
            name: ProviderJSON.string(info["name"]) ?? ProviderJSON.string(info["label"]) ?? L10n.t("This key", "当前 Key"),
            maskedKey: ProviderJSON.string(info["name"]) != nil ? ProviderJSON.string(info["label"]) : nil,
            isDisabled: (info["disabled"] as? Bool) == true,
            usage: usage)
    }
}

// MARK: - 小米 MiMo

/// Xiaomi MiMo: the Token Plan's monthly usage and the account balance, by
/// the platform console's cookie.
public struct MiMoProvider: QuotaProvider {
    public let id = ProviderID.mimo
    /// The console moved from platform.xiaomimimo.com, which now redirects
    /// here; its old session cookies (`api-platform_*`) do not carry over.
    static let base = "https://mimo.mi.com/api/v1"
    public static let console = "https://mimo.mi.com/platform/console/balance"
    public static let sessionCookie = "mimo-mi-st_serviceToken"
    public static let cookieNames: Set<String> = [sessionCookie, "mimo-mi-st_ph", "mimo-mi-st_slh", "userId"]

    public func isConfigured(config: ConfigStore) -> Bool { config.credential(for: id) != nil }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let cookie = try Self.cookie(config.credential(for: id))
        let headers = [
            "Cookie": cookie, "Accept": "application/json, text/plain, */*", "Accept-Language": "zh-CN,zh;q=0.9",
            "x-timeZone": "UTC+08:00", "Origin": "https://mimo.mi.com",
            "Referer": Self.console, "User-Agent": QwenProvider.browserAgent,
        ]
        let balance = try await HTTP.get(URL(string: "\(Self.base)/balance")!, headers: headers).requireOK()
        let detail = try? await HTTP.get(URL(string: "\(Self.base)/tokenPlan/detail")!, headers: headers)
        let usage = try? await HTTP.get(URL(string: "\(Self.base)/tokenPlan/usage")!, headers: headers)
        return try Self.parse(balance: balance.data, detail: detail?.data, usage: usage?.data)
    }

    /// The saved Cookie header, or a plain ask to sign in again when it is
    /// the old console's, which the new one does not accept.
    static func cookie(_ raw: String?) throws -> String {
        let header = try QwenProvider.cookieHeader(raw, for: .mimo)
        if QwenProvider.cookieValue(sessionCookie, in: header) == nil,
           QwenProvider.cookieValue("api-platform_serviceToken", in: header) != nil
        {
            throw ProviderError.notConfigured(hint: L10n.t(
                "Xiaomi MiMo's console moved to mimo.mi.com and the saved sign-in is for the old one. Choose Sign in in a browser… in Settings, or paste the Cookie header from mimo.mi.com.",
                "小米 MiMo 控制台已迁到 mimo.mi.com，保存的是旧控制台的登录。请在设置里点「浏览器登录…」，或粘贴 mimo.mi.com 的 Cookie 头。"))
        }
        return header
    }

    public static func parse(balance: Data, detail: Data?, usage: Data?) throws -> UsageSnapshot {
        guard let body = ProviderJSON.object(balance) as? [String: Any] else { throw ProviderError.badResponse }
        let code = QwenProvider.number(body["code"]) ?? 0
        if code == 401 || code == 403 { throw ProviderError.unauthorized }
        guard code == 0, let data = body["data"] as? [String: Any], let amount = QwenProvider.number(data["balance"]) else {
            throw ProviderError.badResponse
        }
        let currency = (data["currency"] as? String)?.uppercased() == "USD" ? "$" : "¥"
        var windows: [UsageWindow] = []
        var plan: String?
        if let detailBody = detail.flatMap(ProviderJSON.object) as? [String: Any], let info = detailBody["data"] as? [String: Any] {
            plan = ProviderJSON.string(info["planCode"])
            if (info["expired"] as? Bool) == true { plan = plan.map { L10n.t("\($0) (expired)", "\($0)（已过期）") } }
        }
        if let usageBody = usage.flatMap(ProviderJSON.object) as? [String: Any],
           let month = (usageBody["data"] as? [String: Any])?["monthUsage"] as? [String: Any],
           let item = (month["items"] as? [[String: Any]])?.first,
           let limit = QwenProvider.number(item["limit"]), limit > 0
        {
            let used = QwenProvider.number(item["used"])
            windows.append(UsageWindow(
                title: L10n.t("Token Plan · month", "Token Plan · 本月"),
                usedPercent: used.flatMap { ProviderJSON.percent(used: $0, total: limit) },
                detail: used.map { "\(QuotaFormat.compact(Int($0))) / \(QuotaFormat.compact(Int(limit)))" },
                windowSeconds: 2_592_000))
        }
        let balanceWindow = UsageWindow(
            title: L10n.t("Account balance", "账户余额"),
            detail: L10n.t("Balance \(currency)\(String(format: "%.2f", amount))", "余额 \(currency)\(String(format: "%.2f", amount))"))
        windows.append(balanceWindow)
        // The Token Plan above is a real monthly allowance and keeps its bar;
        // only the balance becomes a sheet.
        let gift = QwenProvider.number(data["giftBalance"]) ?? 0
        return UsageSnapshot(
            planName: plan,
            windows: windows,
            balance: BalanceSheet(
                balances: [AccountBalance(
                    currency: currency == "$" ? "USD" : "CNY",
                    total: amount,
                    paid: QwenProvider.number(data["cashBalance"]),
                    granted: gift > 0 ? gift : nil)],
                representedWindowIDs: [balanceWindow.id]))
    }
}

// MARK: - Qoder

/// Qoder's plan and credits.
///
/// Read from the Qoder desktop app's own sign-in when it is installed — the
/// account's `center.qoder.sh` quota, signed with Qoder's "Cosy" scheme
/// (`QoderApp`), so Qoder need not be open. A pasted qoder.com Cookie is used
/// instead when one is saved, for an account without the app.
public struct QoderProvider: QuotaProvider {
    public let id = ProviderID.qoder

    public func isConfigured(config: ConfigStore) -> Bool {
        config.credential(for: id) != nil || QoderApp.isInstalled()
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        // The Qoder app's own sign-in is the reliable automatic source, so it
        // comes first: a pasted qoder.com Cookie is only a fallback for an
        // account without the app. Qoder's risk control turns that Cookie down
        // outside a browser for many accounts, so a stale one must never shadow
        // the app sign-in.
        let lookup = QoderApp.lookup(interactive: false)
        if lookup.state == .available, let signIn = lookup.signIn {
            return try await Self.fetchApp(signIn)
        }
        if let raw = config.credential(for: id) {
            return try await Self.fetchWeb(cookie: QwenProvider.cookieHeader(raw, for: id))
        }
        switch lookup.state {
        case .needsAuthorization: throw ProviderError.needsAuthorization(hint: QoderApp.authorizationHint)
        default: throw ProviderError.notConfigured(hint: id.setupHint)
        }
    }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        if QoderApp.isInstalled() {
            return ProviderSourceInfo(
                summary: L10n.t("Qoder app sign-in on this Mac", "Qoder 应用本机登录"),
                note: config.credential(for: id) != nil
                    ? L10n.t("A pasted Cookie is saved but the app's sign-in is used while Qoder is installed.",
                             "已保存粘贴的 Cookie，但装有 Qoder 时优先用应用的登录。")
                    : L10n.t("Read from Qoder's own sign-in, so Qoder does not need to be open.",
                             "读取 Qoder 保存的登录，不需要打开 Qoder。"))
        }
        if config.credential(for: id) != nil {
            return ProviderSourceInfo(summary: L10n.t("Pasted Cookie", "粘贴的 Cookie"))
        }
        return nil
    }

    // MARK: The app's own backend
    //
    // The access token in Qoder's sign-in is a plain bearer; no request
    // signing. The quota comes from the same endpoint Qoder's own "My usage"
    // panel reads — `openapi.qoder.sh/sash/api/v2/me/usage` — which carries the
    // plan credits, the add-on pack and any resource packages (SOTA and the
    // like), each with counts. `center.qoder.sh/api/v2/user/plan` names the tier.

    static let appBase = "https://center.qoder.sh"
    static let usageURL = "https://openapi.qoder.sh/sash/api/v2/me/usage"

    static func fetchApp(_ signIn: QoderSignIn) async throws -> UsageSnapshot {
        let usage = try await bearerGet(usageURL, token: signIn.token)
        let plan = try? await bearerGet("\(appBase)/api/v2/user/plan", token: signIn.token)
        return try parseApp(usage: usage, plan: plan, account: signIn.email ?? signIn.name)
    }

    static func bearerGet(_ urlString: String, token: String) async throws -> Data {
        let url = URL(string: urlString)!
        do {
            return try await HTTP.get(url, headers: [
                "Authorization": "Bearer \(token)", "Accept": "application/json",
            ]).requireOK().data
        } catch ProviderError.unauthorized {
            throw ProviderError.sessionExpired(L10n.t(
                "Qoder's sign-in is no longer accepted. Open Qoder and sign in again.",
                "Qoder 的登录已失效。请打开 Qoder 重新登录。"))
        }
    }

    /// The "My usage" reply. `qoderUsage` carries the plan credits
    /// (`userQuota`, reset at `expiresAt`), the add-on pack (`addOnQuota`) and
    /// any resource packages (`dedicatedResourcePackages`, each named by its
    /// own localized label and expiring on its own date) — the same rows the
    /// Qoder panel shows. `user/plan` names the tier (Pro).
    static func parseApp(usage: Data, plan: Data?, account: String? = nil) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(usage), let body = root as? [String: Any]
        else { throw ProviderError.badResponse }
        let q = (body["qoderUsage"] ?? body["enterpriseUsage"]) as? [String: Any] ?? body
        let planReset = QwenProvider.date(q["expiresAt"] ?? q["nextResetAt"])

        var windows: [UsageWindow] = []
        func add(_ title: String, _ value: Any?, resetsAt: Date?) {
            guard let b = bucket(value), b.total > 0 else { return }
            windows.append(UsageWindow(
                title: title,
                usedPercent: ProviderJSON.percent(used: b.used, total: b.total),
                detail: L10n.t("\(Int(b.used)) / \(Int(b.total)) credits", "\(Int(b.used)) / \(Int(b.total)) 点"),
                resetsAt: resetsAt))
        }
        // Plan credits reset with the billing cycle; the add-on pack does not.
        add(L10n.t("Plan Credits", "套餐内 Credits"), q["userQuota"], resetsAt: planReset)
        add(L10n.t("Resource pack", "资源包"), q["addOnQuota"], resetsAt: nil)
        for pkg in (q["dedicatedResourcePackages"] as? [[String: Any]] ?? []) {
            if let available = pkg["available"] as? Bool, !available { continue }
            add(packageTitle(pkg), pkg, resetsAt: QwenProvider.date(pkg["expiresAt"]))
        }
        add(L10n.t("Organization", "组织额度"), q["orgResourcePackage"], resetsAt: planReset)

        let name = planName(status: q, plan: plan)
        if windows.isEmpty {
            // No credit counts (an unmetered plan): show the plan period and
            // whether the quota is spent, not an invented percentage.
            let exceeded = (q["isQuotaExceeded"] as? Bool) ?? false
            windows.append(UsageWindow(
                title: name ?? L10n.t("Plan", "套餐"),
                usedPercent: exceeded ? 100 : nil,
                detail: exceeded ? L10n.t("Quota used up", "额度已用完") : L10n.t("Active", "订阅中"),
                resetsAt: planReset))
        }
        return UsageSnapshot(planName: name, account: account, windows: windows)
    }

    /// A resource package's own name, from its localized `displayLabels`
    /// (the `title` dimension), else its `name`.
    static func packageTitle(_ pkg: [String: Any]) -> String {
        if let labels = pkg["displayLabels"] as? [[String: Any]] {
            for label in labels where (label["dimension"] as? String) == "title" {
                if let i18n = label["valueI18n"] as? [String: Any],
                   let en = ProviderJSON.string(i18n["en-US"]) {
                    return L10n.t(en, ProviderJSON.string(i18n["zh-CN"]) ?? en)
                }
                if let value = ProviderJSON.string(label["value"]) { return value }
            }
        }
        return ProviderJSON.string(pkg["name"]) ?? L10n.t("Resource pack", "资源包")
    }

    struct AppBucket { var used: Double; var total: Double; var percent: Double? }

    static func bucket(_ value: Any?) -> AppBucket? {
        guard let object = value as? [String: Any] else { return nil }
        let total = QwenProvider.number(object["total"] ?? object["totalQuota"] ?? object["limit"]) ?? 0
        let used = QwenProvider.number(object["used"] ?? object["usedQuota"] ?? object["usage"]) ?? 0
        let percent = QwenProvider.number(object["percentage"] ?? object["usagePercentage"])
        return AppBucket(used: used, total: total, percent: percent)
    }

    /// The plan's name: user/plan's `plan_tier_name`, the status's `userTag`,
    /// else the user type, tidied.
    static func planName(status: [String: Any], plan: Data?) -> String? {
        if let plan, let root = ProviderJSON.object(plan),
           let name = ProviderJSON.string(ProviderJSON.first(
               ["plan_tier_name", "planName", "planTierName", "name", "displayName"], in: root)) {
            return name
        }
        if let tag = ProviderJSON.string(status["userTag"]), !tag.isEmpty { return tag }
        guard let type = ProviderJSON.string(status["userType"] ?? status["user_type"]), !type.isEmpty else { return nil }
        return type.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    // MARK: The qoder.com cookie path (for an account without the app)

    static func fetchWeb(cookie: String) async throws -> UsageSnapshot {
        var lastError: Error = ProviderError.unauthorized
        for site in ["qoder.com.cn", "qoder.com"] {
            let origin = "https://\(site)"
            do {
                let response = try await HTTP.get(URL(string: "\(origin)/api/v2/me/usages/big_model_credits")!, headers: [
                    "Cookie": cookie, "Origin": origin, "Referer": "\(origin)/account/usage",
                    "X-Requested-With": "XMLHttpRequest", "Bx-V": "2.5.35", "Accept": "application/json",
                    "User-Agent": QwenProvider.browserAgent,
                ]).requireOK()
                return try Self.parse(response.data)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// One bucket of credits as the reply describes it.
    struct Bucket {
        var used: Double?
        var limit: Double
        /// The percentage the console itself reports, where it does.
        var percent: Double?
    }

    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        let buckets = Self.buckets(in: root)
        // A bucket with no allowance is left out. A seat plan of 0 / 0 beside
        // the organisation's shared pack — the console shows both — carried
        // "usagePercentage": 100, and reading that one bucket reported a full
        // quota for an account with credits to spare (a 0.5.10 report).
        let counted = buckets.filter { $0.limit > 0 }
        guard !counted.isEmpty else {
            throw ProviderError.noPlan(L10n.t(
                "Signed in, but this account has no Qoder credits to read.",
                "已登录，但这个账号没有可读的 Qoder 额度。"))
        }
        let knownUsed = counted.map { bucket in
            bucket.used ?? bucket.percent.map { $0 / 100 * bucket.limit }
        }
        let used: Double? = knownUsed.allSatisfy { $0 != nil } ? knownUsed.compactMap { $0 }.reduce(0, +) : nil
        let limit = counted.reduce(0) { $0 + $1.limit }
        // One bucket answers with the console's own percentage; several are
        // one pool between them, so they are summed.
        let percent = counted.count == 1
            ? (counted[0].percent ?? used.flatMap { ProviderJSON.percent(used: $0, total: limit) })
            : used.flatMap { ProviderJSON.percent(used: $0, total: limit) }
        return UsageSnapshot(windows: [UsageWindow(
            title: L10n.t("Credits", "额度"),
            usedPercent: percent.map { min(max($0, 0), 100) },
            detail: used.map { L10n.t("\(Int($0)) / \(Int(limit)) credits", "\(Int($0)) / \(Int(limit)) 点") },
            resetsAt: QwenProvider.date(root["nextResetAt"] ?? root["next_reset_at"]))])
    }

    /// Every quota bucket in the reply, whatever it is called and however
    /// deep it sits: the subscription seat (`totalQuota`), the shared pack
    /// (`sharedQuota`), and any the console adds later — each is an object
    /// carrying a `quotaSummary`.
    static func buckets(in object: [String: Any], depth: Int = 0) -> [Bucket] {
        guard depth < 4 else { return [] }
        var found: [Bucket] = []
        for key in object.keys.sorted() {
            guard let child = object[key] as? [String: Any] else { continue }
            if let summary = (child["quotaSummary"] ?? child["quota_summary"]) as? [String: Any] {
                found.append(Bucket(
                    used: QwenProvider.number(summary["usedValue"] ?? summary["used_value"]),
                    limit: QwenProvider.number(summary["limitValue"] ?? summary["limit_value"]) ?? 0,
                    percent: QwenProvider.number(summary["usagePercentage"] ?? summary["usage_percentage"])))
            } else {
                found.append(contentsOf: buckets(in: child, depth: depth + 1))
            }
        }
        return found
    }
}

// MARK: - Windsurf

/// Windsurf's plan, read from the cache the editor keeps of it on this Mac.
public struct WindsurfProvider: QuotaProvider {
    public let id = ProviderID.windsurf

    static var database: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Windsurf/User/globalStorage/state.vscdb").path
    }

    public func isConfigured(config: ConfigStore) -> Bool { FileManager.default.fileExists(atPath: Self.database) }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        let rows = SQLiteRead.rows(inFile: Self.database, query: "SELECT value FROM ItemTable WHERE key = 'windsurf.settings.cachedPlanInfo' LIMIT 1;")
        guard let json = rows.first?.first ?? nil else { throw ProviderError.notConfigured(hint: id.setupHint) }
        return try Self.parse(Data(json.utf8))
    }

    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        var windows: [UsageWindow] = []
        if let quota = root["quotaUsage"] as? [String: Any] {
            for (title, prefix, seconds) in [(L10n.t("Daily", "每日"), "daily", 86_400), (L10n.t("Weekly", "每周"), "weekly", 604_800)] {
                // A spent window drops its zero remaining percentage (protobuf
                // omits zeros) but keeps its reset; one with neither is absent.
                let reset = QwenProvider.number(quota["\(prefix)ResetAtUnix"]).flatMap { $0 > 0 ? QwenProvider.date($0) : nil }
                let remaining = QwenProvider.number(quota["\(prefix)RemainingPercent"])
                guard remaining != nil || reset != nil else { continue }
                windows.append(UsageWindow(title: title, usedPercent: min(max(100 - (remaining ?? 0), 0), 100),
                                           resetsAt: reset, windowSeconds: seconds))
            }
        }
        let end = QwenProvider.date(root["endTimestamp"])
        if let usage = root["usage"] as? [String: Any] {
            for (title, total, used, remaining) in [
                (L10n.t("Prompt credits", "提示额度"), "messages", "usedMessages", "remainingMessages"),
                (L10n.t("Flow actions", "Flow 操作"), "flowActions", "usedFlowActions", "remainingFlowActions"),
                (L10n.t("Flex credits", "弹性额度"), "flexCredits", "usedFlexCredits", "remainingFlexCredits"),
            ] {
                guard let totalValue = QwenProvider.number(usage[total]), totalValue > 0 else { continue }
                let usedValue = QwenProvider.number(usage[used])
                    ?? QwenProvider.number(usage[remaining]).map { totalValue - $0 }
                windows.append(UsageWindow(
                    title: title,
                    usedPercent: usedValue.flatMap { ProviderJSON.percent(used: $0, total: totalValue) },
                    detail: usedValue.map { "\(Int($0)) / \(Int(totalValue))" },
                    resetsAt: end))
            }
        }
        guard !windows.isEmpty else { throw ProviderError.badResponse }
        return UsageSnapshot(planName: ProviderJSON.string(root["planName"]), windows: windows)
    }
}

// MARK: - Kiro

/// Kiro's monthly credits, asked of AWS with the session `kiro-cli` keeps on
/// this Mac.
public struct KiroProvider: QuotaProvider {
    public let id = ProviderID.kiro

    static var database: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/kiro-cli/data.sqlite3").path
    }

    public func isConfigured(config: ConfigStore) -> Bool { FileManager.default.fileExists(atPath: Self.database) }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let token = Self.accessToken(Self.tokenRecords()) else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let profileJSON = SQLiteRead.rows(inFile: Self.database, query: "SELECT value FROM state WHERE key = 'api.codewhisperer.profile'").first?.first ?? nil
        let (url, body) = try Self.request(profileJSON: profileJSON)
        let response = try await HTTP.post(url, headers: [
            "Content-Type": "application/x-amz-json-1.0",
            "X-Amz-Target": "AmazonCodeWhispererService.GetUsageLimits",
            "Authorization": "Bearer \(token)",
        ], jsonBody: body).requireOK()
        return try Self.parse(response.data)
    }

    /// Builder ID and IAM Identity Center sign-ins keep `kirocli:odic:token`;
    /// Google and GitHub sign-ins keep `kirocli:social:token` instead. Both
    /// are asked of the same endpoint (CodexBar KiroUsageLimitsAPI).
    static let tokenKeys = ["kirocli:odic:token", "kirocli:social:token"]

    static func tokenRecords(inFile path: String = database) -> [String: String] {
        let keys = tokenKeys.map { "'\($0)'" }.joined(separator: ",")
        var records: [String: String] = [:]
        for row in SQLiteRead.rows(inFile: path, query: "SELECT key, value FROM auth_kv WHERE key IN (\(keys))") {
            if row.count == 2, let key = row[0], let value = row[1] { records[key] = value }
        }
        return records
    }

    /// The first stored token, in `tokenKeys` order, that has an access token.
    static func accessToken(_ records: [String: String]) -> String? {
        for key in tokenKeys {
            if let json = records[key],
               let token = (ProviderJSON.object(Data(json.utf8)) as? [String: Any])?["access_token"] as? String,
               !token.isEmpty { return token }
        }
        return nil
    }

    static let endpoints = ["us-east-1": "https://codewhisperer.us-east-1.amazonaws.com/", "eu-central-1": "https://q.eu-central-1.amazonaws.com/"]

    /// Where to ask, and what with. A Builder ID sign-in keeps a token and
    /// no profile: asked without one, at us-east-1 (CodexBar 929c4fe). A
    /// profile that is there but not readable fails, rather than send the
    /// token to a region it may not belong to.
    static func request(profileJSON: String?) throws -> (url: URL, body: String) {
        guard let profileJSON else {
            return (URL(string: endpoints["us-east-1"]!)!, "{}")
        }
        guard let arn = (ProviderJSON.object(Data(profileJSON.utf8)) as? [String: Any])?["arn"] as? String else {
            throw ProviderError.notConfigured(hint: ProviderID.kiro.setupHint)
        }
        let parts = arn.split(separator: ":", maxSplits: 5, omittingEmptySubsequences: false)
        guard parts.count == 6, parts[0] == "arn", parts[2] == "codewhisperer", parts[5].hasPrefix("profile/"),
              let endpoint = endpoints[String(parts[3])], let url = URL(string: endpoint)
        else { throw ProviderError.badResponse }
        let body = String(decoding: try JSONSerialization.data(withJSONObject: ["profileArn": arn]), as: UTF8.self)
        return (url, body)
    }

    public static func parse(_ data: Data) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let credit = (root["usageBreakdownList"] as? [[String: Any]])?.first(where: { ($0["resourceType"] as? String) == "CREDIT" })
        else { throw ProviderError.badResponse }
        let limit = QwenProvider.number(credit["usageLimitWithPrecision"]) ?? 0
        let used = QwenProvider.number(credit["currentUsageWithPrecision"])
        guard limit > 0 else { throw ProviderError.badResponse }
        let reset = QwenProvider.date(credit["nextDateReset"] ?? root["nextDateReset"])
        return UsageSnapshot(windows: [UsageWindow(
            title: L10n.t("Monthly credits", "每月额度"),
            usedPercent: used.flatMap { ProviderJSON.percent(used: $0, total: limit) },
            detail: used.map { L10n.t("\(String(format: "%.1f", $0)) / \(String(format: "%.0f", limit)) credits", "\(String(format: "%.1f", $0)) / \(String(format: "%.0f", limit)) 点") },
            resetsAt: reset)])
    }
}
