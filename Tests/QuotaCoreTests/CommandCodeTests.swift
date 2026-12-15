import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// Answers in the shapes #15 reports from the CLI and CodexBar's fixtures
/// record, with made-up figures. Not yet read against a live account.
final class CommandCodeTests: XCTestCase {
    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = .system }

    private let issue = """
    {"credits":{"monthlyCredits":7.69,"purchasedCredits":0,"freeCredits":0},
     "windowLimits":{"limited":true,
       "fiveHour":{"used":0.0,"cap":14,"exceeded":false,"resetAt":0},
       "weekly":{"used":0.05,"cap":35,"exceeded":false,"resetAt":1797683379006}},
     "sandboxAccess":true}
    """
    private let nested = """
    {"credits":{"monthlyCredits":7.25,"purchasedCredits":2,"monthlyCreditsGranted":10,
      "windowLimits":{"fiveHour":{"cap":"4","used":"1","resetAt":"1780200000"},
                      "weekly":{"cap":20,"used":4,"resetAt":1780300000000}}}}
    """
    private let goat = #"{"success":true,"data":{"planId":"individual-goat","status":"active","currentPeriodEnd":"2027-01-10T00:00:00Z"}}"#

    func testTheRollingLimitsInDollars() throws {
        let snapshot = try CommandCodeProvider.parse(Data(issue.utf8))
        XCTAssertEqual(snapshot.windows.map(\.windowSeconds), [18_000, 604_800, nil])
        XCTAssertEqual(snapshot.windows[0].usedPercent, 0)
        XCTAssertNil(snapshot.windows[0].resetsAt, "a reset of 0 is none")
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? 0, 0.05 / 35 * 100, accuracy: 0.0001)
        XCTAssertEqual(snapshot.windows[1].resetsAt, Date(timeIntervalSince1970: 1_797_683_379.006))
        XCTAssertEqual(snapshot.windows[1].detail, "$0.05 / $35.00")
        XCTAssertEqual(snapshot.windows[2].credit?.amount, "$7.69", "with no grant known, what is left")
        XCTAssertNil(snapshot.planName)
    }

    func testTheMonthFromTheGrantOrThePlan() throws {
        let granted = try CommandCodeProvider.parse(Data(nested.utf8))
        XCTAssertEqual(granted.windows.map(\.windowSeconds), [18_000, 604_800, 2_592_000, nil])
        XCTAssertEqual(granted.windows[0].usedPercent, 25, "numbers given as strings")
        XCTAssertEqual(granted.windows[0].resetsAt, Date(timeIntervalSince1970: 1_780_200_000))
        XCTAssertEqual(granted.windows[2].usedPercent ?? 0, 27.5, accuracy: 0.0001)
        XCTAssertEqual(granted.windows[3].credit?.amount, "$2.00")

        let planned = try CommandCodeProvider.parse(Data(issue.utf8), subscription: Data(goat.utf8))
        XCTAssertEqual(planned.planName, "GOAT")
        let month = try XCTUnwrap(planned.windows.last)
        XCTAssertEqual(month.usedPercent ?? 0, (70 - 7.69) / 70 * 100, accuracy: 0.0001)
        XCTAssertNotNil(month.resetsAt)

        let unknown = try CommandCodeProvider.parse(Data(issue.utf8), subscription: Data(#"{"success":true,"data":{"planId":"team-x"}}"#.utf8))
        XCTAssertEqual(unknown.planName, "team-x")
        XCTAssertNoThrow(try CommandCodeProvider.parse(Data(issue.utf8), subscription: Data("<html>".utf8)))
    }

    func testAnAnswerWithNothingToShow() {
        XCTAssertThrowsError(try CommandCodeProvider.parse(Data(#"{"credits":{"monthlyCredits":0}}"#.utf8)))
        XCTAssertThrowsError(try CommandCodeProvider.parse(Data(#"{"error":"nope"}"#.utf8)))
    }

    func testWhatCanBePasted() {
        XCTAssertEqual(CommandCodeProvider.pasted(" user_abc123 "), .apiKey("user_abc123", account: nil))
        XCTAssertEqual(CommandCodeProvider.pasted("Authorization: Bearer user_abc"), .apiKey("user_abc", account: nil))
        XCTAssertEqual(CommandCodeProvider.pasted("Cookie: a=1; b=2"), .cookie("a=1; b=2", browser: nil))
        XCTAssertEqual(CommandCodeProvider.pasted("tok.en"), .cookie("__Secure-commandcode_prod_.session_token=tok.en", browser: nil))
        XCTAssertNil(CommandCodeProvider.pasted("   "))
    }

    func testTheCLIsFile() {
        let saved = CommandCodeProvider.stored(Data(#"{"apiKey":"user_k","userName":"ada","keyName":"cli"}"#.utf8))
        XCTAssertEqual(saved?.key, "user_k")
        XCTAssertEqual(saved?.account, "ada")
        XCTAssertNil(CommandCodeProvider.stored(Data(#"{"remoteControl":{}}"#.utf8)))
    }

    func testAKeyAsksTheCLIsRoutesAndFallsBack() async throws {
        let network = ScriptedNetwork { request in
            switch request.url.path {
            case "/v1/billing/credits": ScriptedNetwork.json(404, "{}")
            case "/alpha/billing/credits": ScriptedNetwork.json(200, self.nested)
            case "/alpha/billing/subscriptions": ScriptedNetwork.json(200, self.goat)
            default: ScriptedNetwork.json(500, "{}")
            }
        }
        var provider = CommandCodeProvider()
        provider.send = network.send
        let snapshot = try await provider.read(.apiKey("user_k", account: "ada"))
        XCTAssertEqual(network.requests.map(\.url.path), ["/v1/billing/credits", "/alpha/billing/credits", "/alpha/billing/subscriptions"])
        XCTAssertEqual(network.requests[0].headers["Authorization"], "Bearer user_k")
        XCTAssertNil(network.requests[0].headers["Cookie"])
        XCTAssertEqual(snapshot.account, "ada")
        XCTAssertEqual(snapshot.planName, "GOAT")
    }

    func testABrowserSignInAsksTheWebRoutes() async throws {
        let network = ScriptedNetwork { request in
            request.url.path.hasSuffix("credits") ? ScriptedNetwork.json(200, self.issue) : ScriptedNetwork.json(500, "{}")
        }
        var provider = CommandCodeProvider()
        provider.send = network.send
        let snapshot = try await provider.read(.cookie("s=1", browser: "Chrome"))
        XCTAssertEqual(network.requests.map(\.url.path), ["/internal/billing/credits", "/internal/billing/subscriptions"])
        XCTAssertEqual(network.requests[0].headers["Cookie"], "s=1")
        XCTAssertNil(network.requests[0].headers["Authorization"])
        XCTAssertEqual(snapshot.source, "Chrome")
        XCTAssertNil(snapshot.planName, "a failed plan lookup costs only the name")
    }

    func testARefusalSaysWhatToDo() async {
        let network = ScriptedNetwork { _ in ScriptedNetwork.json(401, "{}") }
        var provider = CommandCodeProvider()
        provider.send = network.send
        do {
            _ = try await provider.read(.apiKey("user_k", account: "ada"))
            XCTFail("a refused key reads nothing")
        } catch let ProviderError.sessionExpired(hint) {
            XCTAssertTrue(hint.contains("cmd login"))
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertEqual(network.requests.count, 1)
    }
}
