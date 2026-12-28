import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// Cursor's sign-in running out: said as it is instead of as a failed
/// request, with a browser's cursor.com sign-in read in its place.
final class CursorSignInFallbackTests: XCTestCase {
    private let dead = HTTPResponse(status: 401, data: Data(#"{"error":{"message":"No session found"}}"#.utf8))

    private func jwt(sub: String, exp: Int = 4_102_444_800) -> String {
        let payload = Data(#"{"sub":"\#(sub)","exp":\#(exp)}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return "e30.\(payload).c2ln"
    }

    private func session(sub: String = "auth0|user_1", exp: Int = 4_102_444_800) throws -> LocalCredentials.CursorSession {
        try XCTUnwrap(LocalCredentials.makeCursorSession(accessToken: jwt(sub: sub, exp: exp), email: nil))
    }

    /// cursor.com with one live session, as it answers without one: 401 from
    /// two routes, the dashboard's HTML with 200 from the others.
    private func provider(live: String?) -> CursorProvider {
        var provider = CursorProvider()
        let dead = dead
        provider.send = { _, url, headers, _, _ in
            guard let live, headers["Cookie"] == live else {
                return url.path.hasPrefix("/api/dashboard") ? HTTPResponse(status: 200, data: Data("<!doctype html>".utf8)) : dead
            }
            switch url.path {
            case XSubscriptionClient.unifiedMeURL.path:
                return HTTPResponse(status: 200, data: Data(#"{"isMerged":false}"#.utf8))
            case "/api/usage-summary":
                return HTTPResponse(status: 200, data: Data(#"{"membershipType":"pro","individualUsage":{"plan":{"limit":2000,"used":500}}}"#.utf8))
            default:
                return HTTPResponse(status: 200, data: Data("{}".utf8))
            }
        }
        return provider
    }

    private func assertSignedOut(_ body: () async throws -> UsageSnapshot, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("read without a sign-in", line: line)
        } catch ProviderError.sessionExpired(let hint) {
            XCTAssertEqual(hint, CursorProvider.signedOutHint, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }

    func testARejectedSessionIsSignedOutAndAFailedRequestIsNot() async {
        let dead = dead
        let rejected = await XSubscriptionClient.read(cookie: "x", account: nil, send: { _, _, _, _, _ in dead })
        XCTAssertTrue(rejected.signedOut)
        let offline = await XSubscriptionClient.read(cookie: "x", account: nil, send: { _, _, _, _, _ in throw ProviderError.network("offline") })
        XCTAssertFalse(offline.signedOut)
        let refused = await XSubscriptionClient.read(
            cookie: "x", account: nil, send: { _, _, _, _, _ in HTTPResponse(status: 403, data: Data()) })
        XCTAssertFalse(refused.signedOut)
    }

    func testTheAppsSessionIsUsedWhileItWorks() async throws {
        let app = try session()
        let snapshot = try await provider(live: app.cookieHeader).fetch(app: app, browsers: { _ in
            XCTFail("the browser is a fallback")
            return ([], false)
        })
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 25)
        XCTAssertNil(snapshot.source)
    }

    func testABrowsersSignInTakesOverWhenTheAppsRanOutOrWasRejected() async throws {
        for app in [try session(exp: 1_000), try session()] {
            let snapshot = try await provider(live: "good").fetch(app: app, browsers: { subject in
                XCTAssertEqual(subject, "auth0|user_1")
                return ([.init(cookie: "old", browser: "Arc"), .init(cookie: "good", browser: "Chrome")], false)
            })
            XCTAssertEqual(snapshot.source, "Chrome")
        }
    }

    func testNoWorkingSignInSaysSoRatherThanTryLater() async throws {
        let app = try session()
        await assertSignedOut { try await provider(live: nil).fetch(app: app, browsers: { _ in ([], false) }) }
        await assertSignedOut { try await provider(live: nil).fetch(app: nil, browsers: { _ in ([.init(cookie: "old", browser: "Arc")], false) }) }
        do {
            _ = try await provider(live: nil).fetch(app: app, browsers: { _ in ([], true) })
            XCTFail()
        } catch ProviderError.needsAuthorization {} catch { XCTFail("\(error)") }
    }

    func testAnOutageDoesNotMoveOnToTheBrowser() async throws {
        var provider = CursorProvider()
        provider.send = { _, _, _, _, _ in throw ProviderError.network("offline") }
        do {
            _ = try await provider.fetch(app: try session(), browsers: { _ in
                XCTFail("offline is not signed out")
                return ([], false)
            })
            XCTFail()
        } catch ProviderError.network {} catch { XCTFail("\(error)") }
    }

    func testABrowserCookieOfAnotherAccountOrPastItsExpiryIsNotSent() {
        let encoded = "user_1%3A%3A" + jwt(sub: "auth0|user_1")
        XCTAssertTrue(CursorProvider.isUsable(cookieValue: encoded, subject: nil))
        XCTAssertTrue(CursorProvider.isUsable(cookieValue: encoded, subject: "auth0|user_1"))
        XCTAssertTrue(CursorProvider.isUsable(cookieValue: encoded, subject: "user_1"))
        XCTAssertFalse(CursorProvider.isUsable(cookieValue: encoded, subject: "auth0|user_2"))
        XCTAssertFalse(CursorProvider.isUsable(cookieValue: "user_1::" + jwt(sub: "auth0|user_1", exp: 1_000), subject: nil))
        XCTAssertFalse(CursorProvider.isUsable(cookieValue: "garbage", subject: nil))
    }

    func testGrokBotsSignedOutPageIsNotABadReply() {
        XCTAssertTrue(GrokBot.isSignedOutPage(Data("\n <!doctype html>".utf8)))
        XCTAssertFalse(GrokBot.isSignedOutPage(Data(#"{"usagePercent":1}"#.utf8)))
        XCTAssertFalse(GrokBot.isSignedOutPage(Data()))
    }
}
