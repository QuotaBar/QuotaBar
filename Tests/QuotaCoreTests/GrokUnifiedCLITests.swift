import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// Grok Build 2 signs in through Cursor and keeps `cursor::session` in the
/// same auth.json; its usage comes from `grok usage --json`.
final class GrokUnifiedCLITests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_200_000)
    private let cursor: [String: Any] = [
        "key": "cursor-key", "refresh_token": "rt", "expires_at": "2030-01-01T00:00:00Z", "oidc_issuer": "https://cursor.com",
    ]

    func testTheCursorSessionIsNeverTakenForTheXAIToken() {
        XCTAssertNil(LocalCredentials.grokAuth(in: ["cursor::session": cursor], now: now))
        XCTAssertNil(LocalCredentials.grokAuth(in: ["other": cursor], now: now))
        // Even beside an xAI entry that has run out.
        let both: [String: Any] = [
            "cursor::session": cursor,
            "https://auth.x.ai::client": ["key": "xai-key", "expires_at": "2026-01-01T00:00:00Z"],
        ]
        XCTAssertEqual(LocalCredentials.grokToken(in: both, now: now), "xai-key")
        XCTAssertTrue(LocalCredentials.grokHasUnifiedSignIn(in: both))
        XCTAssertFalse(LocalCredentials.grokHasUnifiedSignIn(in: ["https://auth.x.ai::client": ["key": "xai-key"]]))
        XCTAssertFalse(LocalCredentials.grokHasUnifiedSignIn(in: ["cursor::session": ["key": ""]]))
        XCTAssertFalse(LocalCredentials.grokHasUnifiedSignIn(in: [:]))
    }

    func testOnlyGrok2IsAsked() {
        XCTAssertTrue(GrokUnifiedCLI.isSupported(version: "grok 2.0.25 (abc) [unified]"))
        XCTAssertFalse(GrokUnifiedCLI.isSupported(version: "grok 1.0.70 (f50904eaee6c) [stable]"))
        XCTAssertFalse(GrokUnifiedCLI.isSupported(version: "grok"))
    }

    func testTheReportIsRead() throws {
        let raw = #"{"status":"ok","plan":"Premium","period":"weekly","usedPercent":26.11,"resetsAt":"2026-12-06T14:10:02Z","payAsYouGo":{"mode":"unlimited","usedCents":0},"partialFailure":null}"#
        guard case let .usage(snapshot) = GrokUnifiedCLI.parse(Data(raw.utf8)) else { return XCTFail() }
        XCTAssertEqual(snapshot.planName, "Premium")
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 26.11)
        XCTAssertEqual(snapshot.windows.first?.windowSeconds, 7 * 86_400)
        XCTAssertEqual(snapshot.windows.first?.resetsAt, Dates.parseISO("2026-12-06T14:10:02Z"))
    }

    func testAReplyWithoutAFigureIsNotZero() {
        for raw in [#"{"status":"modelEndpoint"}"#, #"{"status":"ok","usedPercent":null}"#] {
            guard case .noFigure = GrokUnifiedCLI.parse(Data(raw.utf8)) else { return XCTFail(raw) }
        }
        for raw in ["", "not json", #"{"status":"error"}"#] {
            guard case .failed = GrokUnifiedCLI.parse(Data(raw.utf8)) else { return XCTFail(raw) }
        }
    }

    /// Scripts standing in for the CLI, one of them leaving a service behind.
    func testTheFirstGrok2IsRunAndABackgroundServiceDoesNotHoldTheAnswer() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func script(_ name: String, _ body: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            XCTAssertTrue(FileManager.default.createFile(
                atPath: url.path, contents: Data("#!/bin/sh\n\(body)\n".utf8), attributes: [.posixPermissions: 0o755]))
            return url
        }
        let old = try script("old", #"if [ "$1" = --version ]; then echo "grok 1.0.70"; else exit 9; fi"#)
        let new = try script("new", #"""
        if [ "$1" = --version ]; then echo "grok 2.0.25"; exit 0; fi
        [ "$1 $2 $GROK_DISABLE_AUTOUPDATER" = "usage --json 1" ] || exit 3
        sleep 5 &
        echo '{"status":"ok","usedPercent":10,"period":"weekly"}'
        """#)
        let started = Date()
        guard case let .usage(snapshot) = GrokUnifiedCLI.read(executables: [old, new]) else { return XCTFail() }
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 10)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        guard case .missing = GrokUnifiedCLI.read(executables: [old]) else { return XCTFail() }
        guard case .failed = GrokUnifiedCLI.read(executables: [try script("out", #"[ "$1" = --version ] && echo 2.1.0"#)])
        else { return XCTFail() }
    }
}
