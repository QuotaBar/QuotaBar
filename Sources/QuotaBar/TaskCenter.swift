import AppKit
import QuotaCore

/// The island's task view: runs the engine while the island is in task
/// mode, and installs or removes QuotaBar's Claude Code hooks.
@MainActor
final class TaskCenter: ObservableObject {
    static let shared = TaskCenter()

    @Published private(set) var tasks: [AgentTask] = []
    @Published private(set) var claudeInstalled = false
    @Published private(set) var claudeHeard = false
    @Published private(set) var claudeError: String?

    /// The island resizes when the cards change, and opens when one needs
    /// to be seen.
    var onLayoutChange: (() -> Void)?
    var onAttention: (() -> Void)?

    private var engine: AgentTaskEngine?
    private var socket: AgentHookSocket?

    // MARK: Where things live

    /// `~/Library/Application Support/QuotaBar/Hooks`, the owner's alone.
    static var hooksDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuotaBar/Hooks", isDirectory: true)
    }
    static var helperPath: String { hooksDirectory.appendingPathComponent("QuotaBarHook").path }
    static var routePath: String { hooksDirectory.appendingPathComponent("route.json").path }
    static var socketPath: String { hooksDirectory.appendingPathComponent("events.sock").path }

    /// The helper shipped inside the bundle, beside the app's executable.
    static var bundledHelper: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/QuotaBarHook")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private init() {
        claudeInstalled = ClaudeHookInstaller.installed(helper: Self.helperPath)
    }

    // MARK: Running

    var isRunning: Bool { engine != nil }

    func setRunning(_ running: Bool) {
        if running { start() } else { stop() }
    }

    private func start() {
        guard engine == nil else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: Self.hooksDirectory, withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Self.hooksDirectory.path)
        // An update replaced the bundle: the copy the hooks run follows it.
        if claudeInstalled { try? refreshHelper() }

        let token = Self.makeToken()
        let engine = AgentTaskEngine(token: token)
        engine.onUpdate = { update in
            Task { @MainActor in TaskCenter.shared.receive(update) }
        }
        engine.onClaudeHeard = {
            Task { @MainActor in TaskCenter.shared.claudeHeard = true }
        }
        let socket = AgentHookSocket(path: Self.socketPath) { [weak engine] line in engine?.receive(line: line) }
        do {
            try socket.start()
            try writeRoute(token: token)
        } catch {
            claudeError = L10n.t("Could not open the hook socket.", "无法打开 hook 通道。")
        }
        engine.start(watchCodex: true)
        self.engine = engine
        self.socket = socket
    }

    private func stop() {
        engine?.stop()
        socket?.stop()
        engine = nil
        socket = nil
        if !tasks.isEmpty {
            tasks = []
            onLayoutChange?()
        }
    }

    private func receive(_ update: AgentTaskEngine.Update) {
        guard engine != nil else { return }
        let reshaped = tasks.map(\.id) != update.tasks.map(\.id)
            || tasks.map(\.subtasks.count) != update.tasks.map(\.subtasks.count)
        tasks = update.tasks
        if reshaped { onLayoutChange?() }
        if update.attention { onAttention?() }
    }

    func archive(_ id: String) {
        engine?.archive(id)
    }

    // MARK: Claude Code hooks

    func setClaudeHooks(_ on: Bool) {
        claudeError = nil
        do {
            if on {
                try refreshHelper()
                try ClaudeHookInstaller.install(helper: Self.helperPath)
            } else {
                try ClaudeHookInstaller.uninstall()
            }
        } catch ClaudeHookInstaller.Failure.unreadable, ClaudeHookInstaller.Failure.hooksMalformed {
            claudeError = L10n.t(
                "Claude Code's settings.json could not be read, so it was left as it is.",
                "无法读取 Claude Code 的 settings.json，已保持原样未修改。")
        } catch {
            claudeError = L10n.t("Could not update Claude Code's settings.", "无法更新 Claude Code 的设置。")
        }
        claudeInstalled = ClaudeHookInstaller.installed(helper: Self.helperPath)
    }

    /// Copies the bundled helper to its fixed place, which the hook command
    /// names: the bundle may move, that path does not.
    private func refreshHelper() throws {
        guard let source = Self.bundledHelper else { throw CocoaError(.fileNoSuchFile) }
        let manager = FileManager.default
        let target = URL(fileURLWithPath: Self.helperPath)
        try manager.createDirectory(at: Self.hooksDirectory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        if let old = manager.contents(atPath: target.path), let new = manager.contents(atPath: source.path), old == new {
            return
        }
        let staging = Self.hooksDirectory.appendingPathComponent(".QuotaBarHook-\(UUID().uuidString)")
        try manager.copyItem(at: source, to: staging)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging.path)
        if manager.fileExists(atPath: target.path) {
            _ = try manager.replaceItemAt(target, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: target)
        }
    }

    private func writeRoute(token: String) throws {
        let data = try JSONSerialization.data(withJSONObject: ["socket": Self.socketPath, "token": token])
        let url = URL(fileURLWithPath: Self.routePath)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
