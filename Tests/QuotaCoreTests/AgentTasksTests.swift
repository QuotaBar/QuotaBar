import XCTest
@testable import QuotaCore

final class AgentTasksTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func claude(_ event: String, _ extra: (inout ClaudeHookEvent) -> Void = { _ in }) -> ClaudeHookEvent {
        var value = ClaudeHookEvent(event: event, sessionID: "s1", cwd: "/Users/me/projects/App")
        extra(&value)
        return value
    }

    // MARK: Claude Code

    func testClaudeTurnRunsThroughItsStates() {
        var board = AgentTaskBoard()
        XCTAssertNil(board.apply(claude("SessionStart"), at: t0), "a session is not a task until it is given work")
        board.apply(claude("UserPromptSubmit") { $0.prompt = "Fix the login bug\nmore detail" }, at: t0)
        XCTAssertEqual(board["claude:s1"]?.status, .thinking)
        XCTAssertEqual(board["claude:s1"]?.displayTitle, "Fix the login bug")

        board.apply(claude("PreToolUse") { $0.toolName = "Bash"; $0.toolDetail = "git status" }, at: t0 + 2)
        XCTAssertEqual(board["claude:s1"]?.status, .working)
        XCTAssertEqual(board["claude:s1"]?.detail, "Bash · git status")

        board.apply(claude("PostToolUse") { $0.toolName = "Bash" }, at: t0 + 3)
        XCTAssertEqual(board["claude:s1"]?.status, .thinking)

        board.apply(claude("PermissionRequest") { $0.toolName = "Bash"; $0.toolDetail = "rm -rf build" }, at: t0 + 4)
        XCTAssertEqual(board["claude:s1"]?.status, .waiting)
        XCTAssertEqual(board.visible(now: t0 + 4).first?.id, "claude:s1")

        board.apply(claude("Stop"), at: t0 + 10)
        let done = board["claude:s1"]
        XCTAssertEqual(done?.status, .completed)
        XCTAssertEqual(done?.elapsed(now: t0 + 100), 10)
    }

    func testIdleNotificationDoesNotAskForTheOwner() {
        var board = AgentTaskBoard()
        board.apply(claude("UserPromptSubmit"), at: t0)
        board.apply(claude("Stop"), at: t0 + 1)
        board.apply(claude("Notification") { $0.notificationType = "idle_prompt" }, at: t0 + 60)
        XCTAssertEqual(board["claude:s1"]?.status, .completed)
    }

    func testSubagentsAreRowsUnderTheirTask() {
        var board = AgentTaskBoard()
        board.apply(claude("UserPromptSubmit"), at: t0)
        board.apply(claude("SubagentStart") { $0.agentID = "a1"; $0.agentType = "Explore" }, at: t0 + 1)
        board.apply(claude("PreToolUse") { $0.agentID = "a1"; $0.toolName = "Grep"; $0.toolDetail = "TaskStore" }, at: t0 + 2)
        var task = board["claude:s1"]
        XCTAssertEqual(task?.status, .thinking, "the subagent's tool call moves its row, not the card")
        XCTAssertEqual(task?.subtasks.first?.name, "Explore")
        XCTAssertEqual(task?.subtasks.first?.status, .working)
        XCTAssertEqual(task?.subtasks.first?.detail, "Grep · TaskStore")
        board.apply(claude("SubagentStop") { $0.agentID = "a1" }, at: t0 + 3)
        task = board["claude:s1"]
        XCTAssertEqual(task?.subtasks.first?.status, .completed)
        XCTAssertEqual(board.visible(now: t0 + 3).count, 1, "a subagent never gets a card of its own")
    }

    func testSessionEndRemovesTheCardAndANewTurnReturnsAnArchivedOne() {
        var board = AgentTaskBoard()
        board.apply(claude("UserPromptSubmit"), at: t0)
        board.apply(claude("Stop"), at: t0 + 1)
        board.archive("claude:s1")
        XCTAssertTrue(board.visible(now: t0 + 2).isEmpty)
        board.apply(claude("UserPromptSubmit"), at: t0 + 5)
        XCTAssertEqual(board.visible(now: t0 + 5).count, 1)
        board.apply(claude("SessionEnd"), at: t0 + 6)
        XCTAssertNil(board["claude:s1"])
    }

    func testFinishedTurnsLeaveAfterAWhile() {
        var board = AgentTaskBoard()
        board.apply(claude("UserPromptSubmit"), at: t0)
        board.apply(claude("Stop"), at: t0 + 1)
        XCTAssertEqual(board.visible(now: t0 + 60).count, 1)
        XCTAssertTrue(board.visible(now: t0 + AgentTaskBoard.finishedLinger + 2).isEmpty)
    }

    func testToolCallMidTurnCreatesTheCard() {
        var board = AgentTaskBoard()
        board.apply(claude("PreToolUse") { $0.toolName = "Edit"; $0.toolDetail = "App.swift" }, at: t0)
        XCTAssertEqual(board["claude:s1"]?.status, .working, "QuotaBar started after the prompt was sent")
    }

    func testTranscriptDigestCountsEachMessageOnce() {
        var digest = ClaudeTranscriptDigest()
        let usage = #"{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":50}"#
        let lines = [
            #"{"type":"custom-title","customTitle":"Liquid glass","sessionId":"s1"}"#,
            #"{"type":"assistant","effort":"medium","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"thinking"}],"usage":\#(usage)}}"#,
            #"{"type":"assistant","effort":"medium","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"text","text":"All done.\nDetails"}],"usage":\#(usage)}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"id":"m2","model":"claude-haiku-5-5","content":[],"usage":\#(usage)}}"#,
        ]
        for line in lines { digest.read(line: Data(line.utf8)) }
        XCTAssertEqual(digest.totalTokens, 1152)
        XCTAssertEqual(digest.outputTokens, 50)
        XCTAssertEqual(digest.model, "claude-opus-5-5")
        XCTAssertEqual(digest.lastText, "All done.")

        var board = AgentTaskBoard()
        board.apply(claude("UserPromptSubmit"), at: t0)
        board.update("claude:s1") { digest.apply(to: &$0) }
        XCTAssertEqual(board["claude:s1"]?.displayTitle, "Liquid glass")
        XCTAssertEqual(board["claude:s1"]?.modelLine, "Opus 5.5 · Medium")
    }

    // MARK: Codex

    func testCodexExecScriptLine() {
        XCTAssertEqual(CodexRolloutReader.commandLine("text(await tools.exec_command({cmd:`swift test`}))"), "swift test")
        XCTAssertEqual(CodexRolloutReader.commandLine("image((await tools.view_image({path:\"/a.png\"})).image_url)"), "view_image")
        XCTAssertEqual(CodexRolloutReader.commandLine("// @exec: {}\nconst a = 1"), "const a = 1")
        XCTAssertEqual(CodexRolloutReader.commandLine("{\"cmd\":\"ls\"}"), "ls")
    }

    func testCodexRolloutTurn() {
        var board = AgentTaskBoard()
        var reader = CodexRolloutReader(path: "/x/rollout-2026-12-06T03-16-11-01a24847-7379-7423-b671-252e628b084c.jsonl")
        XCTAssertEqual(reader.sessionID, "01a24847-7379-7423-b671-252e628b084c")
        let lines = [
            #"{"timestamp":"2026-12-06T03:16:11.000Z","type":"session_meta","payload":{"id":"01a24847-7379-7423-b671-252e628b084c","cwd":"/Users/me/site"}}"#,
            #"{"timestamp":"2026-12-06T03:16:12.000Z","type":"turn_context","payload":{"model":"gpt-6.2-astra","effort":"xhigh"}}"#,
            #"{"timestamp":"2026-12-06T03:16:12.000Z","type":"event_msg","payload":{"type":"task_started","started_at":1796508972}}"#,
            #"{"timestamp":"2026-12-06T03:16:13.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>x</environment_context>"},{"type":"input_text","text":"Build the Korean site"}]}}"#,
            #"{"timestamp":"2026-12-06T03:16:14.000Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"npm test\"}"}}"#,
            #"{"timestamp":"2026-12-06T03:16:20.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":22608,"output_tokens":248}}}}"#,
        ]
        let now = Date()
        for line in lines { reader.read(line: Data(line.utf8), into: &board, at: now) }
        var task = board["codex:01a24847-7379-7423-b671-252e628b084c"]
        XCTAssertEqual(task?.status, .working)
        XCTAssertEqual(task?.detail, "exec_command · npm test")
        XCTAssertEqual(task?.displayTitle, "Build the Korean site")
        XCTAssertEqual(task?.modelLine, "6.2 Astra · XHigh")
        XCTAssertEqual(task?.totalTokens, 22608)

        reader.read(line: Data(#"{"timestamp":"2026-12-06T03:20:00.000Z","type":"event_msg","payload":{"type":"task_complete","completed_at":1796509200,"last_agent_message":"Deployed."}}"#.utf8), into: &board, at: now)
        task = board["codex:01a24847-7379-7423-b671-252e628b084c"]
        XCTAssertEqual(task?.status, .completed)
        XCTAssertEqual(task?.detail, "Deployed.")
        XCTAssertEqual(task?.elapsed(now: now), 228)
    }

    func testModelNames() {
        XCTAssertEqual(AgentModelName.display("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(AgentModelName.display("claude-sonnet-4-5-20250929"), "Sonnet 4.5")
        XCTAssertEqual(AgentModelName.display("gpt-6.2-astra"), "6.2 Astra")
        XCTAssertEqual(AgentModelName.effort("xhigh"), "XHigh")
    }

    // MARK: Reading a growing file

    func testTailWaitsForWholeLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{\"a\":1}\n{\"b\":".utf8).write(to: url)
        var tail = JSONLTail(path: url.path)
        XCTAssertEqual(tail.read().count, 1)
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(Data("2}\n".utf8))
        try handle.close()
        let next = tail.read()
        XCTAssertEqual(next.map { String(decoding: $0, as: UTF8.self) }, ["{\"b\":2}"])
    }

    // MARK: Installing

    func testInstallKeepsEveryOtherHookAndRemoveTakesOnlyOurs() throws {
        let theirs: [String: Any] = ["type": "command", "command": "'/Apps/Other/hook' --claude-code"]
        let settings: [String: Any] = [
            "model": "opus",
            "hooks": ["PreToolUse": [["matcher": "*", "hooks": [theirs]]]],
        ]
        let command = ClaudeHookInstaller.command(helper: "/Users/me/Library/Application Support/QuotaBar/Hooks/QuotaBarHook")
        let installed = try ClaudeHookInstaller.installing(settings, command: command)
        XCTAssertTrue(ClaudeHookInstaller.isInstalled(installed, command: command))
        XCTAssertEqual(installed["model"] as? String, "opus")
        let pre = (installed["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]
        XCTAssertEqual(pre?.count, 2, "theirs, then ours")

        // Installing twice leaves one entry, not two.
        let again = try ClaudeHookInstaller.installing(installed, command: command)
        XCTAssertEqual(((again["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.count, 1)

        let removed = try ClaudeHookInstaller.removing(again)
        let hooks = removed["hooks"] as? [String: Any]
        XCTAssertEqual(hooks?.keys.sorted(), ["PreToolUse"])
        XCTAssertEqual(((hooks?["PreToolUse"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String,
                       "'/Apps/Other/hook' --claude-code")
    }

    func testMalformedHooksAreRefused() {
        XCTAssertThrowsError(try ClaudeHookInstaller.removing(["hooks": "nope"]))
    }

    func testInstallWritesAndUninstallRestores() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("settings.json")
        try Data(#"{"theme":"dark"}"#.utf8).write(to: url)
        let helper = "/tmp/QuotaBar/Hooks/QuotaBarHook"
        try ClaudeHookInstaller.install(helper: helper, at: url)
        XCTAssertTrue(ClaudeHookInstaller.installed(helper: helper, at: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path + ".quotabar-backup"))
        try ClaudeHookInstaller.uninstall(at: url)
        let back = try ClaudeHookInstaller.read(url)
        XCTAssertEqual(back.keys.sorted(), ["theme"])
    }

    func testUnreadableSettingsAreNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("settings.json")
        try Data("{ broken".utf8).write(to: url)
        XCTAssertThrowsError(try ClaudeHookInstaller.install(helper: "/tmp/QuotaBarHook", at: url))
        XCTAssertEqual(try String(contentsOf: url), "{ broken")
    }
}
