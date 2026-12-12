import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// The usage page's answers, in the shapes CodexBar's fixtures record, with
/// made-up figures. Read for real on 2026-12-12 with Chrome's sign-in, a Pro
/// account (`testGeminiAppForReal`).
final class GeminiAppTests: XCTestCase {
    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = .system }

    private let nested = """
    )]}'
    [{"data":{"viewer":{"status":{"featureGates":{"canSeeUsageLimits":true}}}},"path":[]},
     {"data":{"viewer":{"if_can_see_usage_limits":{
       "rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[
         {"poolType":"GXU_WEEKLY","percentageUsed":0.0342,"gxu":{"windowRefreshesAt":"2026-12-12T10:00:00.558273Z"}},
         {"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.12,"gxu":{"windowRefreshesAt":"2026-12-09T10:00:00.000000Z"}}]}},
       "if_extra_usage_enabled":{"rpcs":{"getUsageInfo":{"pools":[{"poolType":"GXU_WEEKLY","remainingCredits":"9001"}]}}}}}},
      "errors":[{"message":"Unrelated upsell unavailable"}]}]
    """
    private let flat = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":{"pools":[{"poolType":"GXU_FIVE_HOURLY","percentageUsed":0}]}}}}}]"#

    private func denied(code: Int, at path: String) -> String {
        #"[{"data":{"viewer":{"if_can_see_usage_limits":{"rpcs":{"getUsageInfo":null}}}},"errors":[{"path":\#(path),"extensions":{"status":{"code":\#(code)}}}]}]"#
    }
    private let usagePath = #"["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"]"#

    private func parse(_ text: String) throws -> UsageSnapshot? { try GeminiAppProvider.parse(Data(text.utf8)) }

    func testTheFiveHourAndWeeklyLimits() throws {
        let snapshot = try XCTUnwrap(try parse(nested))
        XCTAssertEqual(snapshot.windows.map(\.windowSeconds), [18_000, 604_800])
        XCTAssertEqual(snapshot.windows[0].usedPercent ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? 0, 3.42, accuracy: 0.001)
        XCTAssertNotNil(snapshot.windows[1].resetsAt)
        XCTAssertEqual(snapshot.planName, "Pro")
    }

    func testTheOlderShapeAndAnUnusedLimit() throws {
        let snapshot = try XCTUnwrap(try parse(flat))
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [0])
        XCTAssertNil(snapshot.planName, "a tier that is not known is not named")
    }

    func testOnlyARefusalMeansTryTheNextAccount() throws {
        XCTAssertNil(try parse(denied(code: 7, at: usagePath)))
        XCTAssertNil(try parse(denied(code: 16, at: usagePath)))
        XCTAssertNil(try parse(#"[{"data":{"viewer":{"if_can_see_usage_limits":null}},"errors":[{"path":["viewer","if_can_see_usage_limits"],"extensions":{"status":{"code":7}}}]}]"#))
        XCTAssertThrowsError(try parse(denied(code: 13, at: usagePath)))
        XCTAssertThrowsError(try parse(denied(code: 7, at: #"["viewer","rpcs","getUsageInfo"]"#)), "an error elsewhere explains nothing")
        XCTAssertThrowsError(try parse(#"[{"data":{"viewer":{"if_can_see_usage_limits":{}}}}]"#))
        XCTAssertThrowsError(try parse("nope"))
    }

    private func error(_ response: HTTPResponse) -> ProviderError? {
        do { _ = try GeminiAppProvider.parse(response); return nil } catch { return error as? ProviderError }
    }

    func testWhatAnAnswerWithoutFiguresMeans() {
        let empty = Data()
        guard case .sessionExpired = error(HTTPResponse(status: 302, data: empty, headers: ["Location": "https://accounts.google.com/ServiceLogin"]))
        else { return XCTFail("sent to sign in") }
        guard case .unavailable = error(HTTPResponse(status: 302, data: empty, headers: ["location": "https://www.google.com/sorry/index"]))
        else { return XCTFail("a browser check is not a lost sign-in") }
        guard case .sessionExpired = error(HTTPResponse(status: 200, data: Data("<!doctype html>".utf8))) else { return XCTFail() }
        guard case .rateLimited = error(HTTPResponse(status: 429, data: empty)) else { return XCTFail() }
    }

    /// The browser's sign-in is the only way in: Settings has no field to fill.
    func testThereIsNothingToPaste() { XCTAssertNil(ProviderID.geminiApp.credentialHint) }

    func testTheNextAccountIsAskedAndOnlyGeminiEver() async throws {
        let refusal = denied(code: 7, at: usagePath), answer = nested
        let network = ScriptedNetwork { request in
            ScriptedNetwork.json(200, request.url.path.hasPrefix("/u/1/") ? answer : refusal)
        }
        var provider = GeminiAppProvider()
        provider.send = network.send
        let session = ClaudeWebSession.Session(cookies: ["__Secure-1PSID": "a"], names: ClaudeWebSession.Site.gemini.wanted)
        let snapshot = try await provider.read(session)
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(network.requests.count, 2)
        XCTAssertEqual(Set(network.requests.compactMap(\.url.host)), ["gemini.google.com"])
        XCTAssertTrue(network.requests[0].url.absoluteString.contains("query_signature=2%2F5lDNmBrHIZkSoin7wYb4bP%2FSTTnKMgWgTsrorauoKeg%3D&"))
    }

    /// macOS refusing to open a browser's folder is not "not signed in".
    func testABrowserMacOSKeepsShutIsNamed() {
        let locked = ClaudeWebSession.lockedBrowsers(under: "/x") { $0.hasSuffix("Google/Chrome") ? EPERM : $0.hasSuffix("Edge") ? 0 : ENOENT }
        XCTAssertEqual(locked.map(\.name), ["Chrome"])
        XCTAssertEqual(locked.map(\.path), ["/x/Google/Chrome"])
    }

    /// Google's other sites keep cookies of their own under google.com.
    func testOnlyGeminisAndTheSharedCookiesAreRead() {
        let site = ClaudeWebSession.Site.gemini
        for domain in ["gemini.google.com", ".gemini.google.com", ".google.com"] { XCTAssertTrue(site.matches(domain: domain), domain) }
        for domain in ["mail.google.com", ".accounts.google.com", "google.com.evil.com", "notgoogle.com"] { XCTAssertFalse(site.matches(domain: domain), domain) }
        XCTAssertEqual(site.matches("host"), "(host = 'gemini.google.com' or host like '%.gemini.google.com' or host = '.google.com')")
        XCTAssertFalse(ClaudeWebSession.Site.claude.matches(domain: ".google.com"))
    }
}
