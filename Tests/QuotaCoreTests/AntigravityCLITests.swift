import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// `agy -p /usage --output-format json`, in the shape agy 1.1.11 and later
/// print it.
final class AntigravityCLITests: XCTestCase {
    private func report(status: String = "SUCCESS", command: String = "usage", disabled: Bool = false) -> String {
        """
        {"conversation_id":"","status":"\(status)","num_turns":0,
         "command":{"name":"\(command)","data":{"description":"Models share limits","groups":[
           {"name":"Gemini Models","buckets":[
             {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.86,"reset_time":"2026-10-07T18:40:27Z"},
             {"id":"gemini-5h","window":"5h","remaining_fraction":0.95,"reset_time":"2026-10-01T15:48:04Z","disabled":\(disabled)}]},
           {"name":"Claude and GPT models","buckets":[
             {"id":"3p-weekly","window":"weekly","remaining_fraction":0.89,"reset_time":"2026-10-07T02:38:46Z"},
             {"id":"3p-5h","window":"5h","remaining_fraction":1.0,"reset_time":"2026-10-01T17:29:19Z"}]}]}}}
        """
    }

    func testAgyIsToldNotToUpdateItself() throws {
        XCTAssertEqual(AntigravityCLI.environment["AGY_CLI_DISABLE_AUTO_UPDATE"], "true", "agy ignores \"1\"")
        let result = try XCTUnwrap(ToolRunner.run("/usr/bin/env", [], environment: AntigravityCLI.environment))
        let printed = String(decoding: result.output, as: UTF8.self)
        XCTAssertTrue(printed.contains("AGY_CLI_DISABLE_AUTO_UPDATE=true\n"), printed)
    }

    func testAgyGetsAProxyOnlyWhenItHasNone() {
        let set = ProxySpec("http://127.0.0.1:6152")
        let fromApp = AntigravityCLI.environment(inherited: [:], configured: set, system: { "http://10.0.0.1:8080" })
        XCTAssertEqual(fromApp["HTTPS_PROXY"], "http://127.0.0.1:6152", "QuotaBar's own proxy first")
        XCTAssertEqual(fromApp["https_proxy"], "http://127.0.0.1:6152")

        let fromMac = AntigravityCLI.environment(inherited: [:], configured: nil, system: { "http://10.0.0.1:8080" })
        XCTAssertEqual(fromMac["HTTPS_PROXY"], "http://10.0.0.1:8080")

        let kept = AntigravityCLI.environment(inherited: ["https_proxy": "http://own:1"], configured: set, system: { nil })
        XCTAssertNil(kept["HTTPS_PROXY"], "a proxy the shell already set is agy's to use")

        let direct = AntigravityCLI.environment(inherited: [:], configured: nil, system: { nil })
        XCTAssertEqual(direct, ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"])
    }

    func testTheMacsFixedProxyIsReadAsAURL() {
        XCTAssertEqual(
            SystemProxy.https(from: ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 6152]),
            "http://127.0.0.1:6152")
        XCTAssertEqual(
            SystemProxy.https(from: ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 6153]),
            "socks5://127.0.0.1:6153")
        XCTAssertNil(SystemProxy.https(from: ["HTTPSEnable": 0, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 6152]))
        XCTAssertNil(SystemProxy.https(from: ["ProxyAutoConfigEnable": 1]))
    }

    func testTheReportReadsLikeTheAppsSummary() throws {
        let snapshot = try AntigravityCLI.parseReport(Data(report().utf8))
        XCTAssertEqual(snapshot.windows.map(\.scope), ["Gemini", "Gemini", "Claude and GPT", "Claude and GPT"])
        XCTAssertEqual(snapshot.windows.map(\.windowSeconds), [18_000, 604_800, 18_000, 604_800], "5-hour before weekly")
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? 0, 14, accuracy: 0.001)
        XCTAssertEqual(snapshot.sourceLabel, "Antigravity CLI")
    }

    /// antigravity 1.5.23, 2026-12-05: a group not used yet resets at the epoch.
    func testAnUnusedGroupHasNoResetTime() throws {
        let json = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.8108,"reset_time":"2026-12-10T14:04:44Z"},
            {"id":"gemini-5h","window":"5h","remaining_fraction":0.6716,"reset_time":"2026-12-05T00:20:34Z"}]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
            {"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
        """
        let snapshot = try AntigravityCLI.parseReport(Data(json.utf8))
        XCTAssertEqual(snapshot.windows.map(\.scope), ["Gemini", "Gemini", "Claude and GPT", "Claude and GPT"])
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? 0, 18.92, accuracy: 0.01, "the Gemini weekly limit")
        XCTAssertNotNil(snapshot.windows[1].resetsAt)
        XCTAssertNil(snapshot.windows[2].resetsAt)
        XCTAssertNil(snapshot.windows[3].resetsAt)
    }

    func testADisabledLimitIsLeftOut() throws {
        let snapshot = try AntigravityCLI.parseReport(Data(report(disabled: true).utf8))
        XCTAssertEqual(snapshot.windows.count, 3)
    }

    func testAnythingButASuccessfulUsageReportIsRefused() {
        XCTAssertThrowsError(try AntigravityCLI.parseReport(Data(report(status: "ERROR").utf8)))
        XCTAssertThrowsError(try AntigravityCLI.parseReport(Data(report(command: "models").utf8)))
        XCTAssertThrowsError(try AntigravityCLI.parseReport(Data("Signed out. Run agy to sign in.".utf8)))
    }
}
