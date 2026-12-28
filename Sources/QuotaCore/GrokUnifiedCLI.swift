import Foundation

/// The plan usage as Grok Build 2's CLI reports it: `grok usage --json`.
///
/// That build signs in through Cursor (`cursor::session` in
/// `~/.grok/auth.json`), and xAI's billing endpoint refuses its token. Only
/// the CLI can renew the sign-in, so the CLI is asked, under its own: it
/// sends no prompt and spends nothing. In 1.x `usage` is another command,
/// about one session, so an older CLI is not asked.
enum GrokUnifiedCLI {
    enum Reading {
        case usage(UsageSnapshot)
        /// No grok 2 on this Mac.
        case missing
        /// It answered without a figure: `{"status":"modelEndpoint"}`, when
        /// it runs on a SuperGrok subscription instead of the Cursor sign-in.
        case noFigure
        /// Signed out, offline, or no answer in time.
        case failed
    }

    static func executables(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        var seen = Set<String>()
        return [
            home.appendingPathComponent(".grok/bin/grok"),
            home.appendingPathComponent(".local/bin/grok"),
            URL(fileURLWithPath: "/opt/homebrew/bin/grok"),
            URL(fileURLWithPath: "/usr/local/bin/grok"),
        ].filter {
            FileManager.default.isExecutableFile(atPath: $0.path)
                && seen.insert($0.resolvingSymlinksInPath().path).inserted
        }
    }

    /// `grok 2.0.25 (…) [unified]`
    static func isSupported(version text: String) -> Bool {
        guard let range = text.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression),
              let major = text[range].split(separator: ".").first.flatMap({ Int($0) })
        else { return false }
        return major >= 2
    }

    static func read() async -> Reading {
        await Task.detached(priority: .utility) { read(executables: executables()) }.value
    }

    static func read(executables: [URL]) -> Reading {
        for grok in executables {
            guard let version = run(grok, ["--version"], timeout: 10), version.status == 0,
                  isSupported(version: String(decoding: version.output, as: UTF8.self))
            else { continue }
            guard let result = run(grok, ["usage", "--json"], timeout: 45), result.status == 0 else { return .failed }
            return parse(result.output)
        }
        return .missing
    }

    /// `{"status":"ok","plan":"Premium","period":"weekly","usedPercent":26.11,
    /// "resetsAt":"2026-12-06T14:10:02Z","payAsYouGo":{…},"partialFailure":null}`
    static func parse(_ data: Data) -> Reading {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = root["status"] as? String
        else { return .failed }
        guard status == "ok" else { return status == "modelEndpoint" ? .noFigure : .failed }
        guard let percent = root["usedPercent"] as? Double, percent.isFinite, percent >= 0 else { return .noFigure }
        let period = (root["period"] as? String)?.lowercased()
        let (title, seconds): (String, Int?) = switch period {
        case "weekly": (L10n.t("Weekly credits", "每周额度"), 7 * 86_400)
        case "monthly": (L10n.t("Monthly credits", "每月额度"), nil)
        default: (L10n.t("Credits", "额度"), nil)
        }
        let plan = (root["plan"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .usage(UsageSnapshot(
            planName: plan?.isEmpty == false ? plan : nil,
            windows: [UsageWindow(
                title: title, usedPercent: percent,
                resetsAt: Dates.parseAny(root["resetsAt"] as? String), windowSeconds: seconds)]))
    }

    static func message(_ reading: Reading) -> String {
        switch reading {
        case .missing:
            return L10n.t(
                "The grok CLI is signed in through Cursor, and that usage is read by running Grok Build 2 or later, which was not found on this Mac.",
                "grok CLI 用的是 Cursor 登录，读取用量需要 Grok Build 2 或更高版本，这台 Mac 上没有找到。")
        case .noFigure:
            return L10n.t(
                "The grok CLI did not report how much of the plan is used. Paste a SuperGrok token in Settings to read it directly.",
                "grok CLI 没有给出套餐用量。可在设置里粘贴 SuperGrok 的 token 直接读取。")
        default:
            return L10n.t(
                "The grok CLI could not read the plan usage. Run `grok usage` once in a terminal; if it asks, sign in again.",
                "grok CLI 没有读到套餐用量。在终端运行一次 `grok usage`，如果它要求，重新登录。")
        }
    }

    /// Output goes to a file, not a pipe: the CLI may start a background
    /// service, which would hold a pipe open long after the answer.
    private static func run(_ binary: URL, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: Data)? {
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent("quotabar-grok-\(UUID().uuidString)")
        guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: file)
        else { return nil }
        defer {
            try? handle.close()
            try? fm.removeItem(at: file)
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.currentDirectoryURL = CLIRenewal.workingDirectory("grok-renewal")
        // The CLI's own home and sign-in, not one a parent shell pointed at.
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in !key.hasPrefix("GROK_") && key != "XAI_API_KEY" }
        environment.merge(ToolRunner.proxyEnvironment(inherited: environment)) { current, _ in current }
        // Reading a quota must not install an update.
        environment["GROK_DISABLE_AUTOUPDATER"] = "1"
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        guard !process.isRunning else {
            process.terminate()
            return nil
        }
        return (process.terminationStatus, (try? Data(contentsOf: file)) ?? Data())
    }
}
