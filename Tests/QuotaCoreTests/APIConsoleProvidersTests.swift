import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// The API consoles' own cards: Claude Platform (platform.claude.com) and the
/// OpenAI API organization. Reply shapes follow steipete/CodexBar's
/// providers and fixtures; identifiers and amounts made up.
final class APIConsoleProvidersTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-11-07T12:00:00Z")!
    private func data(_ text: String) -> Data { Data(text.utf8) }
    private func seconds(_ iso: String) -> Int { Int(ISO8601DateFormatter().date(from: iso)!.timeIntervalSince1970) }

    // MARK: Claude Platform

    private let consoleCredits = """
    {"amount":18725,"currency":"USD","balance":{"money":null,"credits":{"amount_minor":18725,"exponent":2}},
     "promo_tranches":[
       {"name":"Launch credit","program_id":"promo","granted_amount_minor_units":1000,"remaining_amount_minor_units":1000,"expires_at":"2026-11-20T00:00:00Z"},
       {"name":"API credit (Max 20x)","program_id":"subscription_api_credit","granted_amount_minor_units":20000,"remaining_amount_minor_units":15000,"expires_at":"2026-12-01T00:00:00Z"},
       {"name":"API credit (Pro)","program_id":"subscription_api_credit","granted_amount_minor_units":5000,"remaining_amount_minor_units":0,"expires_at":"2026-11-30T00:00:00Z"},
       {"program_id":"promo","granted_amount_minor_units":500,"remaining_amount_minor_units":500,"expires_at":"2026-11-01T00:00:00Z"}],
     "tranches":[{"name":null,"program_id":"api_credits","granted_amount_minor_units":5000,"remaining_amount_minor_units":2500,"expires_at":null}]}
    """

    func testClaudePlatformBalanceGrantsAndSpend() throws {
        let snapshot = try ClaudePlatformProvider.parse(
            credits: data(consoleCredits),
            spend: data(#"{"amount":4321,"resets_at":"2026-12-01T00:00:00Z"}"#),
            organization: "Synthetic Org",
            now: now)
        XCTAssertEqual(snapshot.account, "Synthetic Org")
        let sheet = try XCTUnwrap(snapshot.balance)
        XCTAssertEqual(sheet.balances.first?.total, 187.25)
        XCTAssertEqual(sheet.balances.first?.paid, 25)
        XCTAssertEqual(sheet.balances.first?.granted, 160)
        XCTAssertEqual(sheet.representedWindowIDs.count, 1)

        let grants = snapshot.windows.filter { $0.credit != nil }
        XCTAssertEqual(grants.count, 3, "the spent and the expired grants are not rows")
        XCTAssertEqual(grants[0].title, L10n.t("Plan API credit", "订阅附送额度"), "the plan's grant comes first")
        XCTAssertEqual(grants[0].credit?.amount, "$150.00")
        XCTAssertEqual(grants[0].usedPercent ?? 0, 25, accuracy: 0.001)
        XCTAssertEqual(grants[0].credit?.expiresAt, ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z"))
        XCTAssertEqual(grants[1].title, "Launch credit")
        XCTAssertEqual(grants[2].title, L10n.t("Purchased credit", "购买的额度"))
        XCTAssertNil(grants[2].credit?.expiresAt)
        XCTAssertFalse(grants.contains { $0.extra }, "on its own card the grants are the card's own")

        let spend = try XCTUnwrap(snapshot.windows.first { $0.id == "console-spend" })
        XCTAssertEqual(spend.detail, "$43.21")
        XCTAssertEqual(spend.resetsAt, ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z"))
    }

    func testClaudePlatformKeepsTheBalanceWithoutSpend() throws {
        for spend in [nil, data(#"{"error":"x"}"#), data(#"{"amount":-5}"#)] {
            let snapshot = try ClaudePlatformProvider.parse(credits: data(consoleCredits), spend: spend, now: now)
            XCTAssertEqual(snapshot.balance?.balances.first?.total, 187.25)
            XCTAssertNil(snapshot.windows.first { $0.id == "console-spend" })
        }
    }

    func testClaudePlatformScalesByTheReportedExponent() throws {
        let body = """
        {"amount":1234500,"currency":"USD","balance":{"credits":{"exponent":4}},"promo_tranches":null,"tranches":[]}
        """
        let snapshot = try ClaudePlatformProvider.parse(credits: data(body), spend: data(#"{"amount":50000}"#), now: now)
        XCTAssertEqual(snapshot.balance?.balances.first?.total ?? 0, 123.45, accuracy: 0.0001)
        XCTAssertEqual(snapshot.windows.first { $0.id == "console-spend" }?.detail, "$5.00")
    }

    func testClaudePlatformRefusesWhatIsNotABalance() {
        XCTAssertThrowsError(try ClaudePlatformProvider.parse(credits: data(#"{"type":"error"}"#), now: now))
        XCTAssertThrowsError(try ClaudePlatformProvider.parse(credits: data(#"{"amount":100,"currency":"EUR"}"#), now: now))
        XCTAssertThrowsError(try ClaudePlatformProvider.parse(
            credits: data(#"{"amount":100,"balance":{"credits":{"exponent":9}}}"#), now: now))
    }

    func testClaudePlatformReadsAPastedCookie() {
        XCTAssertEqual(
            ClaudePlatformProvider.session(pasted: "Cookie: sessionKey=sk-ant-sid01-abc; anthropic-device-id=dev; other=x")?.cookies["sessionKey"],
            "sk-ant-sid01-abc")
        XCTAssertEqual(ClaudePlatformProvider.session(pasted: "sk-ant-sid01-bare")?.cookies["sessionKey"], "sk-ant-sid01-bare")
        let header = ClaudePlatformProvider.session(pasted: "sessionKey=a; junk=b")?.header
        XCTAssertEqual(header, "sessionKey=a", "only the cookies the Console needs are sent")
        XCTAssertNil(ClaudePlatformProvider.session(pasted: "lastActiveOrg=x"))
        XCTAssertNil(ClaudePlatformProvider.session(pasted: "  "))
    }

    // MARK: OpenAI API

    private func costsPage(_ days: [(String, Double)], more: Bool = false) -> Data {
        let buckets = days.map { day, value in
            let start = seconds("\(day)T00:00:00Z")
            return #"{"object":"bucket","start_time":\#(start),"end_time":\#(start + 86_400),"results":[{"object":"organization.costs.result","amount":{"value":\#(value),"currency":"usd"},"line_item":null,"project_id":null}]}"#
        }
        return data(#"{"object":"page","data":[\#(buckets.joined(separator: ","))],"has_more":\#(more),"next_page":\#(more ? "\"page_2\"" : "null")}"#)
    }

    private func completionsPage(_ days: [(String, Int, Int, Int)]) -> Data {
        let buckets = days.map { day, requests, input, output in
            let start = seconds("\(day)T00:00:00Z")
            return #"{"object":"bucket","start_time":\#(start),"end_time":\#(start + 86_400),"results":[{"object":"organization.usage.completions.result","input_tokens":\#(input),"output_tokens":\#(output),"input_cached_tokens":0,"num_model_requests":\#(requests),"model":null}]}"#
        }
        return data(#"{"object":"page","data":[\#(buckets.joined(separator: ","))],"has_more":false,"next_page":null}"#)
    }

    func testOpenAISpendByPeriodAndThisMonth() throws {
        let snapshot = try OpenAIAPIProvider.parse(
            costs: [
                costsPage([("2026-10-20", 10), ("2026-11-01", 2.5)], more: true),
                costsPage([("2026-11-05", 1.25), ("2026-11-07", 0.75)]),
            ],
            completions: [completionsPage([("2026-11-07", 12, 1000, 500), ("2026-11-05", 3, 100, 50)])],
            now: now)
        let sheet = try XCTUnwrap(snapshot.balance)
        XCTAssertEqual(sheet.usage[.today]?.costs.first?.amount ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(sheet.usage[.today]?.requests, 12)
        XCTAssertEqual(sheet.usage[.today]?.tokens, 1500)
        XCTAssertEqual(sheet.usage[.last7]?.costs.first?.amount ?? 0, 4.5, accuracy: 0.0001)
        XCTAssertEqual(sheet.usage[.last30]?.costs.first?.amount ?? 0, 14.5, accuracy: 0.0001)
        XCTAssertEqual(sheet.chart[.last7]?.count, 7)
        XCTAssertEqual(sheet.chart[.last30]?.count, 30)
        XCTAssertEqual(sheet.chart[.last7]?.last?.costs.first?.amount ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertTrue(sheet.balances.isEmpty, "an Admin key reads spend, not the balance")

        let month = try XCTUnwrap(snapshot.windows.first { $0.id == "openai-month-spend" })
        XCTAssertEqual(month.detail, "$4.50", "October's spend is not this month's")
        XCTAssertEqual(month.resetsAt, ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z"))
    }

    func testOpenAIWithoutCompletionsHasNoRequestCounts() throws {
        let snapshot = try OpenAIAPIProvider.parse(costs: [costsPage([("2026-11-07", 1)])], now: now)
        XCTAssertNil(snapshot.balance?.usage[.today]?.requests)
        XCTAssertNil(snapshot.balance?.keysNote)
    }

    func testOpenAICreditGrantsBalance() throws {
        let body = """
        {"object":"credit_summary","total_granted":266.0,"total_used":16.07,"total_available":249.93,
         "grants":{"object":"list","data":[
           {"object":"credit_grant","grant_amount":250.0,"used_amount":16.0,"effective_at":\(seconds("2026-10-14T00:00:00Z")),"expires_at":\(seconds("2026-11-14T14:30:01Z"))},
           {"object":"credit_grant","grant_amount":16.0,"used_amount":0.07,"effective_at":\(seconds("2026-01-01T00:00:00Z")),"expires_at":\(seconds("2027-01-01T00:00:00Z"))},
           {"object":"credit_grant","grant_amount":5.0,"used_amount":0,"effective_at":\(seconds("2025-01-01T00:00:00Z")),"expires_at":\(seconds("2026-01-01T00:00:00Z"))}]}}
        """
        let snapshot = try OpenAIAPIProvider.parse(costs: [], grants: data(body), now: now)
        let sheet = try XCTUnwrap(snapshot.balance)
        XCTAssertEqual(sheet.balances.first?.total ?? 0, 249.93, accuracy: 0.0001)
        XCTAssertEqual(sheet.representedWindowIDs.count, 1)
        XCTAssertTrue(sheet.usage.isEmpty)
        XCTAssertNotNil(sheet.keysNote, "says an Admin key would show spend")
        XCTAssertNil(snapshot.windows.first { $0.id == "openai-month-spend" })

        let expiring = try XCTUnwrap(snapshot.windows.first { $0.id == "openai-expiring-credit" })
        XCTAssertEqual(expiring.credit?.amount, "$234.00", "the soonest unexpired grant")
        XCTAssertEqual(expiring.credit?.expiresAt, ISO8601DateFormatter().date(from: "2026-11-14T14:30:01Z"))
    }

    func testOpenAIRefusesWhatIsNeither() {
        XCTAssertThrowsError(try OpenAIAPIProvider.parse(costs: [], grants: nil, now: now))
        XCTAssertThrowsError(try OpenAIAPIProvider.parse(costs: [data(#"{"error":{"message":"x"}}"#)], now: now))
        XCTAssertThrowsError(try OpenAIAPIProvider.parse(costs: [], grants: data(#"{"error":"x"}"#), now: now))
    }
}
