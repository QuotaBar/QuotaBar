import XCTest
@testable import QuotaCore

/// No test here reaches the service: every reply is made up.
final class CodexResetRedeemerTests: XCTestCase {
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [String?]
        private var clock: Date
        private(set) var bodies: [[String: String]] = []
        private(set) var headers: [[String: String]] = []
        private(set) var requests: [String] = []

        /// Each reply is a `code`, or nil for a connection lost; the last repeats.
        init(_ replies: [String?], now: Date) {
            self.replies = replies
            clock = now
        }

        var now: Date { lock.withLock { clock } }
        func advance(_ seconds: TimeInterval) { lock.withLock { clock += seconds } }

        func answer(_ method: String, _ url: URL, _ headers: [String: String], _ body: Data?) throws -> HTTPResponse {
            try lock.withLock {
                requests.append("\(method) \(url.absoluteString)")
                self.headers.append(headers)
                bodies.append(try JSONDecoder().decode([String: String].self, from: body ?? Data()))
                let reply = replies.count > 1 ? replies.removeFirst() : replies[0]
                guard let reply else { throw ProviderError.network("lost") }
                return HTTPResponse(status: 200, data: Data("{\"code\":\"\(reply)\",\"windows_reset\":2}".utf8))
            }
        }
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func redeem(_ server: Server, left: TimeInterval = 120, wanted: Bool = true) async -> CodexResetRedeemer.Outcome? {
        await CodexResetRedeemer.redeem(
            creditID: "credit-1", expiresAt: start.addingTimeInterval(left),
            credentials: { ("token", "account-1") },
            isWanted: { wanted },
            send: { method, url, headers, body, _ in try server.answer(method, url, headers, body) },
            now: { server.now },
            pause: { server.advance($0) })
    }

    func testNamesTheCreditAndTheAccount() async {
        let server = Server(["reset"], now: start)
        let outcome = await redeem(server)
        XCTAssertEqual(outcome, .reset)
        XCTAssertEqual(server.requests, ["POST https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume"])
        XCTAssertEqual(server.bodies.first?["credit_id"], "credit-1")
        XCTAssertFalse(server.bodies.first?["redeem_request_id"]?.isEmpty ?? true)
        XCTAssertEqual(server.headers.first?["ChatGPT-Account-Id"], "account-1")
        XCTAssertEqual(server.headers.first?["Authorization"], "Bearer token")
    }

    /// A reply lost on the way back: the repeat carries the same id, and
    /// `already_redeemed` then means this one went through.
    func testALostReplyIsRetriedWithTheSameID() async {
        let server = Server([nil, "already_redeemed"], now: start)
        let outcome = await redeem(server)
        XCTAssertEqual(outcome, .reset)
        XCTAssertEqual(server.bodies.count, 2)
        XCTAssertEqual(server.bodies[0], server.bodies[1])
    }

    func testDefiniteAnswersAreNotRetried() async {
        for (code, expected) in [
            ("nothing_to_reset", CodexResetRedeemer.Outcome.nothingToReset),
            ("no_credit", .unavailable),
            ("already_redeemed", .unavailable),
        ] {
            let server = Server([code], now: start)
            let outcome = await redeem(server)
            XCTAssertEqual(outcome, expected, code)
            XCTAssertEqual(server.bodies.count, 1, code)
        }
    }

    func testStopsAtTheDeadline() async {
        let server = Server([nil], now: start)
        let outcome = await redeem(server)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(server.bodies.count, 8)

        let late = Server(["reset"], now: start)
        let missed = await redeem(late, left: -1)
        XCTAssertEqual(missed, .failed)
        XCTAssertTrue(late.bodies.isEmpty, "nothing is sent once it has run out")
    }

    func testSendsNothingOnceSwitchedOff() async {
        let server = Server(["reset"], now: start)
        let outcome = await redeem(server, wanted: false)
        XCTAssertNil(outcome)
        XCTAssertTrue(server.bodies.isEmpty)
    }
}
