import XCTest
@testable import QuotaCore

/// Payload shapes after CodexBar's recorded responses for the same services
/// (ClinePass, Kilo, Zed and Warp fixtures).
final class EditorProvidersTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    // MARK: Cline

    func testClineWindowsFromUsageLimits() throws {
        let snapshot = try ClineProvider.parse(json(#"""
        {"data":{"limits":[
          {"type":"five_hour","percentUsed":12.5,"resetsAt":"2026-07-16T10:20:30Z"},
          {"type":"experimental_pool","percentUsed":77,"resetsAt":"2026-07-16T15:00:00Z"},
          {"type":"weekly","percentUsed":34,"resetsAt":"2026-07-20T00:00:00Z"},
          {"type":"monthly","percentUsed":56.75,"resetsAt":null}
        ]},"success":true}
        """#))
        XCTAssertEqual(snapshot.planName, "ClinePass")
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [12.5, 34, 56.75])
        XCTAssertEqual(snapshot.windows.map(\.windowSeconds), [18_000, 604_800, 2_592_000])
        XCTAssertEqual(snapshot.windows.first?.resetsAt, Dates.parseISO("2026-07-16T10:20:30Z"))
        XCTAssertNil(snapshot.windows.last?.resetsAt)
    }

    func testClineFailureOrNoLimits() {
        XCTAssertThrowsError(try ClineProvider.parse(json(#"{"success":false,"data":{"limits":[]}}"#))) { error in
            guard case ProviderError.badResponse = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try ClineProvider.parse(json(#"{"success":true,"data":{"limits":[]}}"#))) { error in
            guard case ProviderError.noPlan = error else { return XCTFail("\(error)") }
        }
    }

    func testClineSignInPrefersOAuthOverAKey() {
        let oauth = ClineProvider.parseSignIn(json(#"{"providers":{"cline":{"settings":{"apiKey":"key-1","auth":{"accessToken":"abc"}}}}}"#))
        XCTAssertEqual(oauth, ClineProvider.LocalSignIn(token: "workos:abc", isOAuth: true))
        let prefixed = ClineProvider.parseSignIn(json(#"{"providers":{"cline":{"settings":{"auth":{"accessToken":"workos:abc"}}}}}"#))
        XCTAssertEqual(prefixed?.token, "workos:abc")
        let key = ClineProvider.parseSignIn(json(#"{"providers":{"cline":{"settings":{"apiKey":"key-1"}}}}"#))
        XCTAssertEqual(key, ClineProvider.LocalSignIn(token: "key-1", isOAuth: false))
        XCTAssertNil(ClineProvider.parseSignIn(json(#"{"providers":{"anthropic":{"settings":{"apiKey":"x"}}}}"#)))
    }

    func testClineSettingsFileLocation() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertEqual(ClineProvider.settingsFile(home: home).path, "/Users/someone/.cline/data/settings/providers.json")
    }

    // MARK: Kilo

    func testKiloCreditBlocksAndPass() throws {
        let snapshot = try KiloProvider.parse(json(#"""
        [
          {"result":{"data":{"creditBlocks":[
            {"id":"cb-1","effective_date":"2026-02-01T00:00:00Z","expiry_date":null,"balance_mUsd":15000000,"amount_mUsd":19000000,"is_free":false},
            {"id":"cb-2","balance_mUsd":5000000,"amount_mUsd":5000000,"is_free":true}
          ],"totalBalance_mUsd":20000000,"autoTopUpEnabled":false}}},
          {"result":{"data":{"subscription":{"tier":"tier_19","currentPeriodUsageUsd":7.125,
            "currentPeriodBaseCreditsUsd":19.0,"currentPeriodBonusCreditsUsd":9.5,"nextBillingAt":"2026-03-28T04:00:00.000Z"}}}}
        ]
        """#))
        XCTAssertEqual(snapshot.planName, "Kilo Pass Starter")
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.windows[0].usedPercent ?? -1, 100 * 4 / 24, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? -1, 25, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].resetsAt, Dates.parseISO("2026-03-28T04:00:00.000Z"))
        XCTAssertEqual(snapshot.balance?.balances.first?.total ?? -1, 20, accuracy: 0.001)
        XCTAssertEqual(snapshot.balance?.representedWindowIDs, [snapshot.windows[0].id])
    }

    func testKiloZeroBalanceWithoutPass() throws {
        let snapshot = try KiloProvider.parse(json(#"""
        [
          {"result":{"data":{"json":{"creditBlocks":[],"totalBalance_mUsd":0}}}},
          {"result":{"data":{"json":{"subscription":null}}}}
        ]
        """#))
        XCTAssertNil(snapshot.planName)
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertNil(snapshot.windows[0].usedPercent)
        XCTAssertEqual(snapshot.balance?.balances.first?.total, 0)
    }

    func testKiloTierOnlyNamesThePlan() throws {
        let snapshot = try KiloProvider.parse(json(#"""
        [
          {"result":{"data":{"creditBlocks":[],"totalBalance_mUsd":0}}},
          {"result":{"data":{"subscription":{"tier":"tier_49"}}}}
        ]
        """#))
        XCTAssertEqual(snapshot.planName, "Kilo Pass Pro")
        XCTAssertEqual(snapshot.windows.count, 1)
    }

    func testKiloUnauthorizedProcedure() {
        let body = json(#"[{"error":{"json":{"message":"UNAUTHORIZED","code":-32001,"data":{"code":"UNAUTHORIZED","httpStatus":401}}}}]"#)
        XCTAssertThrowsError(try KiloProvider.parse(body)) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
    }

    func testKiloAuthFileAndBatchURL() {
        XCTAssertEqual(KiloProvider.parseAuthFile(json(#"{"kilo":{"type":"oauth","access":"tok"}}"#)), "tok")
        XCTAssertNil(KiloProvider.parseAuthFile(json(#"{"openai":{"access":"tok"}}"#)))
        XCTAssertEqual(KiloProvider.authFile(home: URL(fileURLWithPath: "/Users/someone")).path, "/Users/someone/.local/share/kilo/auth.json")
        let url = KiloProvider.batchURL
        XCTAssertEqual(url.path, "/api/trpc/user.getCreditBlocks,kiloPass.getState")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "batch" }?.value, "1")
        XCTAssertEqual(items.first { $0.name == "input" }?.value, #"{"0":{"json":null},"1":{"json":null}}"#)
    }

    // MARK: Zed

    func testZedEditorPlanWithLimitedPredictions() throws {
        let snapshot = try ZedProvider.parse(json(#"""
        {"user":{"id":42,"github_login":"octo","name":"Octo Cat"},"feature_flags":[],
         "plan":{"plan_v3":"zed_free","has_overdue_invoices":false,
           "usage":{"edit_predictions":{"used":500,"limit":{"limited":2000}}},
           "subscription_period":{"started_at":"2026-05-13T00:00:00Z","ended_at":"2026-06-13T00:00:00Z"}}}
        """#))
        XCTAssertEqual(snapshot.planName, "Zed Free")
        XCTAssertEqual(snapshot.account, "octo")
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertEqual(snapshot.windows[0].usedPercent, 25)
        XCTAssertEqual(snapshot.windows[0].resetsAt, Dates.parseISO("2026-06-13T00:00:00Z"))
    }

    func testZedEditorUnlimitedAndOverdue() throws {
        let snapshot = try ZedProvider.parse(json(#"""
        {"user":{"id":42,"github_login":"octo"},"plan":{"plan_v3":"zed_pro_trial","has_overdue_invoices":true,
          "usage":{"edit_predictions":{"used":0,"limit":"unlimited"}},"subscription_period":null}}
        """#))
        XCTAssertEqual(snapshot.planName, "Zed Pro Trial")
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertNil(snapshot.windows[0].usedPercent)
        XCTAssertNil(snapshot.windows[0].resetsAt)
    }

    func testZedBillingPageSpend() throws {
        let snapshot = try ZedProvider.parseBilling(json(#"""
        {"plan":"zed_pro","current_usage":{"token_spend":{"spend_in_cents":250,"limit_in_cents":1000},"edit_predictions":{"used":12,"limit":null}}}
        """#))
        XCTAssertEqual(snapshot.planName, "Zed Pro")
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertNil(snapshot.windows[0].usedPercent)
        XCTAssertEqual(snapshot.windows[1].usedPercent, 25)
    }

    func testZedMalformedIsBadResponse() {
        XCTAssertThrowsError(try ZedProvider.parse(json(#"{"plan":{"plan_v3":"zed_pro"}}"#))) { error in
            guard case ProviderError.badResponse = error else { return XCTFail("\(error)") }
        }
    }

    func testZedKeychainItemToSignIn() {
        let signIn = ZedProvider.signIn(account: "42", password: Data("token".utf8))
        XCTAssertEqual(signIn?.authorization, "42 token")
        XCTAssertNil(ZedProvider.signIn(account: "", password: Data("token".utf8)))
        XCTAssertNil(ZedProvider.signIn(account: "42", password: Data()))
    }

    // MARK: Warp

    func testWarpCreditsAndAddOns() throws {
        let now = Dates.parseISO("2026-02-20T00:00:00Z")!
        let snapshot = try WarpProvider.parse(json(#"""
        {"data":{"user":{"__typename":"UserOutput","user":{
          "requestLimitInfo":{"isUnlimited":false,"nextRefreshTime":"2026-02-28T19:16:33.462988Z","requestLimit":1500,"requestsUsedSinceLastRefresh":375},
          "bonusGrants":[{"requestCreditsGranted":20,"requestCreditsRemaining":10,"expiration":"2026-03-01T10:00:00Z"}],
          "workspaces":[{"bonusGrantsInfo":{"grants":[{"requestCreditsGranted":"15","requestCreditsRemaining":"5","expiration":"2026-03-15T10:00:00Z"}]}}]
        }}}}
        """#), now: now)
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.windows[0].usedPercent, 25)
        XCTAssertNotNil(snapshot.windows[0].resetsAt)
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? -1, 100 * 20 / 35, accuracy: 0.001)
        XCTAssertTrue(snapshot.windows[1].extra)
        XCTAssertNotNil(snapshot.windows[1].note)
    }

    func testWarpUnlimitedWithoutAddOns() throws {
        let snapshot = try WarpProvider.parse(json(#"""
        {"data":{"user":{"__typename":"UserOutput","user":{"requestLimitInfo":{"isUnlimited":true,"requestLimit":0,"requestsUsedSinceLastRefresh":0},"bonusGrants":[],"workspaces":[]}}}}
        """#))
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertNil(snapshot.windows[0].usedPercent)
    }

    func testWarpGraphQLErrors() {
        XCTAssertThrowsError(try WarpProvider.parse(json(#"{"errors":[{"message":"Unauthorized"}]}"#))) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try WarpProvider.parse(json(#"{"errors":[{"message":"Something broke"}]}"#))) { error in
            guard case ProviderError.badResponse = error else { return XCTFail("\(error)") }
        }
    }
}
