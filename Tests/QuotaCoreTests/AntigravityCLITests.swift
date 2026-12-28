import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// `agy usage --json`, in the shape agy 1.5.22 and later print it.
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

    /// antigravity 1.5.30, 2026-12-12: the group says which models it has,
    /// and an unused one has no reset time at all.
    func testTheGroupsModelsGoInTheHover() throws {
        let json = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[
            {"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1}]}]}}}
        """
        let snapshot = try AntigravityCLI.parseReport(Data(json.utf8))
        XCTAssertEqual(snapshot.windows.first?.note, "Claude Opus 5.5, Claude Sonnet 5.5")
        XCTAssertNil(snapshot.windows.first?.resetsAt)
        XCTAssertNil(AntigravityCLI.models("Shared limits"))
    }

    func testOnlyAnAgyWithTheUsageCommandIsAsked() {
        XCTAssertTrue(AntigravityCLI.isSupported(version: "1.5.22\n"))
        XCTAssertTrue(AntigravityCLI.isSupported(version: "1.10.0"))
        XCTAssertTrue(AntigravityCLI.isSupported(version: "2.0.0"))
        XCTAssertFalse(AntigravityCLI.isSupported(version: "1.5.21"))
        XCTAssertFalse(AntigravityCLI.isSupported(version: "1.1.11"))
        XCTAssertFalse(AntigravityCLI.isSupported(version: "Select login method:"))
    }

    /// A stand-in agy that logs what it was asked and where `open` leads.
    private func standIn(version: String, usage: String, in folder: URL) throws -> (path: String, log: URL) {
        let log = folder.appendingPathComponent("log-\(version)")
        let reply = folder.appendingPathComponent("reply-\(version)")
        try Data(usage.utf8).write(to: reply)
        let path = folder.appendingPathComponent("agy-\(version)").path
        let script = """
        #!/bin/sh
        echo "$*" >> "\(log.path)"
        if [ "$1" = "--version" ]; then echo \(version); exit 0; fi
        open https://example.com && echo "browser opened" >> "\(log.path)"
        cat "\(reply.path)"
        """
        FileManager.default.createFile(atPath: path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
        return (path, log)
    }

    func testAnOldAgyIsPassedOverAndNoBrowserOpens() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try standIn(version: "1.5.21", usage: report(), in: folder)
        let new = try standIn(version: "1.5.30", usage: report(), in: folder)
        let signedOut = try standIn(version: "1.5.31", usage: "Select login method:", in: folder)

        guard case .missing = AntigravityCLI.read(executables: []) else { return XCTFail() }
        guard case .outdated = AntigravityCLI.read(executables: [old.path]) else { return XCTFail() }
        XCTAssertEqual(try String(contentsOf: old.log, encoding: .utf8), "--version\n", "never asked for usage")
        guard case let .quota(snapshot) = AntigravityCLI.read(executables: [old.path, new.path]) else { return XCTFail() }
        XCTAssertEqual(snapshot.windows.count, 4)
        XCTAssertEqual(try String(contentsOf: new.log, encoding: .utf8), "--version\nusage --json\n")
        guard case .failed = AntigravityCLI.read(executables: [signedOut.path]) else { return XCTFail() }
    }

    func testAnAccountGoogleWantsVerifiedIsSaidWithItsPage() throws {
        let errors = """
        Error: Eligibility check failed: Your current account is not eligible for Antigravity. Verify your account to continue.

        Please verify your account in your browser to continue:
        https://accounts.google.com/v3/signin/continue?plt=abc&continue=https://developers.google.com/x&authuser
        """
        guard case let .unverified(page?) = AntigravityCLI.refusal(errors) else { return XCTFail() }
        XCTAssertEqual(page.host, "accounts.google.com")
        XCTAssertTrue(page.absoluteString.hasSuffix("&authuser"), "the whole link")
        for other in ["http://accounts.google.com/x", "https://accounts.google.com.example.com/x", "https://a@accounts.google.com/x", ""] {
            guard case .unverified(nil) = AntigravityCLI.refusal("Verify your account: \n" + other) else { return XCTFail(other) }
        }
        guard case .failed = AntigravityCLI.refusal("Error: not signed in https://accounts.google.com/x") else { return XCTFail() }

        // From the error stream of a run that ends with 1.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let agy = folder.appendingPathComponent("agy").path
        let script = "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 1.6.4; exit 0; fi\ncat >&2 <<'EOF'\n\(errors)\nEOF\nexit 1\n"
        FileManager.default.createFile(atPath: agy, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
        let reading = AntigravityCLI.read(executables: [agy])
        guard case .unverified(page) = reading else { return XCTFail("\(reading)") }
        guard case .accountVerification(_, page: page) = AntigravityProvider.failure(cli: reading, local: .notRunning, appInstalled: false)
        else { return XCTFail() }
    }

    func testT3sCLIIsFoundActiveVersionFirst() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".t3/tools/antigravity-acp/darwin-arm64")
        for version in ["aaa", "zzz"] {
            let dir = root.appendingPathComponent("versions/\(version)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(
                atPath: dir.appendingPathComponent("antigravity").path, contents: Data(), attributes: [.posixPermissions: 0o755])
        }
        try Data(#"{"releaseId":"zzz"}"#.utf8).write(to: root.appendingPathComponent("active.json"))
        XCTAssertEqual(AntigravityCLI.t3Binaries(home: home).map { $0.deletingLastPathComponent().lastPathComponent }, ["zzz", "aaa"])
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
