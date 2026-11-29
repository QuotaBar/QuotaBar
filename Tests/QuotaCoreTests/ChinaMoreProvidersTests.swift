import XCTest
@testable import QuotaCore
import QuotaModel

/// Payload shapes after CodexBar's fixtures and documented replies for the
/// same endpoints (Trae CN entitlements; SiliconFlow user info and wallet).
final class ChinaMoreProvidersTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    // MARK: Trae CN

    func testTraeCreditsAcrossPacksWithThePlanFromTheMembershipPack() throws {
        let body = json(#"""
        {"is_credits_billing":true,"usage_summary":{"total_amount":10000,"consumed_amount":2000},
        "user_entitlement_pack_list":[
          {"group_type":0,"status":1,"display_desc":"Pro","expire_time":2000000000,"next_billing_time":1900000000},
          {"group_type":4,"status":1,"expire_time":1850000000}]}
        """#)
        let snapshot = try TraeCNProvider.parse(body, account: "dev@example.com")
        XCTAssertEqual(snapshot.planName, "Pro")
        XCTAssertEqual(snapshot.account, "dev@example.com")
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertEqual(snapshot.windows[0].usedPercent, 20)
        // Packs expire on their own dates: no single reset is invented.
        XCTAssertNil(snapshot.windows[0].resetsAt)
        XCTAssertTrue(snapshot.windows[0].detail?.contains("2000 / 10000") == true)
        XCTAssertTrue(snapshot.windows[0].detail?.contains("8000") == true)
    }

    func testTraeFractionalCreditsShowTwoPlaces() throws {
        let body = json(#"{"is_credits_billing":true,"usage_summary":{"total_amount":16400,"consumed_amount":5677.34}}"#)
        let detail = try TraeCNProvider.parse(body).windows.first?.detail ?? ""
        XCTAssertTrue(detail.contains("5677.34 / 16400.00"), detail)
        XCTAssertTrue(detail.contains("10722.66"), detail)
    }

    func testTraeZeroAllowanceHasNoPercentage() throws {
        let body = json(#"{"is_credits_billing":true,"usage_summary":{"total_amount":0,"consumed_amount":0}}"#)
        let window = try XCTUnwrap(TraeCNProvider.parse(body).windows.first)
        XCTAssertNil(window.usedPercent)
        XCTAssertTrue(window.detail?.contains("0 / 0") == true)
    }

    func testTraeMissingOrNegativeFiguresDoNotBecomeZeroUsage() {
        for text in [
            "null",
            #"{"is_credits_billing":true}"#,
            #"{"is_credits_billing":true,"usage_summary":{"total_amount":100}}"#,
            #"{"is_credits_billing":true,"usage_summary":{"total_amount":100,"consumed_amount":-1}}"#,
        ] {
            XCTAssertThrowsError(try TraeCNProvider.parse(json(text)), text)
        }
    }

    func testTraeNonCreditBillingSaysSo() {
        let body = json(#"{"is_credits_billing":false,"usage_summary":{"total_amount":100,"consumed_amount":1}}"#)
        XCTAssertThrowsError(try TraeCNProvider.parse(body)) { error in
            guard case ProviderError.usageUnavailable = error else { return XCTFail("\(error)") }
        }
    }

    func testTraeSignedOutCodeIsUnauthorized() {
        XCTAssertThrowsError(try TraeCNProvider.parse(json(#"{"code":1001,"message":"not login"}"#))) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
    }

    func testTraeTokenExchangeReply() {
        XCTAssertEqual(TraeCNProvider.token(json(#"{"Result":{"Token":"jwt-fixture","ExpiredAt":"2030-01-01T00:00:00Z"}}"#)), "jwt-fixture")
        XCTAssertNil(TraeCNProvider.token(json(#"{"Result":{"Token":""}}"#)))
    }

    func testTraeAppSignInFromTheStoredJSONString() throws {
        let inner = #"{"token":"jwt-fixture","expiredAt":"2030-01-01T00:00:00Z","host":"https://api.trae.cn","account":{"username":"dev","email":"dev@example.com"}}"#
        let signIn = try XCTUnwrap(TraeCNProvider.appSignIn(authInfo: inner, now: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(signIn, .init(token: "jwt-fixture", api: "https://api.trae.cn", account: "dev@example.com"))
    }

    func testTraeAppSignInThatRanOutIsLeftForTheApp() {
        let inner: [String: Any] = ["token": "jwt-fixture", "expiredAt": "2020-01-01T00:00:00Z"]
        XCTAssertNil(TraeCNProvider.appSignIn(authInfo: inner, now: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertNil(TraeCNProvider.appSignIn(authInfo: #"{"refreshToken":"x"}"#))
    }

    func testTraeTokenGoesOnlyToATraeCNHost() {
        XCTAssertEqual(TraeCNProvider.apiHost("https://api.trae.cn"), "https://api.trae.cn")
        XCTAssertEqual(TraeCNProvider.apiHost("https://api-cn.trae.cn/"), "https://api-cn.trae.cn")
        XCTAssertEqual(TraeCNProvider.apiHost("https://api-sg-central.trae.ai"), TraeCNProvider.api)
        XCTAssertEqual(TraeCNProvider.apiHost("https://evil.example/trae.cn"), TraeCNProvider.api)
        XCTAssertEqual(TraeCNProvider.apiHost("http://api.trae.cn"), TraeCNProvider.api)
        XCTAssertEqual(TraeCNProvider.apiHost(nil), TraeCNProvider.api)
    }

    // MARK: SiliconFlow

    func testSiliconFlowBalanceSplitsPurchasedAndBonus() throws {
        let body = json(#"{"code":20000,"message":"OK","status":true,"data":{"balance":"0.88","chargeBalance":"88.00","totalBalance":"88.88","status":"normal"}}"#)
        let snapshot = try SiliconFlowProvider.parse(body, currency: "USD")
        let balance = try XCTUnwrap(snapshot.balance?.balances.first)
        XCTAssertEqual(balance.currency, "USD")
        XCTAssertEqual(balance.total, 88.88, accuracy: 0.0001)
        XCTAssertEqual(balance.paid ?? 0, 88.00, accuracy: 0.0001)
        XCTAssertEqual(balance.granted ?? 0, 0.88, accuracy: 0.0001)
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertNil(snapshot.windows[0].usedPercent)
        XCTAssertEqual(snapshot.balance?.representedWindowIDs, snapshot.windows.map(\.id))
    }

    func testSiliconFlowOverdueBalanceStaysNegativeAndNamesTheStatus() throws {
        let body = json(#"{"code":20000,"status":true,"data":{"balance":"0","chargeBalance":"-3.50","totalBalance":"-3.50","status":"arrears"}}"#)
        let snapshot = try SiliconFlowProvider.parse(body, currency: "CNY")
        XCTAssertEqual(snapshot.balance?.balances.first?.total ?? 0, -3.5, accuracy: 0.0001)
        XCTAssertNil(snapshot.balance?.balances.first?.granted)
        XCTAssertTrue(snapshot.windows.first?.detail?.contains("arrears") == true)
    }

    func testSiliconFlowBadKeyAndRetiredChinaAPI() {
        XCTAssertThrowsError(try SiliconFlowProvider.parse(json(#"{"code":30014,"message":"Invalid token"}"#), currency: "CNY")) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try SiliconFlowProvider.parse(json(#"{"code":20092,"message":"retired"}"#), currency: "CNY")) { error in
            XCTAssertEqual(error as? SiliconFlowProvider.Refusal, .retired)
        }
        XCTAssertThrowsError(try SiliconFlowProvider.parse(json(#"{"code":20000,"data":{"balance":"1"}}"#), currency: "CNY"))
    }

    func testSiliconFlowConsoleWalletInPicoYuan() throws {
        let body = json(#"{"code":20000,"data":{"financialInfo":{"balance":"12345670000000","available":"12345670000000","recharged":"20000000000000","used":"7654330000000"}}}"#)
        let snapshot = try SiliconFlowProvider.parseConsole(body)
        let balance = try XCTUnwrap(snapshot.balance?.balances.first)
        XCTAssertEqual(balance.currency, "CNY")
        XCTAssertEqual(balance.total, 12.34567, accuracy: 0.000001)
    }

    func testSiliconFlowPicoYuanEdges() {
        XCTAssertEqual(SiliconFlowProvider.picoYuan("0"), 0)
        XCTAssertEqual(SiliconFlowProvider.picoYuan("5"), 0.000000000005)
        XCTAssertEqual(SiliconFlowProvider.picoYuan("-1500000000000"), -1.5)
        XCTAssertNil(SiliconFlowProvider.picoYuan(""))
        XCTAssertNil(SiliconFlowProvider.picoYuan("1.5"))
        XCTAssertNil(SiliconFlowProvider.picoYuan(12))
        XCTAssertThrowsError(try SiliconFlowProvider.parseConsole(json(#"{"code":1,"data":{"financialInfo":{"balance":"1"}}}"#)))
    }

    func testSiliconFlowTellsAKeyFromACookie() {
        XCTAssertEqual(SiliconFlowProvider.credential("  sk-abc123  "), .apiKey("sk-abc123"))
        XCTAssertEqual(SiliconFlowProvider.credential("Bearer sk-abc123"), .apiKey("sk-abc123"))
        XCTAssertEqual(SiliconFlowProvider.credential("Cookie: __SF_auth.session-token=abc; other=1"),
                       .cookie("__SF_auth.session-token=abc; other=1"))
    }

    func testSiliconFlowSubjectHeaderIsChecked() {
        XCTAssertEqual(SiliconFlowProvider.validSubject("subject-fixture_1"), "subject-fixture_1")
        XCTAssertNil(SiliconFlowProvider.validSubject(nil))
        XCTAssertNil(SiliconFlowProvider.validSubject(""))
        XCTAssertNil(SiliconFlowProvider.validSubject("a/b"))
    }
}
