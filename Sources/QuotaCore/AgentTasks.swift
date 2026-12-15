import Foundation

// MARK: - Agent tasks: what the coding agents on this Mac are doing

/// Which agent a task belongs to.
public enum AgentSource: String, Sendable, Codable, CaseIterable {
    case claude
    case codex
}

/// Where a task's current turn stands.
public enum AgentTaskStatus: String, Sendable, Codable, Equatable {
    case thinking
    case working
    case compacting
    case waiting
    case completed
    case failed
    case interrupted

    /// Still going: the agent will report again without being asked.
    public var isRunning: Bool {
        switch self {
        case .thinking, .working, .compacting, .waiting: true
        case .completed, .failed, .interrupted: false
        }
    }

    public var label: String {
        switch self {
        case .thinking: L10n.t("Thinking", "思考中")
        case .working: L10n.t("Working", "执行中")
        case .compacting: L10n.t("Compacting", "压缩中")
        case .waiting: L10n.t("Needs you", "等待确认")
        case .completed: L10n.t("Done", "已完成")
        case .failed: L10n.t("Failed", "失败")
        case .interrupted: L10n.t("Stopped", "已中断")
        }
    }
}

/// A subagent the task started, shown as a row under it.
public struct AgentSubtask: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var status: AgentTaskStatus
    public var detail: String?

    public init(id: String, name: String, status: AgentTaskStatus, detail: String? = nil) {
        self.id = id
        self.name = name
        self.status = status
        self.detail = detail
    }
}

/// One agent session, as the island shows it: its current turn.
public struct AgentTask: Sendable, Equatable, Identifiable {
    /// `<source>:<session id>`.
    public var id: String
    public var source: AgentSource
    public var sessionID: String
    public var title: String?
    /// The first prompt seen, standing in for a title until one turns up.
    public var promptTitle: String?
    public var status: AgentTaskStatus
    /// The latest thing worth a line: a tool call, the last reply.
    public var detail: String?
    public var model: String?
    public var effort: String?
    public var cwd: String?
    public var transcriptPath: String?
    public var turnStartedAt: Date
    public var endedAt: Date?
    public var updatedAt: Date
    /// Every token the session has moved: input, cache and output.
    public var totalTokens: Int = 0
    public var outputTokens: Int = 0
    /// `outputTokens` when the turn began, for the turn's output rate.
    public var turnOutputBase: Int = 0
    public var subtasks: [AgentSubtask] = []

    public init(source: AgentSource, sessionID: String, status: AgentTaskStatus, at date: Date) {
        self.id = "\(source.rawValue):\(sessionID)"
        self.source = source
        self.sessionID = sessionID
        self.status = status
        self.turnStartedAt = date
        self.updatedAt = date
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let promptTitle, !promptTitle.isEmpty { return promptTitle }
        if let cwd, !cwd.isEmpty { return (cwd as NSString).lastPathComponent }
        return source == .claude ? "Claude Code" : "Codex"
    }

    /// "Opus 5.5 · Medium".
    public var modelLine: String? {
        let parts = [model.map(AgentModelName.display), effort.map(AgentModelName.effort)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public func elapsed(now: Date) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(turnStartedAt))
    }

    /// Output tokens a second over the current turn; nil before there is
    /// enough of it to mean anything.
    public func outputRate(now: Date) -> Double? {
        let seconds = elapsed(now: now)
        let produced = outputTokens - turnOutputBase
        guard seconds >= 3, produced > 0 else { return nil }
        return Double(produced) / seconds
    }

    mutating func beginTurn(at date: Date) {
        status = .thinking
        turnStartedAt = date
        endedAt = nil
        turnOutputBase = outputTokens
        subtasks = []
    }

    mutating func end(_ status: AgentTaskStatus, at date: Date) {
        self.status = status
        endedAt = date
        for index in subtasks.indices where subtasks[index].status.isRunning {
            subtasks[index].status = status == .completed ? .completed : .interrupted
        }
    }
}

// MARK: - Model names

public enum AgentModelName {
    /// `claude-opus-5-5` → "Opus 5.5", `gpt-6.2-astra` → "6.2 Astra".
    public static func display(_ raw: String) -> String {
        var name = raw.lowercased()
        // A trailing date stamp says nothing a reader needs.
        if let range = name.range(of: #"-\d{8}$"#, options: .regularExpression) { name.removeSubrange(range) }
        if name.hasPrefix("claude-") {
            let parts = name.dropFirst("claude-".count).split(separator: "-")
            let words = parts.filter { !$0.allSatisfy(\.isNumber) }.map { $0.capitalized }
            let version = parts.filter { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
            return (words + (version.isEmpty ? [] : [version])).joined(separator: " ")
        }
        if name.hasPrefix("gpt-") {
            return name.dropFirst("gpt-".count).split(separator: "-").map { part in
                part.first?.isNumber == true ? String(part) : part.capitalized
            }.joined(separator: " ")
        }
        return raw
    }

    public static func effort(_ raw: String) -> String {
        switch raw.lowercased() {
        case "xhigh": "XHigh"
        case "max": "Max"
        default: raw.capitalized
        }
    }
}

// MARK: - The board

/// Every task the island knows of, and the rules that move them.
///
/// Pure: events come in with their time, nothing here reads a clock, a
/// file or a socket, so each rule can be tested on its own.
public struct AgentTaskBoard: Sendable, Equatable {
    public private(set) var tasks: [String: AgentTask] = [:]
    /// Turns put away from the island: task id → when its turn began. A new
    /// turn brings the card back.
    private var archived: [String: Date] = [:]

    /// How long a finished turn stays on the island.
    public static let finishedLinger: TimeInterval = 30 * 60

    public init() {}

    public subscript(id: String) -> AgentTask? { tasks[id] }

    /// What the island shows: needing the owner first, then running, then
    /// the rest; most recent first within each.
    public func visible(now: Date) -> [AgentTask] {
        tasks.values
            .filter { task in
                if let at = archived[task.id], at == task.turnStartedAt { return false }
                if task.status.isRunning { return true }
                return now.timeIntervalSince(task.endedAt ?? task.updatedAt) < Self.finishedLinger
            }
            .sorted { a, b in
                let ra = rank(a.status), rb = rank(b.status)
                if ra != rb { return ra < rb }
                return a.updatedAt > b.updatedAt
            }
    }

    private func rank(_ status: AgentTaskStatus) -> Int {
        switch status {
        case .waiting: 0
        case .thinking, .working, .compacting: 1
        case .completed, .failed, .interrupted: 2
        }
    }

    public mutating func archive(_ id: String) {
        guard let task = tasks[id] else { return }
        archived[id] = task.turnStartedAt
    }

    public mutating func update(_ id: String, _ change: (inout AgentTask) -> Void) {
        guard var task = tasks[id] else { return }
        change(&task)
        tasks[id] = task
    }

    mutating func upsert(_ source: AgentSource, _ session: String, at date: Date, create status: AgentTaskStatus) -> AgentTask {
        let id = "\(source.rawValue):\(session)"
        if let task = tasks[id] { return task }
        let task = AgentTask(source: source, sessionID: session, status: status, at: date)
        tasks[id] = task
        return task
    }

    mutating func store(_ task: AgentTask) { tasks[task.id] = task }

    mutating func remove(_ id: String) {
        tasks[id] = nil
        archived[id] = nil
    }

    /// Drops what has been off the island long enough to forget.
    public mutating func prune(now: Date) {
        for (id, task) in tasks where !task.status.isRunning {
            if now.timeIntervalSince(task.endedAt ?? task.updatedAt) > Self.finishedLinger * 4 {
                remove(id)
            }
        }
    }
}

// MARK: - Text helpers

enum AgentText {
    /// One line, trimmed, at most `limit` characters.
    static func line(_ text: String?, limit: Int = 160) -> String? {
        guard let text else { return nil }
        let first = text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first else { return nil }
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
    }
}
