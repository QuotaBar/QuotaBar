import Darwin
import Foundation

// MARK: - The engine: the board, fed from the hooks and the logs

/// Owns the board and everything that feeds it: the hook socket's lines,
/// each Claude session's transcript, each Codex rollout. Every method runs
/// on `queue`; what the island needs comes out through `onUpdate`.
public final class AgentTaskEngine: @unchecked Sendable {
    public struct Update: Sendable {
        public var tasks: [AgentTask]
        /// A turn just finished, failed, or started waiting on the owner.
        public var attention: Bool
    }

    public let queue = DispatchQueue(label: "bar.quota.tasks", qos: .utility)
    public var onUpdate: (@Sendable (Update) -> Void)?
    /// A hook line arrived with the right token this run.
    public private(set) var claudeHeard = false
    public var onClaudeHeard: (@Sendable () -> Void)?

    private var board = AgentTaskBoard()
    private var token: String
    private var transcripts: [String: (tail: JSONLTail, digest: ClaudeTranscriptDigest)] = [:]
    private var rollouts: [String: (tail: JSONLTail, reader: CodexRolloutReader)] = [:]
    private var codexTitlesAsked: [String: Date] = [:]
    private var codexBaselined = false
    private var lastStatuses: [String: AgentTaskStatus] = [:]
    private var lastSignature = ""
    private var timer: DispatchSourceTimer?
    private let codexHome: URL

    public init(token: String, codexHome: URL = AgentTaskEngine.defaultCodexHome()) {
        self.token = token
        self.codexHome = codexHome
    }

    public static func defaultCodexHome() -> URL {
        if let home = ProcessInfo.processInfo.environment["CODEX_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    public func start(watchCodex: Bool) {
        queue.async { [self] in
            timer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.2, repeating: 1.0, leeway: .milliseconds(250))
            var tick = 0
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                tick += 1
                self.readTranscripts()
                // The logs are listed every other second; a busy file is
                // read on each.
                if watchCodex, tick % 2 == 1 { self.scanCodex() }
                if watchCodex { self.readRollouts() }
                if tick % 10 == 0 { self.askCodexTitles() }
                if tick % 60 == 0 { self.board.prune(now: Date()) }
                self.publish()
            }
            timer.resume()
            self.timer = timer
        }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
        }
    }

    public func archive(_ id: String) {
        queue.async { [self] in
            board.archive(id)
            publish(force: true)
        }
    }

    // MARK: Hook lines

    /// One line from the socket. Ignored unless it carries this run's token.
    public func receive(line: Data) {
        queue.async { [self] in
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["token"] as? String == token,
                  let event = try? JSONDecoder().decode(ClaudeHookEvent.self, from: line)
            else { return }
            if !claudeHeard {
                claudeHeard = true
                onClaudeHeard?()
            }
            let now = Date()
            board.apply(event, at: now)
            let id = "claude:\(event.sessionID)"
            if event.event == "SessionEnd" { transcripts[id] = nil }
            if transcripts[id] == nil, let path = board[id]?.transcriptPath {
                transcripts[id] = (JSONLTail(path: path), ClaudeTranscriptDigest())
            }
            readTranscript(id)
            publish()
        }
    }

    // MARK: Claude transcripts

    private func readTranscripts() {
        for id in transcripts.keys where board[id]?.status.isRunning == true {
            readTranscript(id)
        }
    }

    private func readTranscript(_ id: String) {
        guard var entry = transcripts[id] else { return }
        // A long session's file is read in pieces, a few a tick, so the
        // first read of a big one does not hold everything else up.
        for _ in 0..<4 {
            let lines = entry.tail.read(limit: 4 << 20)
            if lines.isEmpty { break }
            for line in lines { entry.digest.read(line: line) }
        }
        transcripts[id] = entry
        board.update(id) { entry.digest.apply(to: &$0) }
    }

    // MARK: Codex rollouts

    private func scanCodex() {
        let now = Date()
        let calendar = Calendar.current
        let sessions = codexHome.appendingPathComponent("sessions")
        // Today's folder and yesterday's: a session past midnight keeps
        // writing to the day it began.
        var files: [URL] = []
        for back in 0...1 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let folder = sessions
                .appendingPathComponent(String(format: "%04d", parts.year ?? 0))
                .appendingPathComponent(String(format: "%02d", parts.month ?? 0))
                .appendingPathComponent(String(format: "%02d", parts.day ?? 0))
            let found = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            files += found.filter { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }
        }
        for file in files where rollouts[file.path] == nil {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            // At launch only what moved lately; after that, every new file
            // from its first line.
            if !codexBaselined, now.timeIntervalSince(modified) > 20 * 60 { continue }
            let tail = codexBaselined ? JSONLTail(path: file.path) : JSONLTail.near(end: 4 << 20, of: file.path)
            rollouts[file.path] = (tail, CodexRolloutReader(path: file.path))
        }
        if !codexBaselined {
            readRollouts()
            codexBaselined = true
            askCodexTitles()
            // What was already finished at launch is not news.
            lastStatuses = board.tasks.mapValues(\.status)
        }
    }

    private func readRollouts() {
        let now = Date()
        for (path, var entry) in rollouts {
            let lines = entry.tail.read(limit: 4 << 20)
            guard !lines.isEmpty else { continue }
            for line in lines { entry.reader.read(line: line, into: &board, at: now) }
            rollouts[path] = entry
        }
    }

    /// Codex keeps each thread's title in its state database.
    private func askCodexTitles() {
        let now = Date()
        let wanted = board.tasks.values.filter { task in
            guard task.source == .codex, task.title == nil else { return false }
            return now.timeIntervalSince(codexTitlesAsked[task.id] ?? .distantPast) > 30
        }
        guard !wanted.isEmpty else { return }
        for task in wanted { codexTitlesAsked[task.id] = now }
        let titles = CodexThreadTitles.read(ids: wanted.map(\.sessionID), codexHome: codexHome)
        for task in wanted {
            if let title = titles[task.sessionID] { board.update(task.id) { $0.title = title } }
        }
    }

    // MARK: Out to the island

    private func publish(force: Bool = false) {
        let now = Date()
        let visible = board.visible(now: now)
        var attention = false
        var statuses: [String: AgentTaskStatus] = [:]
        for task in board.tasks.values {
            statuses[task.id] = task.status
            let before = lastStatuses[task.id]
            if before != task.status, before != nil || task.status == .waiting {
                switch task.status {
                case .completed, .failed, .waiting: attention = true
                default: break
                }
            }
        }
        lastStatuses = statuses
        // Elapsed time and rates are drawn from the clock by the view; only
        // a change in what the cards say is sent.
        let signature = visible.map { task in
            "\(task.id)|\(task.status)|\(task.detail ?? "")|\(task.displayTitle)|\(task.modelLine ?? "")|\(task.totalTokens)|"
                + task.subtasks.map { "\($0.id)\($0.status)\($0.detail ?? "")" }.joined()
        }.joined(separator: "\n")
        guard force || attention || signature != lastSignature else { return }
        lastSignature = signature
        onUpdate?(Update(tasks: visible, attention: attention))
    }
}

// MARK: - Codex thread titles

public enum CodexThreadTitles {
    public static func read(ids: [String], codexHome: URL) -> [String: String] {
        let safe = ids.filter { $0.allSatisfy { $0.isHexDigit || $0 == "-" } }
        guard !safe.isEmpty else { return [:] }
        let database = (try? FileManager.default.contentsOfDirectory(atPath: codexHome.path))?
            .filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            .first
        guard let database else { return [:] }
        let list = safe.map { "'\($0)'" }.joined(separator: ",")
        let rows = SQLiteRead.rows(
            inFile: codexHome.appendingPathComponent(database).path,
            query: "select id, coalesce(nullif(name, ''), nullif(title, '')) from threads where id in (\(list))",
            immutable: false)
        var titles: [String: String] = [:]
        for row in rows where row.count == 2 {
            if let id = row[0], let title = row[1].flatMap({ AgentText.line($0, limit: 80) }) { titles[id] = title }
        }
        return titles
    }
}

// MARK: - The hook socket

/// The private Unix socket the hook helper writes to: a directory only the
/// owner can enter, a socket only the owner can open, one JSON line per
/// connection.
public final class AgentHookSocket: @unchecked Sendable {
    public let path: String
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "bar.quota.tasks.socket")
    private let onLine: @Sendable (Data) -> Void

    public init(path: String, onLine: @escaping @Sendable (Data) -> Void) {
        self.path = path
        self.onLine = onLine
    }

    public func start() throws {
        stop()
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    public func stop() {
        source?.cancel()
        source = nil
        if listener >= 0 { unlink(path) }
        listener = -1
    }

    private func accept() {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { return }
            // Only this user's processes may talk to the app.
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
                close(client)
                continue
            }
            var nosigpipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let flags = fcntl(client, F_GETFL)
            _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK)
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while data.count < 64 << 10 {
                let n = read(client, &buffer, buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
                if buffer[n - 1] == 0x0A { break }
            }
            close(client)
            for line in data.split(separator: 0x0A) where !line.isEmpty { onLine(Data(line)) }
        }
    }
}
