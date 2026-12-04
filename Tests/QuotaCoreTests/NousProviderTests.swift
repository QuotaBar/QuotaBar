import XCTest
@testable import QuotaCore

/// Shapes from CodexBar's Nous tests and PR #5241 (a live Ultra account);
/// no Nous account on this Mac, so these pin the parser, not the wire.
final class NousProviderTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    func testUsageWindowsBecomeDailyWeeklyMonthly() throws {
        let snapshot = try NousProvider.parse(json("""
        {"subscription":{"plan":"Ultra","monthly_credits":0,"credits_remaining":0},
         "paid_service_access":{"total_usable_credits":12.5},
         "user":{"email":"a@b.c"},
         "usage_window":{"gauges":[
           {"id":"week","scope":"all","label":"This week","used_bp":3915,"resets_at_ms":1796485692221},
           {"id":"day","scope":"all","used_bp":120,"resets_at_ms":1796000000000},
           {"id":"month","scope":"all","used_bp":800},
           {"id":"top_tier","scope":"top_tier","used_bp":10000}]}}
        """))
        XCTAssertEqual(snapshot.planName, "Ultra")
        XCTAssertEqual(snapshot.account, "a@b.c")
        let bars = snapshot.windows.filter { !$0.extra }
        XCTAssertEqual(bars.map(\.windowSeconds), [86_400, 604_800, 2_592_000, nil])
        XCTAssertEqual(bars.map(\.usedPercent), [1.2, 39.15, 8, 100])
        XCTAssertEqual(bars[1].resetsAt, Date(timeIntervalSince1970: 1_796_485_692.221))
        XCTAssertEqual(bars[3].id, "nous-top_tier")
        // A zero legacy grant is not a bar, and does not read as "$0.00 left".
        XCTAssertFalse(snapshot.windows.contains { $0.title.contains("Monthly credits") || $0.title.contains("每月额度") })
        XCTAssertEqual(snapshot.windows.first { $0.id == "nous-total" }?.credit?.amount, "$12.50")
    }

    func testGaugesThatBreakHermesRulesAreLeftOut() {
        let windows = NousProvider.gaugeWindows([
            "gauges": [
                ["id": "day", "scope": "all", "used_bp": 50.5],
                ["id": "week", "scope": "all", "used_bp": 10_001],
                ["id": "month", "scope": "org", "used_bp": 10],
                ["id": "day", "scope": "all", "used_bp": 100],
                ["id": "day", "scope": "all", "used_bp": 200],
                ["id": "week", "scope": "all", "used_bp": true],
            ] as [Any],
        ])
        XCTAssertEqual(windows.map(\.usedPercent), [1], "the first good day, once; fractional, out of range, unknown scope and a bool dropped")
    }

    func testOlderPlansShowTheMonthlyGrant() throws {
        let snapshot = try NousProvider.parse(json("""
        {"subscription":{"plan":"Pro","monthly_credits":"20","credits_remaining":5,"current_period_end":"2026-12-31T00:00:00Z"},
         "purchased_credits_remaining":3}
        """))
        let bar = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(bar.usedPercent, 75)
        XCTAssertEqual(bar.windowSeconds, 2_592_000)
        XCTAssertNotNil(bar.resetsAt)
        XCTAssertEqual(snapshot.windows.first { $0.id == "nous-top-up" }?.credit?.amount, "$3.00")
    }

    func testEmptyBalancesAreLeftOut() throws {
        let snapshot = try NousProvider.parse(json("""
        {"subscription":{"plan":"Ultra","rollover_credits":0},
         "purchased_credits_remaining":0,
         "paid_service_access":{"total_usable_credits":0,"purchased_credits_remaining":0},
         "usage_window":{"gauges":[{"id":"week","scope":"all","used_bp":100}]}}
        """))
        XCTAssertEqual(snapshot.windows.filter(\.extra).count, 0, "no top-up, rollover or total row reads $0.00")
        XCTAssertEqual(snapshot.windows.count, 1)
    }

    func testNothingToShowIsABadResponse() {
        XCTAssertThrowsError(try NousProvider.parse(json(#"{"subscription":{},"usage_window":null}"#)))
        XCTAssertThrowsError(try NousProvider.parse(json(#"{"error":"nope"}"#)))
    }

    func testHermesAuthFileShapes() {
        let providers = NousProvider.stored(json(#"{"providers":{"nous":{"access_token":"t1","portal_base_url":"https://portal.nousresearch.com","expires_at":"2026-12-02T20:00:00Z"}}}"#))
        XCTAssertEqual(providers?.token, "t1")
        XCTAssertNotNil(providers?.expiresAt)
        let pool = NousProvider.stored(json("""
        {"credential_pool":{"nous":[
          {"access_token":"old","agent_key_expires_at":"2026-12-01T00:00:00Z","priority":0},
          {"access_token":"new","agent_key_expires_at":"2026-12-03T00:00:00Z","priority":5}]}}
        """))
        XCTAssertEqual(pool?.token, "new")
        XCTAssertEqual(NousProvider.stored(json(#"{"access_token":"bare"}"#))?.token, "bare")
        XCTAssertNil(NousProvider.stored(json(#"{"providers":{}}"#)))
    }

    func testTheTokenGoesOnlyToNousOverHTTPS() {
        XCTAssertEqual(NousProvider.portal([:], saved: "https://preview.nousresearch.com/").absoluteString, "https://preview.nousresearch.com")
        XCTAssertEqual(NousProvider.portal([:], saved: "https://evil.example.com"), NousProvider.defaultPortal)
        XCTAssertEqual(NousProvider.portal([:], saved: "http://portal.nousresearch.com"), NousProvider.defaultPortal)
        XCTAssertEqual(NousProvider.portal([:], saved: "https://nousresearch.com.evil.io"), NousProvider.defaultPortal)
        XCTAssertEqual(NousProvider.portal(["NOUS_PORTAL_BASE_URL": "https://staging.example.org"], saved: nil).host, "staging.example.org")
        XCTAssertEqual(NousProvider.portal(["NOUS_PORTAL_BASE_URL": "http://localhost:3000"], saved: nil), NousProvider.defaultPortal)
    }

    func testLookupOrderAndExpiry() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("shared"), withIntermediateDirectories: true)
        let env = ["HERMES_HOME": home.path]
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(NousProvider.lookup(pasted: nil, environment: env, now: now), .none)

        try json(#"{"providers":{"nous":{"access_token":"stale","expires_at":"2020-01-01T00:00:00Z"}}}"#)
            .write(to: home.appendingPathComponent("auth.json"))
        XCTAssertEqual(NousProvider.lookup(pasted: nil, environment: env, now: now), .expired(home.appendingPathComponent("auth.json").path))

        try json(#"{"access_token":"fresh","expires_at":"2030-01-01T00:00:00Z"}"#)
            .write(to: home.appendingPathComponent("shared/nous_auth.json"))
        guard case let .found(found) = NousProvider.lookup(pasted: nil, environment: env, now: now) else { return XCTFail() }
        XCTAssertEqual(found.token, "fresh")

        guard case let .found(pasted) = NousProvider.lookup(pasted: "Authorization: Bearer abc.def", environment: env, now: now) else { return XCTFail() }
        XCTAssertEqual(pasted.token, "abc.def")
        XCTAssertNil(pasted.file)
    }
}
