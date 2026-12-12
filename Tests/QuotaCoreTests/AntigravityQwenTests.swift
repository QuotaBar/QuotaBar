import XCTest
@testable import QuotaCore

final class AntigravityProviderTests: XCTestCase {
    /// Google's terms forbid third-party use of Antigravity's sign-in, so no
    /// source may name where it is kept or the API it opens.
    func testNoSourceReadsAntigravitysSignIn() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for banned in ["jetski-standalone-oauth-token", "daily-cloudcode-pa", #""-a", "antigravity""#] {
                XCTAssertFalse(text.contains(banned), "\(file.lastPathComponent) names \(banned)")
            }
        }
    }

    func testTheCardSaysWhatBringsTheQuotaBack() {
        L10n.override = .en
        defer { L10n.override = .system }
        func says(_ cli: AntigravityCLI.Reading, _ local: AntigravityLocal.Reading, installed: Bool) -> String {
            AntigravityProvider.failure(cli: cli, local: local, appInstalled: installed).errorDescription ?? ""
        }
        XCTAssertTrue(says(.outdated, .notRunning, installed: true).contains("1.5.22"))
        XCTAssertTrue(says(.failed, .notRunning, installed: false).contains("signed in"))
        XCTAssertTrue(says(.missing, .noAnswer, installed: true).contains("is open"))
        XCTAssertTrue(says(.missing, .notRunning, installed: true).contains("isn't running"))
        guard case .notConfigured = AntigravityProvider.failure(cli: .missing, local: .notRunning, appInstalled: false) else {
            return XCTFail("nothing installed is not configured")
        }
    }

    func testPythonISOFormatIsParsed() {
        XCTAssertNotNil(LocalCredentials.parseFlexibleISO("2026-09-11T01:49:43.809006+05:00"))
        XCTAssertNotNil(LocalCredentials.parseFlexibleISO("2026-09-11T01:49:43Z"))
        XCTAssertNil(LocalCredentials.parseFlexibleISO(""))
    }
}

final class QwenParsingTests: XCTestCase {
    /// Personal and Solo Token Plans have one monthly window and nothing else
    /// (the shape CodexBar recorded for them, issue 2349 there).
    func testAMonthlyOnlyTokenPlanIsRead() throws {
        let data = Data(#"{"data":{"DataV2":{"data":{"data":{"per1MonthPercentage":0.25,"per1MonthResetTime":1791043200000}}}}}"#.utf8)
        let snapshot = try QwenProvider.parse(data)
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertEqual(snapshot.windows[0].usedPercent, 25)
        XCTAssertEqual(snapshot.windows[0].windowSeconds, 2_592_000)
        XCTAssertEqual(snapshot.windows[0].resetsAt, Date(timeIntervalSince1970: 1_791_043_200), "milliseconds")
    }

    func testTheMonthlyWindowJoinsTheRollingOnes() throws {
        let data = Data(#"{"per5HourPercentage":0.1,"per1WeekPercentage":0.2,"per1MonthPercentage":0.3}"#.utf8)
        let snapshot = try QwenProvider.parse(data)
        XCTAssertEqual(snapshot.windows.map(\.windowSeconds), [18_000, 604_800, 2_592_000])
        XCTAssertEqual(snapshot.windows.map { $0.usedPercent.map { ($0 * 10).rounded() / 10 } }, [10, 20, 30])
    }

    func testEmbeddedJSONUsageBecomesTwoWindows() throws {
        let inner = #"{"code":0,"data":{"per5HourPercentage":0.03,"per5HourResetTime":1700003600000,"per1WeekPercentage":0.01,"per1WeekResetTime":1700086400000},"success":true}"#
        let payload: [String: Any] = ["data": ["DataV2": ["data": inner]]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let subscription = Data(#"{"data":{"specCode":"standard","status":"VALID"}}"#.utf8)
        let snapshot = try QwenProvider.parse(data, subscription: subscription)
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.windows[0].usedPercent!, 3, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[0].windowSeconds, 18_000)
        XCTAssertEqual(snapshot.windows[0].resetsAt, Date(timeIntervalSince1970: 1_700_003_600))
        XCTAssertEqual(snapshot.windows[1].usedPercent!, 1, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].windowSeconds, 604_800)
        XCTAssertEqual(snapshot.planName, "Standard")
    }

    func testFlatShapeAndPointsAreAccepted() throws {
        let data = Data(#"{"data":{"per5HourPercentage":42,"per1WeekPercentage":0.5}}"#.utf8)
        let snapshot = try QwenProvider.parse(data)
        XCTAssertEqual(snapshot.windows[0].usedPercent!, 42, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].usedPercent!, 50, accuracy: 0.001)
        XCTAssertNil(snapshot.planName)
    }

    func testLoginPageIsUnauthorized() {
        XCTAssertThrowsError(try QwenProvider.parse(Data(#"{"code":"NeedLogin","redirect":"https://login"}"#.utf8))) { error in
            guard case ProviderError.unauthorized = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try QwenProvider.parse(Data(#"{"data":{}}"#.utf8)))
    }

    func testSecTokenIsFoundInThePage() {
        XCTAssertEqual(QwenProvider.secToken(inHTML: #"window.ALIYUN_CONSOLE_CONFIG = {"sec_token":"abc.def"}"#), "abc.def")
        XCTAssertEqual(QwenProvider.secToken(inHTML: "sec_token = 'xyz'"), "xyz")
        XCTAssertNil(QwenProvider.secToken(inHTML: "<html>login</html>"))
    }

    func testCookieHelpers() {
        XCTAssertEqual(QwenProvider.normalizeCookie("Cookie: a=1; cna=zz"), "a=1; cna=zz")
        XCTAssertEqual(QwenProvider.cookieValue("cna", in: "a=1; cna=zz; b=2"), "zz")
        XCTAssertNil(QwenProvider.cookieValue("x", in: "a=1"))
        XCTAssertNil(QwenProvider.normalizeCookie("   "))
    }
}
