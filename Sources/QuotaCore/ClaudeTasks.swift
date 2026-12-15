import Foundation

// MARK: - Claude Code: hook events

/// One Claude Code hook event as the hook helper forwards it: a handful of
/// short fields, never the tool's full input or output.
public struct ClaudeHookEvent: Sendable, Equatable, Codable {
    public var event: String
    public var sessionID: String
    public var transcriptPath: String?
    public var cwd: String?
    public var toolName: String?
    /// A line about the tool call: the command, the file, the pattern.
    public var toolDetail: String?
    public var prompt: String?
    public var agentID: String?
    public var agentType: String?
    public var message: String?
    public var notificationType: String?

    enum CodingKeys: String, CodingKey {
        case event
        case sessionID = "session_id"
        case transcriptPath = "transcript_path"
        case cwd
        case toolName = "tool_name"
        case toolDetail = "tool_detail"
        case prompt
        case agentID = "agent_id"
        case agentType = "agent_type"
        case message
        case notificationType = "notification_type"
    }

    public init(event: String, sessionID: String, transcriptPath: String? = nil, cwd: String? = nil,
                toolName: String? = nil, toolDetail: String? = nil, prompt: String? = nil,
                agentID: String? = nil, agentType: String? = nil, message: String? = nil,
                notificationType: String? = nil)
    {
        self.event = event
        self.sessionID = sessionID
        self.transcriptPath = transcriptPath
        self.cwd = cwd
        self.toolName = toolName
        self.toolDetail = toolDetail
        self.prompt = prompt
        self.agentID = agentID
        self.agentType = agentType
        self.message = message
        self.notificationType = notificationType
    }

    /// "Bash · git status", "Read · Sources/App.swift".
    var toolLine: String? {
        guard let toolName else { return nil }
        guard let detail = AgentText.line(toolDetail, limit: 140) else { return toolName }
        return "\(toolName) · \(detail)"
    }
}

/// The hook events QuotaBar registers. Every one of them only reports: the
/// helper answers nothing, so Claude Code carries on exactly as it would.
public enum ClaudeHookEvents {
    public static let all = [
        "SessionStart", "SessionEnd", "UserPromptSubmit",
        "PreToolUse", "PostToolUse", "PostToolUseFailure",
        "PermissionRequest", "Notification",
        "Stop", "StopFailure",
        "SubagentStart", "SubagentStop",
        "PreCompact", "PostCompact",
    ]
    /// Events whose hook entry takes a tool matcher.
    public static let matched: Set<String> = ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"]
}

extension AgentTaskBoard {
    /// Moves a Claude Code session along by one hook event. Returns the task
    /// the event touched, if any.
    @discardableResult
    public mutating func apply(_ event: ClaudeHookEvent, at date: Date) -> AgentTask? {
        let id = "claude:\(event.sessionID)"
        switch event.event {
        case "SessionEnd":
            remove(id)
            return nil
        case "SessionStart":
            // A session is not a task until it is given something to do.
            update(id) { $0.cwd = event.cwd ?? $0.cwd }
            return tasks[id]
        default:
            break
        }

        // A subagent's tool calls report under the parent's session, with
        // the subagent's id: they move its row, not the card.
        if let agent = event.agentID, !agent.isEmpty, event.event != "SubagentStart", event.event != "SubagentStop" {
            guard tasks[id] != nil else { return nil }
            update(id) { task in
                guard let index = task.subtasks.firstIndex(where: { $0.id == agent }) else { return }
                switch event.event {
                case "PreToolUse": task.subtasks[index].status = .working
                    task.subtasks[index].detail = event.toolLine
                case "PostToolUse", "PostToolUseFailure": task.subtasks[index].status = .thinking
                case "PermissionRequest": task.subtasks[index].status = .waiting
                default: break
                }
                task.updatedAt = date
            }
            return tasks[id]
        }

        var task = upsert(.claude, event.sessionID, at: date, create: .thinking)
        if let cwd = event.cwd { task.cwd = cwd }
        if let path = event.transcriptPath { task.transcriptPath = path }
        let wasRunning = task.status.isRunning

        switch event.event {
        case "UserPromptSubmit":
            task.beginTurn(at: date)
            if let prompt = AgentText.line(event.prompt, limit: 120) {
                task.detail = prompt
                if task.promptTitle == nil { task.promptTitle = prompt }
            }
        case "PreToolUse":
            if !wasRunning { task.beginTurn(at: date) }
            task.status = .working
            task.detail = event.toolLine ?? task.detail
        case "PostToolUse", "PostToolUseFailure", "PostCompact":
            if !wasRunning { task.beginTurn(at: date) }
            task.status = .thinking
        case "PermissionRequest":
            if !wasRunning { task.beginTurn(at: date) }
            task.status = .waiting
            task.detail = event.toolLine ?? task.detail
        case "Notification":
            // Only the permission prompt needs the owner; "waiting for
            // input" after a finished turn is the turn being done.
            if event.notificationType == "permission_prompt", wasRunning {
                task.status = .waiting
                if let message = AgentText.line(event.message) { task.detail = message }
            }
        case "PreCompact":
            if wasRunning { task.status = .compacting }
        case "Stop":
            task.end(.completed, at: date)
        case "StopFailure":
            task.end(.failed, at: date)
            if let message = AgentText.line(event.message) { task.detail = message }
        case "SubagentStart":
            if let agent = event.agentID {
                if !wasRunning { task.beginTurn(at: date) }
                let name = event.agentType.flatMap { $0.isEmpty ? nil : $0 } ?? "Agent"
                if let index = task.subtasks.firstIndex(where: { $0.id == agent }) {
                    task.subtasks[index].status = .thinking
                } else {
                    task.subtasks.append(AgentSubtask(id: agent, name: name, status: .thinking))
                }
            }
        case "SubagentStop":
            if let agent = event.agentID, let index = task.subtasks.firstIndex(where: { $0.id == agent }) {
                task.subtasks[index].status = .completed
            }
        default:
            return tasks[id]
        }
        task.updatedAt = date
        store(task)
        return task
    }
}

// MARK: - Claude Code: the transcript

/// What the transcript adds to the hooks: the model, the effort, the tokens,
/// the latest reply and the session's title.
public struct ClaudeTranscriptDigest: Sendable, Equatable {
    public var model: String?
    public var effort: String?
    public var title: String?
    public var lastText: String?
    public var lastPrompt: String?
    public var totalTokens = 0
    public var outputTokens = 0
    /// Assistant messages already counted: a message is written once per
    /// content block, each line carrying the same usage.
    private var counted = Set<String>()

    public init() {}

    public mutating func read(line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String
        else { return }
        switch type {
        case "custom-title":
            if let title = object["customTitle"] as? String, !title.isEmpty { self.title = title }
        case "last-prompt":
            if let prompt = object["lastPrompt"] as? String { lastPrompt = AgentText.line(prompt, limit: 120) }
        case "assistant":
            // A subagent's own messages are its business, not the card's.
            if object["isSidechain"] as? Bool == true { return }
            guard let message = object["message"] as? [String: Any] else { return }
            if let model = message["model"] as? String, !model.isEmpty, !model.hasPrefix("<") { self.model = model }
            if let effort = object["effort"] as? String, !effort.isEmpty { self.effort = effort }
            if let content = message["content"] as? [[String: Any]] {
                for block in content where block["type"] as? String == "text" {
                    if let text = AgentText.line(block["text"] as? String) { lastText = text }
                }
            }
            if let id = message["id"] as? String, let usage = message["usage"] as? [String: Any], !counted.contains(id) {
                counted.insert(id)
                func count(_ key: String) -> Int { (usage[key] as? Int) ?? 0 }
                let output = count("output_tokens")
                outputTokens += output
                totalTokens += count("input_tokens") + count("cache_creation_input_tokens")
                    + count("cache_read_input_tokens") + output
            }
        default:
            break
        }
    }

    /// Lays the digest onto the task it was read for.
    public func apply(to task: inout AgentTask) {
        if let model { task.model = model }
        if let effort { task.effort = effort }
        if let title { task.title = title }
        if task.promptTitle == nil, let lastPrompt { task.promptTitle = lastPrompt }
        task.totalTokens = totalTokens
        task.outputTokens = outputTokens
        // The last reply is the line to show once the turn is over, and
        // while it thinks between tools.
        if let lastText, task.status == .completed || task.status == .thinking { task.detail = lastText }
    }
}

// MARK: - Reading a growing JSONL file

/// Reads what has been appended to a log since the last call, a whole line
/// at a time. A line still being written waits for the next call.
public struct JSONLTail: Sendable {
    public let path: String
    public private(set) var offset: UInt64
    private var pending = Data()

    public init(path: String, from offset: UInt64 = 0) {
        self.path = path
        self.offset = offset
    }

    /// Starts `bytes` before the end, at the next line, for a file whose
    /// beginning does not matter.
    public static func near(end bytes: UInt64, of path: String) -> JSONLTail {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
        var tail = JSONLTail(path: path, from: size > bytes ? size - bytes : 0)
        tail.skipPartial = size > bytes
        return tail
    }

    private var skipPartial = false

    /// New complete lines, at most `limit` bytes read per call.
    public mutating func read(limit: Int = 8 << 20) -> [Data] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        // Truncated or replaced: start again.
        if size < offset {
            offset = 0
            pending = Data()
        }
        guard size > offset else { return [] }
        try? handle.seek(toOffset: offset)
        let chunk = handle.readData(ofLength: min(limit, Int(size - offset)))
        offset += UInt64(chunk.count)
        pending.append(chunk)
        var lines: [Data] = []
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            let line = pending[start..<newline]
            if skipPartial {
                skipPartial = false
            } else if !line.isEmpty {
                lines.append(Data(line))
            }
            start = pending.index(after: newline)
        }
        pending = Data(pending[start...])
        return lines
    }
}
