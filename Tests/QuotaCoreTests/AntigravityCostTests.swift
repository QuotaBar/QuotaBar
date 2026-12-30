import SQLite3
import XCTest
@testable import QuotaCore

/// Antigravity keeps one SQLite store per conversation, with protobuf blobs
/// in it; these build stores shaped like the real ones.
final class AntigravityCostTests: XCTestCase {
    private var root: URL!
    private var paths: CostPaths!
    private let now = ISO8601DateFormatter().date(from: "2026-12-19T12:00:00Z")!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quotabar-agy-cost-\(UUID().uuidString)")
        let empty = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        paths = CostPaths(
            claudeProjects: empty,
            codexSessions: empty,
            antigravityConversations: [
                root.appendingPathComponent("antigravity/conversations"),
                root.appendingPathComponent("antigravity-ide/conversations"),
            ])
        for folder in paths.antigravityConversations {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        CostEstimator.resetCache()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        CostEstimator.resetCache()
    }

    // MARK: Protobuf, as Antigravity writes it

    private func varint(_ value: UInt64) -> Data {
        var value = value
        var out = Data()
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            out.append(byte)
        } while value != 0
        return out
    }

    private func number(_ field: Int, _ value: Int) -> Data {
        varint(UInt64(field << 3)) + varint(UInt64(value))
    }

    private func bytes(_ field: Int, _ value: Data) -> Data {
        varint(UInt64(field << 3 | 2)) + varint(UInt64(value.count)) + value
    }

    private func text(_ field: Int, _ value: String) -> Data {
        bytes(field, Data(value.utf8))
    }

    private struct Call {
        var at: Date
        var input = 0
        var output = 0
        var cacheRead = 0
        var response: String
    }

    private func stepBlob(_ call: Call, model: Int) -> Data {
        var usage = number(1, model) + number(2, call.input) + number(3, call.output)
        if call.cacheRead > 0 { usage += number(5, call.cacheRead) }
        usage += number(6, 24) + number(9, call.output / 2) + text(11, call.response)
        let created = number(1, Int(call.at.timeIntervalSince1970)) + number(2, 500_000_000)
        return bytes(1, created) + number(3, 2) + bytes(9, usage) + number(11, model)
    }

    private func generationBlob(model: Int, name: String) -> Data {
        bytes(1, number(3, model) + text(19, name) + text(21, "Gemini (High)")) + text(4, UUID().uuidString)
    }

    private func makeConversation(
        in folder: URL,
        id: String = UUID().uuidString.lowercased(),
        model: (Int, String) = (1318, "gemini-3.8-flash-n"),
        calls: [Call]) throws
    {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("\(id).db").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
            CREATE TABLE steps (idx integer PRIMARY KEY, step_type integer, metadata blob);
            CREATE TABLE gen_metadata (idx integer PRIMARY KEY, data blob, size integer);
            """, nil, nil, nil)
        func insert(_ sql: String, _ blob: Data, _ index: Int) {
            var statement: OpaquePointer?
            sqlite3_prepare_v2(db, sql, -1, &statement, nil)
            sqlite3_bind_int(statement, 1, Int32(index))
            _ = blob.withUnsafeBytes { raw in
                sqlite3_bind_blob(statement, 2, raw.baseAddress, Int32(blob.count),
                                  unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }
        insert("INSERT INTO gen_metadata (idx, data) VALUES (?, ?)", generationBlob(model: model.0, name: model.1), 0)
        // A user step carries no usage and must be skipped.
        insert("INSERT INTO steps (idx, metadata) VALUES (?, ?)", number(3, 1), 0)
        for (index, call) in calls.enumerated() {
            insert("INSERT INTO steps (idx, metadata) VALUES (?, ?)", stepBlob(call, model: model.0), index + 1)
        }
    }

    private func makeSummaries(in install: URL, conversation: String, workspace: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(install.appendingPathComponent("conversation_summaries.db").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
            CREATE TABLE conversation_summaries (conversation_id text PRIMARY KEY, workspace_uris text);
            INSERT INTO conversation_summaries VALUES ('\(conversation)', '["\(workspace)"]');
            """, nil, nil, nil)
    }

    private var app: URL { paths.antigravityConversations[0] }
    private var ide: URL { paths.antigravityConversations[1] }

    // MARK: Tests

    func testReadsEachModelCallWithItsTokens() throws {
        try makeConversation(in: app, calls: [
            Call(at: now.addingTimeInterval(-600), input: 12_306, output: 1_113, response: "a"),
            Call(at: now.addingTimeInterval(-300), input: 2_000, output: 500, cacheRead: 40_000, response: "b"),
        ])

        let summary = CostEstimator.summary(paths: paths, lookbackDays: 7, now: now)
        let today = summary.spend(.today)

        XCTAssertEqual(today.tokens(from: .antigravity, .all), 12_306 + 1_113 + 2_000 + 500 + 40_000)
        XCTAssertEqual(summary.topModel, "gemini-3.8-flash-n")
        XCTAssertGreaterThan(today.bySource[.antigravity] ?? 0, 0)
    }

    func testAConversationCopiedIntoASecondInstallCountsOnce() throws {
        let id = UUID().uuidString.lowercased()
        let calls = [Call(at: now.addingTimeInterval(-60), input: 1_000, output: 100, response: "same")]
        try makeConversation(in: app, id: id, calls: calls)
        try makeConversation(in: ide, id: id, calls: calls)

        let summary = CostEstimator.summary(paths: paths, lookbackDays: 7, now: now)

        XCTAssertEqual(summary.spend(.today).tokens(from: .antigravity, .all), 1_100)
        XCTAssertEqual(summary.deduplicated, 1)
    }

    func testInternalModelSuffixIsPricedAsThePublicModel() {
        let catalog = PricingCatalog(cacheURL: root.appendingPathComponent("none.json"))
        // Unknown to an empty catalog: still Gemini Flash prices, not Sonnet's.
        let flash = Pricing.perMillion(for: "gemini-3.8-flash-n", catalog: catalog)
        XCTAssertEqual(flash.0, 0.75)
        XCTAssertEqual(flash.1, 3.75)
        XCTAssertEqual(flash.4, 0.075)
        XCTAssertEqual(Pricing.perMillion(for: "gemini-3.1-flash-lite-x", catalog: catalog).0, 0.25)
        XCTAssertEqual(Pricing.perMillion(for: "gemini-3.1-pro-preview", catalog: catalog).1, 12)
    }

    func testArchiveCarriesTheWorkspaceAndStaysOffQuotaRun() throws {
        let id = UUID().uuidString.lowercased()
        try makeConversation(in: app, id: id, calls: [
            Call(at: now.addingTimeInterval(-120), input: 3_000, output: 200, response: "r1"),
        ])
        try makeSummaries(in: app.deletingLastPathComponent(), conversation: id, workspace: "file:///Users/someone/projects/demo")

        let scan = CostEstimator.archiveScan(paths: paths, since: now.addingTimeInterval(-86_400), now: now)
        let day = UsageArchive.dayKey(now.addingTimeInterval(-120))

        XCTAssertEqual(scan.days[day]?["antigravity"]?["gemini-3.8-flash-n"]?.input, 3_000)
        XCTAssertEqual(scan.projectRefs.values.contains { $0.key.contains("demo") }, true)
        XCTAssertFalse(CostSource.antigravity.syncsUsageToRun)
        XCTAssertEqual(ProviderID.antigravity.costSource, .antigravity)
    }

    func testAnUnreadableBlobIsSkippedNotMisread() throws {
        try makeConversation(in: app, calls: [
            Call(at: now.addingTimeInterval(-60), input: 1_000, output: 100, response: "ok"),
        ])
        var db: OpaquePointer?
        let file = try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "db" }!
        sqlite3_open(file.path, &db)
        sqlite3_exec(db, "INSERT INTO steps (idx, metadata) VALUES (99, x'4AFFFFFF')", nil, nil, nil)
        sqlite3_close(db)

        let summary = CostEstimator.summary(paths: paths, lookbackDays: 7, now: now)

        XCTAssertEqual(summary.spend(.today).tokens(from: .antigravity, .all), 1_100)
    }

    func testAnArchiveFromBeforeAntigravityReadsOnlyAntigravitysHistory() throws {
        // Both from long before the last scan: Antigravity's is new to the
        // archive, Codex's was read when it was written.
        let old = now.addingTimeInterval(-40 * 86_400)
        try makeConversation(in: app, calls: [Call(at: old, input: 1_000, output: 100, response: "old")])
        let sessions = root.appendingPathComponent("codex")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let line = #"{"timestamp":"\#(ISO8601DateFormatter().string(from: old))","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":70,"output_tokens":7}}}}"#
        try Data((line + "\n").utf8).write(to: sessions.appendingPathComponent("rollout-old.jsonl"))
        var paths = try XCTUnwrap(self.paths)
        paths.codexSessions = sessions

        let file = root.appendingPathComponent("archive/usage-archive.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let kept = Data(#"{"version":1,"days":{},"projects":{},"lastScan":\#(now.timeIntervalSince1970),"fullScanDone":true}"#.utf8)
        try kept.write(to: file)
        try kept.write(to: file.deletingLastPathComponent().appendingPathComponent("project-archive.json"))
        let store = UsageArchiveStore(fileURL: file)
        XCTAssertEqual(store.current.uncoveredSources, [.antigravity])
        XCTAssertNotNil(store.current.incrementalCutoff(), "the other CLIs go on from the last scan")

        let archive = store.update(paths: paths, now: now)
        let day = try XCTUnwrap(archive.days[UsageArchive.dayKey(old)])
        XCTAssertEqual(day["antigravity"]?.values.first?.input, 1_000)
        XCTAssertNil(day["codexCLI"], "not read again")
        XCTAssertEqual(archive.uncoveredSources, [])
        XCTAssertEqual(UsageArchiveStore(fileURL: file).current.uncoveredSources, [], "and once only")
        XCTAssertEqual(UsageArchive().uncoveredSources, Set(CostSource.allCases))
    }
}
