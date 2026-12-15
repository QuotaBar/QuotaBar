import Foundation

// MARK: - Codex: the rollout log

/// Reads a Codex rollout (`~/.codex/sessions/**/rollout-*.jsonl`) a line at
/// a time onto the board. Codex has no hooks installed by QuotaBar: the log
/// it writes as it goes is the whole source, so this only watches.
public struct CodexRolloutReader: Sendable {
    /// The session, from the file name until `session_meta` names it.
    public private(set) var sessionID: String
    private var model: String?
    private var effort: String?

    public init(path: String) {
        sessionID = Self.sessionID(fromPath: path) ?? path
    }

    /// `rollout-2026-12-06T03-16-11-<uuid>.jsonl` → the uuid.
    public static func sessionID(fromPath path: String) -> String? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard name.hasPrefix("rollout-"), name.count > 36 else { return nil }
        return String(name.suffix(36))
    }

    /// Applies one line. Returns whether the board changed.
    @discardableResult
    public mutating func read(line: Data, into board: inout AgentTaskBoard, at now: Date) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String
        else { return false }
        let payload = object["payload"] as? [String: Any] ?? [:]
        let stamp = (object["timestamp"] as? String).flatMap(Self.parse) ?? now
        let id = "codex:\(sessionID)"

        switch type {
        case "session_meta":
            if let session = payload["id"] as? String, !session.isEmpty, board[id] == nil { sessionID = session }
            let cwd = payload["cwd"] as? String
            board.update("codex:\(sessionID)") { $0.cwd = cwd ?? $0.cwd }
            return false
        case "turn_context":
            model = payload["model"] as? String ?? model
            effort = payload["effort"] as? String ?? effort
            board.update(id) { task in
                task.model = model
                task.effort = effort
            }
            return board[id] != nil
        case "event_msg":
            return readEvent(payload, id: id, stamp: stamp, board: &board)
        case "response_item":
            return readItem(payload, id: id, stamp: stamp, board: &board)
        default:
            return false
        }
    }

    private mutating func readEvent(_ payload: [String: Any], id: String, stamp: Date, board: inout AgentTaskBoard) -> Bool {
        switch payload["type"] as? String {
        case "task_started":
            let started = (payload["started_at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? stamp
            var task = board.upsert(.codex, sessionID, at: started, create: .thinking)
            task.beginTurn(at: started)
            task.model = model ?? task.model
            task.effort = effort ?? task.effort
            task.updatedAt = stamp
            board.store(task)
            return true
        case "task_complete":
            guard board[id] != nil else { return false }
            let ended = (payload["completed_at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? stamp
            board.update(id) { task in
                task.end(.completed, at: ended)
                if let text = AgentText.line(payload["last_agent_message"] as? String) { task.detail = text }
                task.updatedAt = stamp
            }
            return true
        case "turn_aborted":
            guard board[id] != nil else { return false }
            board.update(id) { task in
                task.end(.interrupted, at: stamp)
                task.updatedAt = stamp
            }
            return true
        case "token_count":
            guard board[id] != nil,
                  let info = payload["info"] as? [String: Any],
                  let total = info["total_token_usage"] as? [String: Any]
            else { return false }
            board.update(id) { task in
                task.totalTokens = (total["total_tokens"] as? Int) ?? task.totalTokens
                task.outputTokens = (total["output_tokens"] as? Int) ?? task.outputTokens
                if task.turnOutputBase > task.outputTokens { task.turnOutputBase = 0 }
            }
            return true
        case "item_completed":
            guard let task = board[id], task.status.isRunning,
                  let item = payload["item"] as? [String: Any]
            else { return false }
            switch item["type"] as? String {
            case "Reasoning":
                board.update(id) { $0.status = .thinking; $0.updatedAt = stamp }
            case "AgentMessage":
                let text = Self.text(item["content"])
                board.update(id) { task in
                    if let text { task.detail = text }
                    task.status = .thinking
                    task.updatedAt = stamp
                }
            case "CommandExecution", "McpToolCall", "FileChange":
                board.update(id) { $0.status = .thinking; $0.updatedAt = stamp }
            case "ContextCompaction":
                board.update(id) { $0.status = .thinking; $0.updatedAt = stamp }
            default:
                return false
            }
            return true
        default:
            return false
        }
    }

    private mutating func readItem(_ payload: [String: Any], id: String, stamp: Date, board: inout AgentTaskBoard) -> Bool {
        switch payload["type"] as? String {
        case "function_call", "custom_tool_call":
            guard let task = board[id], task.status.isRunning else { return false }
            let name = payload["name"] as? String ?? "tool"
            let input = (payload["input"] as? String) ?? (payload["arguments"] as? String)
            let line = AgentText.line(Self.commandLine(input), limit: 140)
            board.update(id) { task in
                task.status = .working
                task.detail = line.map { "\(name) · \($0)" } ?? name
                task.updatedAt = stamp
            }
            return true
        case "message":
            guard payload["role"] as? String == "user", let task = board[id], task.promptTitle == nil else { return false }
            // The first thing the owner typed. Codex's own preambles, the
            // tagged blocks and the AGENTS.md it injects, are skipped.
            let typed = (payload["content"] as? [[String: Any]] ?? [])
                .compactMap { $0["text"] as? String }
                .first { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return !trimmed.hasPrefix("<") && !trimmed.hasPrefix("# AGENTS.md")
                }
            guard let prompt = AgentText.line(typed, limit: 120) else { return false }
            board.update(id) { $0.promptTitle = prompt }
            return true
        default:
            return false
        }
    }

    /// The command out of a tool call's input: JSON with a `cmd` or
    /// `command`, or the text itself.
    static func commandLine(_ input: String?) -> String? {
        guard let input else { return nil }
        if let data = input.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let cmd = object["cmd"] as? String { return cmd }
            if let command = object["command"] as? String { return command }
            if let command = object["command"] as? [String] { return command.joined(separator: " ") }
        }
        return scriptLine(input) ?? input
    }

    /// Codex's `exec` tool takes a script that calls other tools: the shell
    /// command it runs, else the first tool it calls, else its first line
    /// that is not a comment.
    static func scriptLine(_ script: String) -> String? {
        if let range = script.range(of: #"cmd\s*:\s*[`"']"#, options: .regularExpression) {
            let quote = script[script.index(before: range.upperBound)]
            let rest = script[range.upperBound...]
            return String(rest.prefix { $0 != quote })
        }
        if let range = script.range(of: #"tools\.[A-Za-z_]+"#, options: .regularExpression) {
            return String(script[range].dropFirst("tools.".count))
        }
        return script.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("//") }
    }

    static func text(_ content: Any?) -> String? {
        if let string = content as? String { return AgentText.line(string) }
        guard let blocks = content as? [[String: Any]] else { return nil }
        return blocks.compactMap { AgentText.line($0["text"] as? String) }.last
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let whole = ISO8601DateFormatter()

    private static func parse(_ stamp: String) -> Date? {
        fractional.date(from: stamp) ?? whole.date(from: stamp)
    }
}
