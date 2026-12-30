import SQLite3
import XCTest
@testable import QuotaCore

/// Payload shapes after CodexBar's recorded responses for the same services,
/// and, for Copilot, the live endpoint's reply on the owner's account.
final class MoreProvidersTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    /// bl 2.30.0, monthly-only Token Plan with no usage yet.
    func testAlibabaTokenPlanMonthlyZeroIsAReading() throws {
        let body = json(#"{"per1MonthPercentage":0,"per1MonthResetTime":1800000000000,"hasQuotaData":true}"#)
        let snapshot = try AlibabaProvider.parseTokenPlan(body)
        XCTAssertEqual(snapshot.planName, "Token Plan")
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [0])
        XCTAssertEqual(snapshot.windows.first?.windowSeconds, 2_592_000)
        XCTAssertEqual(snapshot.windows.first?.resetsAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testAlibabaTokenPlanPairsResetsAndSortsByDuration() throws {
        let body = json(#"{"per1WeekPercentage":1,"per1DayPercentage":0.25,"per5HourPercentage":0.125,"per5HourResetTime":1800000000000,"per1MonthResetTime":1810000000000,"hasQuotaData":true}"#)
        let windows = try AlibabaProvider.parseTokenPlan(body).windows
        XCTAssertEqual(windows.map(\.windowSeconds), [18_000, 86_400, 604_800])
        XCTAssertEqual(windows.map(\.usedPercent), [12.5, 25, 100])
        XCTAssertEqual(windows.map(\.resetsAt), [Date(timeIntervalSince1970: 1_800_000_000), nil, nil])
    }

    func testAlibabaTokenPlanMissingQuotaDoesNotShowZero() {
        XCTAssertThrowsError(try AlibabaProvider.parseTokenPlan(json(#"{"hasQuotaData":false}"#))) { error in
            guard case ProviderError.usageUnavailable = error else { return XCTFail("\(error)") }
        }
        for reply in ["{}", #"{"hasQuotaData":true,"per1MonthPercentage":false}"#, "invalid"] {
            XCTAssertThrowsError(try AlibabaProvider.parseTokenPlan(json(reply))) { error in
                guard case ProviderError.badResponse = error else { return XCTFail("\(error)") }
            }
        }
    }

    func testAlibabaCLIErrorsNeverReadStdoutAsQuota() {
        let body = json(#"{"per1MonthPercentage":0.5}"#)
        XCTAssertThrowsError(try AlibabaProvider.parseTokenPlan(body, status: 3)) { error in
            guard case let ProviderError.signedOut(hint) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(hint.contains("bl auth login --oauth"))
        }
        XCTAssertThrowsError(try AlibabaProvider.parseTokenPlan(body, status: 1)) { error in
            guard case ProviderError.unavailable = error else { return XCTFail("\(error)") }
        }
        for status: Int32 in [5, 6] {
            XCTAssertThrowsError(try AlibabaProvider.parseTokenPlan(body, status: status)) { error in
                guard case ProviderError.network = error else { return XCTFail("\(error)") }
            }
        }
    }

    func testAlibabaSavedCredentialOverridesCLI() async {
        let config = ConfigStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 credentials: MemoryCredentialStorage(["alibaba": "sk-invalid"]))
        let provider = ProviderRegistry.make(.alibaba)
        XCTAssertTrue(provider.isConfigured(config: config))
        XCTAssertTrue(provider.sourceInfo(config: config)?.summary.contains("Coding Plan") == true)
        do {
            _ = try await provider.fetch(config: config)
            XCTFail("A rejected manual credential must not switch accounts")
        } catch ProviderError.notConfigured {
        } catch {
            XCTFail("\(error)")
        }
    }

    func testAlibabaCodingPlanWindowsFromTheNestedGateway() throws {
        let inner = #"{"codingPlanInstanceInfos":[{"planName":"Pro","codingPlanQuotaInfo":{"per5HourUsedQuota":120,"per5HourTotalQuota":1200,"per5HourQuotaNextRefreshTime":1800000000000,"perWeekUsedQuota":900,"perWeekTotalQuota":9000,"perBillMonthUsedQuota":9000,"perBillMonthTotalQuota":90000}}]}"#
        let body = try JSONSerialization.data(withJSONObject: ["data": ["successResponse": inner]])
        let snapshot = try AlibabaCodingPlanProvider.parse(body)
        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [10, 10, 10])
        XCTAssertEqual(snapshot.windows.first?.resetsAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(snapshot.windows.map(\.windowSeconds), [18_000, 604_800, 2_592_000])
    }

    func testAlibabaAskingToLogInIsUnauthorized() {
        XCTAssertThrowsError(try AlibabaCodingPlanProvider.parse(json(#"{"code":"ConsoleNeedLogin","message":"need login"}"#))) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
    }

    /// The console's subscription page on an account with no plan, September 2026.
    func testAlibabaWithNoPlanSaysSoRatherThanAnExpiredSession() {
        let body = json(#"{"code":"200","data":{"DataV2":{"ret":["SUCCESS::接口调用成功"],"data":{"data":{"codingPlanInstanceInfos":[],"userId":"1"},"success":true}},"success":true,"errorMsg":""},"successResponse":true}"#)
        XCTAssertThrowsError(try AlibabaCodingPlanProvider.parse(body)) { error in
            guard case ProviderError.noPlan = error else { return XCTFail("\(error)") }
        }
    }

    func testAnAPIKeyInACookieFieldIsCalledOut() {
        XCTAssertThrowsError(try QwenProvider.cookieHeader("sk-0123456789abcdef", for: .alibaba)) { error in
            guard case let ProviderError.notConfigured(hint) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(hint.contains("API Key") || hint.contains("API key"))
        }
        XCTAssertEqual(try QwenProvider.cookieHeader("Cookie: a=1; login_aliyunid_ticket=x", for: .alibaba), "a=1; login_aliyunid_ticket=x")
    }

    func testTheConsolesSecTokenIsFoundInItsConfigObject() {
        let html = #"<script>window.ALIYUN_CONSOLE_CONFIG = { CHANNEL: "", SEC_TOKEN: "abc123XYZ", LOCALE: "zh" };</script>"#
        XCTAssertEqual(QwenProvider.secToken(inHTML: html), "abc123XYZ")
    }

    func testArkcliPlanPeriods() throws {
        let data = json(#"{"viewer":{"auth_method":"sso"},"items":[{"product":"coding-plan","subscribed":true,"periods":[{"label":"five_hour","percent":25,"reset_at":"2026-09-13T10:00:00Z"},{"label":"weekly","percent":40}]},{"product":"agent-plan","subscribed":false,"periods":[]}]}"#)
        let snapshot = try VolcengineArkProvider.parse(data)
        XCTAssertEqual(snapshot.planName, "Coding Plan")
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [25, 40])
        XCTAssertEqual(snapshot.windows.map(\.windowSeconds), [18_000, 604_800])
        XCTAssertNotNil(snapshot.windows.first?.resetsAt)
    }

    /// arkcli reports percentage points, at or below 1% too (#13).
    func testArkcliSmallPercentagesAreNotScaled() throws {
        let data = json(#"{"viewer":{"auth_method":"sso"},"items":[{"product":"coding-plan","subscribed":true,"periods":[{"label":"five_hour","percent":0.448829},{"label":"weekly","percent":1},{"label":"monthly","percent":1.5},{"label":"weekly","percent":120}]}]}"#)
        let used = try VolcengineArkProvider.parse(data).windows.map { $0.usedPercent ?? -1 }
        XCTAssertEqual(used[0], 0.448829, accuracy: 0.000001)
        XCTAssertEqual(Array(used.dropFirst()), [1, 1.5, 100])
    }

    func testArkcliWithoutASessionIsUnauthorized() {
        XCTAssertThrowsError(try VolcengineArkProvider.parse(json(#"{"viewer":{"auth_method":"none"},"items":[]}"#)))
    }

    /// The documented reply of GET api.deepseek.com/user/balance (issue #1).
    func testDeepSeekBalanceIsReadSnakeCased() throws {
        let snapshot = try DeepSeekProvider.parse(json(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}"#))
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertNil(snapshot.windows[0].usedPercent)
        XCTAssertTrue(snapshot.windows[0].detail?.contains("110.00") == true)
        XCTAssertTrue(snapshot.windows[0].detail?.contains("10.00") == true)
    }

    func testDeepSeekTwoCurrenciesGetTheirOwnWindows() throws {
        let snapshot = try DeepSeekProvider.parse(json(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"5.00","granted_balance":"0.00","topped_up_balance":"5.00"},{"currency":"USD","total_balance":"2.50","granted_balance":"0.00","topped_up_balance":"2.50"}]}"#))
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(Set(snapshot.windows.map(\.id)).count, 2)
        XCTAssertTrue(snapshot.windows[1].detail?.contains("$2.50") == true)
    }

    func testDeepSeekEmptyAccountShowsZero() throws {
        let snapshot = try DeepSeekProvider.parse(json(#"{"is_available":false,"balance_infos":[]}"#))
        XCTAssertEqual(snapshot.windows.count, 1)
    }

    func testDeepSeekUnrelatedReplyIsABadResponse() {
        XCTAssertThrowsError(try DeepSeekProvider.parse(json(#"{"error":{"message":"nope"}}"#)))
    }

    func testCopilotPremiumAndChat() throws {
        let data = json(#"{"login":"octo","copilot_plan":"individual","access_type_sku":"monthly_subscriber","quota_reset_date":"2026-10-01","quota_snapshots":{"premium_interactions":{"entitlement":300,"remaining":210,"percent_remaining":70,"unlimited":false},"chat":{"entitlement":0,"remaining":0,"percent_remaining":100,"unlimited":true}}}"#)
        let snapshot = try CopilotProvider.parse(data)
        XCTAssertEqual(snapshot.planName, "Individual")
        XCTAssertEqual(snapshot.account, "octo")
        XCTAssertEqual(snapshot.windows.count, 1, "unlimited chat is not a window")
        XCTAssertEqual(snapshot.windows[0].usedPercent ?? 0, 30, accuracy: 0.001)
        XCTAssertNotNil(snapshot.windows[0].resetsAt)
    }

    /// What the endpoint answered on the owner's lapsed subscription.
    func testCopilotEndedSubscription() throws {
        let snapshot = try CopilotProvider.parse(json(#"{"login":"gentpan","copilot_plan":"individual","access_type_sku":"subscription_ended","chat_enabled":false}"#))
        XCTAssertEqual(snapshot.windows.first?.detail, L10n.t("Subscription ended", "订阅已结束"))
    }

    /// Token billing with overage but a full quota and no credits used: no
    /// premium row, and never "unlimited".
    func testCopilotTokenBillingContradictionIsNotZeroUsage() throws {
        let contradictory = #""premium_interactions":{"entitlement":300,"remaining":300,"percent_remaining":100,"credits_used":0,"overage_count":12,"unlimited":false}"#
        let withChat = try CopilotProvider.parse(json(#"{"token_based_billing":true,"quota_snapshots":{\#(contradictory),"chat":{"entitlement":50,"remaining":40,"percent_remaining":80,"unlimited":false}}}"#))
        XCTAssertEqual(withChat.windows.map(\.title), [L10n.t("Chat", "聊天")])
        let alone = try CopilotProvider.parse(json(#"{"token_based_billing":true,"quota_snapshots":{\#(contradictory)}}"#))
        XCTAssertEqual(alone.windows.map(\.detail), [L10n.t("Usage not reported", "暂未报告用量")])
        // Without token billing the same row reads as before.
        let legacy = try CopilotProvider.parse(json(#"{"quota_snapshots":{\#(contradictory)}}"#))
        XCTAssertEqual(legacy.windows.map(\.usedPercent), [0])
    }

    func testCopilotFreePlan() throws {
        let snapshot = try CopilotProvider.parse(json(#"{"copilot_plan":"free","limited_user_quotas":{"chat":40,"completions":1500},"monthly_quotas":{"chat":50,"completions":2000},"limited_user_reset_date":"2026-10-01"}"#))
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [20, 25])
    }

    func testOpenRouterCreditsAndKey() throws {
        let snapshot = try OpenRouterProvider.parse(
            credits: json(#"{"data":{"total_credits":50,"total_usage":12.5}}"#),
            key: json(#"{"data":{"limit":20,"limit_remaining":15,"usage_daily":1.2,"usage_weekly":4,"usage_monthly":12.5}}"#))
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [25, 25, nil])
        XCTAssertTrue(snapshot.windows[2].detail?.contains("$1.20") == true)
    }

    func testMiMoBalanceAndPlan() throws {
        let snapshot = try MiMoProvider.parse(
            balance: json(#"{"code":0,"data":{"balance":"88.50","currency":"CNY","cashBalance":"80","giftBalance":"8.5"}}"#),
            detail: json(#"{"code":0,"data":{"planCode":"Pro","currentPeriodEnd":"2026-10-01 00:00:00","expired":false}}"#),
            usage: json(#"{"code":0,"data":{"monthUsage":{"percent":0.3,"items":[{"name":"tokens","used":3000000,"limit":10000000,"percent":0.3}]}}}"#))
        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 30)
        XCTAssertTrue(snapshot.windows.last?.detail?.contains("88.50") == true)
    }

    func testMiMoExpiredSessionIsUnauthorized() {
        XCTAssertThrowsError(try MiMoProvider.parse(balance: json(#"{"code":401,"message":"login"}"#), detail: nil, usage: nil))
    }

    func testQoderCredits() throws {
        let snapshot = try QoderProvider.parse(json(#"{"totalQuota":{"quotaSummary":{"usedValue":300,"limitValue":1000,"usagePercentage":30}},"nextResetAt":1800000000}"#))
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 30)
        XCTAssertEqual(snapshot.windows.first?.resetsAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// The reporter's account: no seat allowance, the credits in the
    /// organisation's shared pack. Counting the empty seat reported 100%.
    func testQoderCountsOnlyBucketsWithAnAllowance() throws {
        let snapshot = try QoderProvider.parse(json(#"{"totalQuota":{"quotaSummary":{"usedValue":0,"limitValue":0,"usagePercentage":100}},"sharedQuota":{"quotaSummary":{"usedValue":177088,"limitValue":180000,"usagePercentage":99}}}"#))
        // One bucket left standing, so the console's own figure is kept.
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 99)
        XCTAssertEqual(snapshot.windows.first?.detail?.hasPrefix("177088 / 180000"), true)
    }

    /// The same shape under a name this build has never seen.
    func testQoderFindsABucketWhateverItIsCalled() throws {
        let snapshot = try QoderProvider.parse(json(#"{"data":{"resourcePackQuota":{"quotaSummary":{"usedValue":50,"limitValue":200}}}}"#))
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 25)
    }

    /// Nothing to read is said as it is, not as a full quota.
    func testQoderWithoutAnyAllowanceSaysSo() {
        XCTAssertThrowsError(try QoderProvider.parse(json(#"{"totalQuota":{"quotaSummary":{"usedValue":0,"limitValue":0,"usagePercentage":100}}}"#))) { error in
            guard case ProviderError.noPlan = error else { return XCTFail("said \(error)") }
        }
    }

    func testWindsurfCachedPlan() throws {
        let snapshot = try WindsurfProvider.parse(json(#"{"planName":"Pro","endTimestamp":1800000000000,"usage":{"messages":500,"usedMessages":125},"quotaUsage":{"dailyRemainingPercent":80,"weeklyRemainingPercent":55,"weeklyResetAtUnix":1800000000}}"#))
        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [20, 45, 25])
    }

    /// A spent window loses its zero remaining percentage but keeps its reset.
    func testWindsurfSpentWindowKeepsItsReset() throws {
        let snapshot = try WindsurfProvider.parse(json(#"{"quotaUsage":{"dailyResetAtUnix":1800000000,"weeklyRemainingPercent":40,"weeklyResetAtUnix":0}}"#))
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [100, 60])
        XCTAssertEqual(snapshot.windows.map(\.resetsAt), [Date(timeIntervalSince1970: 1_800_000_000), nil])
        // Neither field: no window.
        XCTAssertThrowsError(try WindsurfProvider.parse(json(#"{"quotaUsage":{"weeklyResetAtUnix":0}}"#)))
    }

    func testKiroCredits() throws {
        let snapshot = try KiroProvider.parse(json(#"{"usageBreakdownList":[{"resourceType":"AGENTIC_REQUEST","currentUsageWithPrecision":1,"usageLimitWithPrecision":2},{"resourceType":"CREDIT","currentUsageWithPrecision":250.5,"usageLimitWithPrecision":1000,"nextDateReset":1800000000}]}"#))
        XCTAssertEqual(snapshot.windows.first?.usedPercent ?? 0, 25.05, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows.first?.resetsAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// A Builder ID sign-in: a token, no profile. Asked without one, at us-east-1.
    func testKiroWithoutAProfileAsksUsEast1() throws {
        let bare = try KiroProvider.request(profileJSON: nil)
        XCTAssertEqual(bare.url.absoluteString, "https://codewhisperer.us-east-1.amazonaws.com/")
        XCTAssertEqual(bare.body, "{}")
        // A profile's own region and ARN, as before.
        let arn = "arn:aws:codewhisperer:eu-central-1:123456789012:profile/ABC"
        let profiled = try KiroProvider.request(profileJSON: #"{"arn":"\#(arn)"}"#)
        XCTAssertEqual(profiled.url.absoluteString, "https://q.eu-central-1.amazonaws.com/")
        let sent = try JSONSerialization.jsonObject(with: Data(profiled.body.utf8)) as? [String: String]
        XCTAssertEqual(sent, ["profileArn": arn])
        // A profile that is there but not readable never falls back to another region.
        XCTAssertThrowsError(try KiroProvider.request(profileJSON: #"{"name":"x"}"#))
        XCTAssertThrowsError(try KiroProvider.request(profileJSON: #"{"arn":"arn:aws:codewhisperer:ap-south-9:1:profile/A"}"#))
        XCTAssertThrowsError(try KiroProvider.request(profileJSON: #"{"arn":"arn:aws:iam:us-east-1:1:profile/A"}"#))
    }

    /// A Google or GitHub sign-in keeps only `kirocli:social:token` (issue #12).
    func testKiroReadsASocialSignIn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("data.sqlite3").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE auth_kv (key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO auth_kv VALUES ('kirocli:social:token', '{"access_token":"social-token","provider":"Google"}');
            INSERT INTO auth_kv VALUES ('kirocli:other', '{"access_token":"ignored"}');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let records = KiroProvider.tokenRecords(inFile: path)
        XCTAssertEqual(Set(records.keys), ["kirocli:social:token"])
        XCTAssertEqual(KiroProvider.accessToken(records), "social-token")
    }

    /// With both kept, the Builder ID token comes first; a record without an
    /// access token is passed over.
    func testKiroTokenOrder() {
        let odic = #"{"access_token":"odic-token"}"#
        let social = #"{"access_token":"social-token"}"#
        XCTAssertEqual(KiroProvider.accessToken(["kirocli:odic:token": odic, "kirocli:social:token": social]), "odic-token")
        XCTAssertEqual(KiroProvider.accessToken(["kirocli:odic:token": #"{"refresh_token":"r"}"#, "kirocli:social:token": social]), "social-token")
        XCTAssertNil(KiroProvider.accessToken(["kirocli:social:token": #"{"access_token":""}"#]))
        XCTAssertNil(KiroProvider.accessToken([:]))
    }
}
