import XCTest
@testable import QuotaCore

/// JetBrains AI, Augment, Amp and Factory Droid. Payload shapes after
/// CodexBar's (MIT) recorded responses and fixtures for the same services;
/// identifiers are made up.
final class AgentProvidersTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    private func utc(_ text: String) -> Date { Dates.parseISO(text)! }

    private func local(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss,SSS"
        return formatter.date(from: text)!
    }

    // MARK: JetBrains AI

    func testJetBrainsQuotaFileReadsTheMonthlyTariffAndTopUps() throws {
        let quotaInfo = [
            "{&#10;  &quot;type&quot;: &quot;Available&quot;,",
            "&#10;  &quot;current&quot;: &quot;346495.294&quot;,",
            "&#10;  &quot;maximum&quot;: &quot;6489986.397&quot;,",
            "&#10;  &quot;until&quot;: &quot;2028-09-22T21:00:00Z&quot;,",
            "&#10;  &quot;tariffQuota&quot;: {&quot;current&quot;: &quot;346495.294&quot;, &quot;maximum&quot;: &quot;1000000&quot;, &quot;available&quot;: &quot;653504.706&quot;},",
            "&#10;  &quot;topUpQuota&quot;: {&quot;current&quot;: &quot;0&quot;, &quot;maximum&quot;: &quot;5489986.397&quot;, &quot;available&quot;: &quot;5489986.397&quot;}",
            "&#10;}",
        ].joined()
        let nextRefill = "{&quot;type&quot;: &quot;Known&quot;, &quot;next&quot;: &quot;2026-11-10T17:00:32.124Z&quot;, &quot;tariff&quot;: {&quot;amount&quot;: &quot;1000000&quot;, &quot;duration&quot;: &quot;PT720H&quot;}}"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <application>
          <component name="AIAssistantQuotaManager2">
            <option
              name="quotaInfo"
              value="\(quotaInfo)" />
            <option name="nextRefill" value="\(nextRefill)" />
          </component>
        </application>
        """
        let snapshot = try JetBrainsProvider.parse(Data(xml.utf8))
        let monthly = try XCTUnwrap(snapshot.windows.first)
        // The month's 10 credits, not the total with the top-ups in it.
        XCTAssertEqual(try XCTUnwrap(monthly.usedPercent), 34.65, accuracy: 0.01)
        XCTAssertEqual(monthly.resetsAt, utc("2026-11-10T17:00:32.124Z"))
        XCTAssertTrue(monthly.detail?.contains("6.54") == true)
        let topUp = try XCTUnwrap(snapshot.windows.first { $0.id == "jetbrains-top-up" })
        XCTAssertTrue(topUp.extra)
        XCTAssertNil(topUp.usedPercent)
        XCTAssertTrue(topUp.credit?.amount.contains("54.9") == true)
    }

    func testJetBrainsQuotaFileWithoutATariffUsesTheTopLevel() throws {
        let xml = """
        <application><component name="AIAssistantQuotaManager2">
          <option name="quotaInfo" value="{&quot;current&quot;:&quot;25000&quot;,&quot;maximum&quot;:&quot;100000&quot;}" />
        </component></application>
        """
        let snapshot = try JetBrainsProvider.parse(Data(xml.utf8))
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [25])
        XCTAssertNil(snapshot.windows.first?.resetsAt)
    }

    func testJetBrainsQuotaFileWithNoQuotaIsABadResponse() {
        let xml = #"<application><component name="AIAssistantQuotaManager2"></component></application>"#
        XCTAssertThrowsError(try JetBrainsProvider.parse(Data(xml.utf8)))
    }

    static let legacyQuota =
        "2026-10-05 15:27:49,811 [   8326]   INFO - #c.i.m.l.c.q.QuotaManager2Impl - New quota state is: "
            + "Available(current=346495.294, maximum=6489986.397, until=2028-09-22T21:00:00Z, "
            + "tariffQuota=QuotaDetails(current=346495.294, maximum=1000000, available=653504.706), "
            + "topUpQuota=QuotaDetails(current=0, maximum=5489986.397, available=5489986.397))"
    static let legacyRefill =
        "2026-10-05 15:21:27,386 [2707002]   INFO - #c.i.m.l.c.q.QuotaManager2Impl - New quota refill state is: "
            + "Known(next=2026-10-11T17:00:30.231Z, tariff=QuotaRefillInfoTariff(amount=1000000, duration=30d))"
    static let olderQuota =
        "2026-10-05 15:06:48,538 [1828154]   INFO - #c.i.m.l.c.q.QuotaManager2Impl - New quota state is: "
            + "Available(current=300000, maximum=6489986.397, until=2028-09-22T21:00:00Z, "
            + "tariffQuota=QuotaDetails(current=300000, maximum=1000000, available=700000))"

    func testJetBrainsLogGivesTheLatestQuotaWithTheLastRefill() throws {
        let log = [Self.olderQuota, Self.legacyRefill, Self.legacyQuota, ""].joined(separator: "\n")
        let entry = try XCTUnwrap(JetBrainsProvider.latestLogEntry(in: log))
        XCTAssertEqual(entry.timestamp, local("2026-10-05 15:27:49,811"))
        XCTAssertEqual(entry.quota.used, 346495.294)
        XCTAssertEqual(entry.quota.maximum, 1_000_000)
        XCTAssertEqual(entry.quota.topUpAvailable, 5489986.397)
        XCTAssertEqual(entry.refill, utc("2026-10-11T17:00:30.231Z"))
    }

    func testJetBrainsLogReadsTheNewerJbaiLayout() throws {
        let quota = "2026-10-12 04:47:42,704 [  28196]   INFO - #c.i.m.l.c.q.QuotaManager2Impl - New quota state is: "
            + "Available(quota=JbaiQuota(license=TESTLICENSE, current=16966.18, maximum=6489986.397, "
            + "quotaID=JbaiQuotaId(quotaId=TESTLICENSE, userId=null), until=2028-09-22T21:00:00Z, "
            + "tariffQuota=Details(current=16966.18, maximum=1000000, available=983033.82), "
            + "topUpQuota=Details(current=0, maximum=5489986.397, available=5489986.397)))"
        let refill = "2026-10-12 04:47:51,747 [  37239]   INFO - #c.i.m.l.c.q.QuotaManager2Impl - New quota refill state is: "
            + "Known(refill=JbaiQuotaRefill(tariff=JbaiQuotaTariff(amount=1000000, period=30d), "
            + "next=2026-11-10T17:00:32.124Z, last=2026-10-11T17:00:32.124Z))"
        let entry = try XCTUnwrap(JetBrainsProvider.latestLogEntry(in: [quota, refill].joined(separator: "\n")))
        XCTAssertEqual(entry.quota.used, 16966.18)
        XCTAssertEqual(entry.quota.available, 983033.82)
        XCTAssertEqual(entry.refill, utc("2026-11-10T17:00:32.124Z"))
        let snapshot = JetBrainsProvider.snapshot(entry.quota, refill: entry.refill)
        XCTAssertEqual(try XCTUnwrap(snapshot.windows.first?.usedPercent), 1.70, accuracy: 0.01)
    }

    /// After the move to Air, Junie relays the quota and AI Assistant logs
    /// that it is turned off; the latter says nothing about the account.
    func testJetBrainsLogReadsJunieAndSkipsTheDisabledAssistant() throws {
        let junie = "2026-10-12 04:47:16,090 [  67837]   INFO - #c.i.m.l.a.m.AiaActivationTransmitter - "
            + "Received message from junie: quota_update:{\"license\":\"TESTLICENSE\","
            + "\"current\":{\"amount\":\"16966.18\"},\"maximum\":{\"amount\":\"6489986.397\"},"
            + "\"until\":1853269200000,\"quotaID\":{\"quotaId\":\"TESTLICENSE\"},"
            + "\"tariffQuota\":{\"current\":{\"amount\":\"16966.18\"},\"maximum\":{\"amount\":\"1000000.0\"},"
            + "\"available\":{\"amount\":\"983033.82\"}},"
            + "\"topUpQuota\":{\"current\":{\"amount\":\"0.0\"},\"maximum\":{\"amount\":\"5489986.397\"},"
            + "\"available\":{\"amount\":\"5489986.397\"}}}"
        let disabled = "2026-10-12 04:51:43,486 [ 335233]   INFO - #c.i.m.l.c.q.QuotaManager2Impl - New quota state is: "
            + "Error(exception=com.intellij.ml.llm.core.AIAssistantForbiddenException: Usage of AI Assistant is "
            + "prohibited by machine-wide settings (AirMigration))"
        let entry = try XCTUnwrap(JetBrainsProvider.latestLogEntry(in: [Self.olderQuota, junie, disabled].joined(separator: "\n")))
        XCTAssertEqual(entry.timestamp, local("2026-10-12 04:47:16,090"))
        XCTAssertEqual(entry.quota.used, 16966.18)
        XCTAssertEqual(entry.quota.until, Date(timeIntervalSince1970: 1_853_269_200))
    }

    func testJetBrainsUnreadableLatestStateDoesNotBringBackAnOlderOne() {
        let unknown = "2026-10-05 15:40:00,000 [9000]   INFO - #c.i.m.l.c.q.QuotaManager2Impl - New quota state is: Unknown"
        XCTAssertNil(JetBrainsProvider.latestLogEntry(in: [Self.legacyQuota, unknown].joined(separator: "\n")))
    }

    // MARK: Augment

    func testAugmentCreditsWithSubscription() throws {
        let credits = json(#"{"usageUnitsRemaining":319054,"usageUnitsConsumedThisBillingCycle":130946,"usageUnitsAvailable":450000,"usageBalanceStatus":"ok"}"#)
        let subscription = json(#"{"planName":"Max Plan","billingPeriodEnd":"2026-12-09T00:00:00Z","email":"dev@example.test","organization":"Example"}"#)
        let snapshot = try AugmentProvider.parse(credits: credits, subscription: subscription)
        XCTAssertEqual(snapshot.planName, "Max Plan")
        XCTAssertEqual(snapshot.account, "dev@example.test")
        let window = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(try XCTUnwrap(window.usedPercent), 29.10, accuracy: 0.01)
        XCTAssertEqual(window.resetsAt, utc("2026-12-09T00:00:00Z"))
        XCTAssertTrue(window.detail?.contains("319,054") == true)
    }

    func testAugmentCreditsWithoutAnAvailableFigureAddUpTheTwo() throws {
        let snapshot = try AugmentProvider.parse(credits: json(#"{"usageUnitsRemaining":750,"usageUnitsConsumedThisBillingCycle":250}"#))
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 25)
        XCTAssertNil(snapshot.planName)
    }

    func testAugmentCLIOlderLayout() throws {
        let output = """
        Max Plan 450,000 credits / month
        11,657 remaining · 953,170 / 964,827 credits used
        2 days remaining in this billing cycle (ends 1/8/2026)
        """
        let snapshot = try AugmentProvider.parseCLI(output)
        XCTAssertEqual(snapshot.planName, "Max Plan")
        let window = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(try XCTUnwrap(window.usedPercent), 953_170.0 / 964_827 * 100, accuracy: 0.001)
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: try XCTUnwrap(window.resetsAt))
        XCTAssertEqual([day.year, day.month, day.day], [2026, 1, 8])
    }

    func testAugmentCLICurrentLayout() throws {
        let output = """
        319,054 credits remaining                     Max Plan
        450,000 credits / month
        9 days remaining in this billing cycle (ends 6/9/2026)
        """
        let snapshot = try AugmentProvider.parseCLI(output)
        XCTAssertEqual(snapshot.planName, "Max Plan")
        XCTAssertEqual(try XCTUnwrap(snapshot.windows.first?.usedPercent), 130_946.0 / 450_000 * 100, accuracy: 0.001)
    }

    func testAugmentCLISignedOutIsUnauthorized() {
        XCTAssertThrowsError(try AugmentProvider.parseCLI("Authentication failed. Run 'auggie login' to sign in.")) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: Amp

    func testAmpTierUsesTheDollarsAndOrbHours() throws {
        let now = utc("2026-09-16T12:00:00Z")
        let text = """
        Signed in as user@example.com
        Amp Megawatt Tier: agent usage $18.57 of $20 remaining (93%), \
        orb usage 732.8h of 750h a1.small orb hours remaining (98%) - \
        period 2026-09-13 to 2026-10-13, resets upon renewal in 27 days
        Individual credits: $20 remaining (replenishes automatically) - https://ampcode.com/settings
        """
        let body = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["displayText": text]])
        let snapshot = try AmpProvider.parseAPI(body, now: now)
        XCTAssertEqual(snapshot.planName, "Megawatt")
        XCTAssertEqual(snapshot.account, "user@example.com")
        let agent = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(try XCTUnwrap(agent.usedPercent), 7.15, accuracy: 0.0001)
        XCTAssertEqual(agent.resetsAt, utc("2026-10-13T00:00:00Z"))
        XCTAssertEqual(agent.windowSeconds, 30 * 86_400)
        let orb = snapshot.windows[1]
        XCTAssertEqual(try XCTUnwrap(orb.usedPercent), (750 - 732.8) / 750 * 100, accuracy: 0.0001)
        XCTAssertTrue(orb.detail?.contains("732h") == true)
        let credits = try XCTUnwrap(snapshot.windows.first { $0.id == "amp-individual" })
        XCTAssertEqual(credits.credit?.amount, "$20.00")
        XCTAssertTrue(credits.extra)
    }

    /// CodexBar's monthly-subscription fixture.
    func testAmpSubscriptionWithFreeAllowanceAndBalances() throws {
        let now = utc("2026-09-16T12:00:00Z")
        let text = """
        Signed in as fixture@example.test (example)
        Amp Free: 61% remaining today (resets daily) - https://ampcode.com/settings#amp-free
        Subscription Gigawatt: 73% other usage and 91% orb usage remaining - resets upon renewal in 1 month
        Individual credits: $17.23 remaining (set up auto-reload to avoid running out) - https://ampcode.com/settings
        Workspace meow: $5.33 remaining (set up auto-reload to avoid running out) - https://ampcode.com/workspaces/meow
        """
        let snapshot = try AmpProvider.parse(displayText: text, now: now)
        XCTAssertEqual(snapshot.planName, "Gigawatt")
        XCTAssertEqual(snapshot.account, "fixture@example.test")
        XCTAssertEqual(snapshot.windows.prefix(3).map(\.usedPercent), [27, 9, 39])
        XCTAssertEqual(snapshot.windows[0].resetsAt, Calendar(identifier: .gregorian).date(byAdding: .month, value: 1, to: now))
        // 8 pm in New York on 16 September is midnight UTC.
        XCTAssertEqual(snapshot.windows[2].resetsAt, utc("2026-09-17T00:00:00Z"))
        XCTAssertEqual(snapshot.windows.first { $0.id == "amp-workspace-meow" }?.credit?.amount, "$5.33")
        XCTAssertEqual(snapshot.windows.first { $0.id == "amp-individual" }?.credit?.amount, "$17.23")
    }

    func testAmpFreeDollarsRefillByTheHour() throws {
        let now = utc("2026-09-16T12:00:00Z")
        let text = "\u{1B}[2mSigned in as cli@example.com (team)\u{1B}[0m\nAmp Free: $6/$10 remaining (replenishes +$0.5/hour)"
        let snapshot = try AmpProvider.parse(displayText: text, now: now)
        XCTAssertEqual(snapshot.planName, "Amp Free")
        XCTAssertEqual(snapshot.account, "cli@example.com")
        let free = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(free.usedPercent, 40)
        XCTAssertEqual(free.resetsAt, now.addingTimeInterval(8 * 3600))
        XCTAssertEqual(free.windowSeconds, 20 * 3600)
    }

    func testAmpEnterpriseWorkspaceHasNoFigure() throws {
        let snapshot = try AmpProvider.parse(displayText: "Signed in as a@example.test\nWorkspace Acme: usage paid by your enterprise")
        XCTAssertEqual(snapshot.planName, "Enterprise")
        XCTAssertNil(snapshot.windows.first?.usedPercent)
        XCTAssertNotNil(snapshot.windows.first?.detail)
    }

    func testAmpRefusedTokenIsUnauthorized() {
        XCTAssertThrowsError(try AmpProvider.parseAPI(json(#"{"ok":false,"error":{"code":"auth-required","message":"Sign in"}}"#))) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
    }

    func testAmpSettingsPageFreeTier() throws {
        let now = utc("2026-09-16T12:00:00Z")
        let html = #"<script>self.__data={user:{},freeTierUsage:{quota:1000,used:250,hourlyReplenishment:41.67,windowHours:24}}</script>"#
        let snapshot = try AmpProvider.parse(html: html, now: now)
        let free = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(free.usedPercent, 25)
        XCTAssertEqual(free.windowSeconds, 86_400)
        XCTAssertNotNil(free.resetsAt)
        XCTAssertThrowsError(try AmpProvider.parse(html: "<a href=\"/login\">Log in</a>")) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
    }

    func testAmpTellsATokenFromACookie() {
        XCTAssertEqual(AmpProvider.pasted("sgamp_user_0123456789"), .token("sgamp_user_0123456789"))
        XCTAssertEqual(AmpProvider.pasted("Bearer sgamp_user_0123456789"), .token("sgamp_user_0123456789"))
        XCTAssertEqual(AmpProvider.pasted("Cookie: _ga=1; session=abc.def"), .cookie("session=abc.def"))
        XCTAssertNil(AmpProvider.pasted("_ga=1; other=2"))
    }

    // MARK: Factory Droid

    func testFactoryTokenRateLimitsWithCoreAndExtraUsage() throws {
        let now = utc("2026-11-29T12:00:00Z")
        let auth = json(#"{"organization":{"id":"org_1","name":"Example Org","subscription":{"factoryTier":"team","orbSubscription":{"plan":{"name":"Pro","id":"plan_1"},"status":"active"}}},"userProfile":{"id":"user_1","email":"dev@example.test"}}"#)
        let limits = json("""
        {"usesTokenRateLimitsBilling":true,"extraUsageBalanceCents":1250,"overagePreference":"extra-usage","extraUsageAllowed":true,
         "limits":{"standard":{"fiveHour":{"usedPercent":42.5,"secondsRemaining":3600},
                               "weekly":{"usedPercent":12,"windowEnd":"2026-12-03T00:00:00Z"},
                               "monthly":{"usedPercent":5,"windowEnd":1798761600000}},
                   "core":{"fiveHour":{"usedPercent":0},"weekly":{"usedPercent":0},"monthly":{"usedPercent":0}}}}
        """)
        let snapshot = try FactoryProvider.parse(auth: auth, limits: limits, usage: nil, now: now)
        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.account, "Example Org")
        XCTAssertEqual(snapshot.windows.prefix(3).map(\.usedPercent), [42.5, 12, 5])
        XCTAssertEqual(snapshot.windows[0].resetsAt, now.addingTimeInterval(3600))
        XCTAssertEqual(snapshot.windows[0].windowSeconds, 18_000)
        XCTAssertEqual(snapshot.windows[1].resetsAt, utc("2026-12-03T00:00:00Z"))
        XCTAssertEqual(snapshot.windows[2].resetsAt, Date(timeIntervalSince1970: 1_798_761_600))
        // An untouched Core pool is left out; the extra balance is a credit.
        XCTAssertFalse(snapshot.windows.contains { $0.scope == "Core" })
        XCTAssertEqual(snapshot.windows.first { $0.id == "factory-extra-usage" }?.credit?.amount, "$12.50")
    }

    func testFactoryRunOutWindowReadsAsReset() throws {
        let now = utc("2026-11-29T12:00:00Z")
        let limits = json(#"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"fiveHour":{"usedPercent":80,"windowEnd":"2026-11-29T10:00:00Z"},"weekly":{"usedPercent":30,"windowEnd":"2026-12-01T00:00:00Z"},"monthly":{"usedPercent":10}},"core":{"fiveHour":{"usedPercent":15,"secondsRemaining":600},"weekly":{"usedPercent":3},"monthly":{"usedPercent":1}}}}"#)
        let snapshot = try FactoryProvider.parse(auth: nil, limits: limits, usage: nil, now: now)
        XCTAssertEqual(snapshot.windows[0].usedPercent, 0)
        XCTAssertNil(snapshot.windows[0].resetsAt)
        XCTAssertEqual(snapshot.windows.filter { $0.scope == "Core" }.map(\.usedPercent), [15, 3, 1])
    }

    func testFactoryStandardAndPremiumAllowances() throws {
        let auth = json(#"{"organization":{"name":"Solo","subscription":{"factoryTier":"enterprise"}}}"#)
        let usage = json(#"{"usage":{"startDate":1763164800000,"endDate":1765756800000,"standard":{"userTokens":5000000,"orgTotalTokensUsed":5000000,"totalAllowance":20000000,"usedRatio":0.25},"premium":{"userTokens":100000,"totalAllowance":0,"usedRatio":0}},"source":"cache","userId":"user_1"}"#)
        let snapshot = try FactoryProvider.parse(auth: auth, limits: nil, usage: usage)
        XCTAssertEqual(snapshot.planName, "Enterprise")
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.windows[0].usedPercent, 25)
        XCTAssertEqual(snapshot.windows[0].resetsAt, Date(timeIntervalSince1970: 1_765_756_800))
        XCTAssertEqual(snapshot.windows[0].detail, "5,000,000 / 20,000,000")
        // No allowance, but the server's ratio still stands.
        XCTAssertEqual(snapshot.windows[1].usedPercent, 0)
    }

    func testFactoryUntrustedZeroRatioFallsBackToTheTokens() throws {
        let usage = json(#"{"usage":{"standard":{"userTokens":1000,"totalAllowance":4000,"usedRatio":0}}}"#)
        let snapshot = try FactoryProvider.parse(auth: nil, limits: nil, usage: usage)
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [25])
    }

    func testFactoryUnlimitedAllowanceShowsTokensOnly() throws {
        let usage = json(#"{"usage":{"standard":{"userTokens":123456,"totalAllowance":9000000000000}}}"#)
        let window = try XCTUnwrap(FactoryProvider.parse(auth: nil, limits: nil, usage: usage).windows.first)
        XCTAssertNil(window.usedPercent)
        XCTAssertTrue(window.detail?.contains("123,456") == true)
    }

    func testFactoryPastedCredentials() {
        XCTAssertEqual(FactoryProvider.credentials("fk-0123456789abcdef"), .init(bearer: "fk-0123456789abcdef"))
        XCTAssertEqual(FactoryProvider.credentials("Authorization: Bearer eyJ.a.b"), .init(bearer: "eyJ.a.b"))
        XCTAssertEqual(FactoryProvider.credentials("Cookie: wos-session=s1; access-token=eyJ.c.d"),
                       .init(cookie: "wos-session=s1; access-token=eyJ.c.d", bearer: "eyJ.c.d"))
        XCTAssertEqual(FactoryProvider.credentials("wos-session=s1"), .init(cookie: "wos-session=s1"))
        XCTAssertNil(FactoryProvider.credentials("   "))
    }

    func testFactoryDotEnv() {
        XCTAssertEqual(FactoryProvider.apiKey(fromDotEnv: "# key\nOTHER=1\nexport FACTORY_API_KEY=\"fk-abc\"\n"), "fk-abc")
        XCTAssertEqual(FactoryProvider.apiKey(fromDotEnv: "FACTORY_API_KEY = fk-xyz"), "fk-xyz")
        XCTAssertNil(FactoryProvider.apiKey(fromDotEnv: "FACTORY_API_KEY="))
    }

    func testFactoryUserFromTheJWTSubject() {
        // {"sub":"user_9"}
        let token = "eyJhbGciOiJub25lIn0.eyJzdWIiOiJ1c2VyXzkifQ.sig"
        XCTAssertEqual(FactoryProvider.userID(auth: json("{}"), bearer: token), "user_9")
        XCTAssertEqual(FactoryProvider.userID(auth: json(#"{"userProfile":{"id":"user_1"}}"#), bearer: token), "user_1")
    }
}
