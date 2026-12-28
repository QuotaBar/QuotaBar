import Foundation

// MARK: - The Antigravity CLI

/// The quota as the Antigravity CLI (`agy`) reports it: `agy usage --json`,
/// which Google documents for scripts from agy 1.5.22
/// (antigravity.google/docs/cli/commands/usage/). It runs the unmodified CLI
/// under its own sign-in, sends no prompt and spends nothing; it is run in an
/// empty folder of its own, so no project's settings or tools come with it.
/// Starting agy takes a few seconds, so a reading is kept for five minutes.
///
/// An agy older than that is not asked: to one without the command, `usage`
/// could be a prompt. The copy T3 Code downloads (`antigravity`, the same
/// CLI) counts as one too, for a Mac with no `agy` of its own.
enum AntigravityCLI {
    static let maxAge: TimeInterval = 300
    /// The first agy with `usage --json`.
    static let minimumVersion = [1, 5, 22]

    enum Reading {
        case quota(UsageSnapshot)
        /// No agy on this Mac.
        case missing
        /// Every agy here is older than `minimumVersion`.
        case outdated
        /// Signed in, but Google gives nothing until the owner verifies the
        /// account on its page.
        case unverified(URL?)
        /// agy is signed out, or did not answer within a minute and a half.
        case failed
    }

    /// Every agy on this Mac, the owner's own first.
    static func executables() -> [String] {
        [ToolRunner.locate("agy"), geminiBundled()].compactMap { $0 } + t3Binaries().map(\.path)
    }

    /// The `agy` Gemini.app ships (issue #11, CodexBar #5113): the same
    /// CLI, for when none is on the PATH.
    static func geminiBundled(paths: [String] = AntigravityLocal.geminiAppPaths) -> String? {
        paths.lazy.map { URL(fileURLWithPath: $0).appendingPathComponent("Contents/Helpers/agy").path }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The Antigravity CLI T3 Code downloads for itself, for a Mac that signs
    /// in to Google only through T3: the one it runs now, then any other it
    /// keeps.
    static func t3Binaries(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let root = home.appendingPathComponent(".t3/tools/antigravity-acp/darwin-arm64", isDirectory: true)
        let versions = root.appendingPathComponent("versions", isDirectory: true)
        let active = (try? Data(contentsOf: root.appendingPathComponent("active.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["releaseId"] as? String
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []).sorted()
        let ordered = (active.map { [$0] } ?? []) + all.filter { $0 != active }
        return ordered.map { versions.appendingPathComponent($0).appendingPathComponent("antigravity") }
            .filter { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// `1.5.30` → whether `usage --json` is there. Anything but a plain
    /// version number is not taken for one.
    static func isSupported(version raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else { return false }
        return !text.split(separator: ".").compactMap { Int($0) }.lexicographicallyPrecedes(minimumVersion)
    }

    /// agy checks for a new version whenever it starts and installs one if
    /// there is, a download of gigabytes behind a quota read nobody asked to
    /// update anything. It takes only "true" here — "1" is ignored.
    static var environment: [String: String] { environment() }

    /// The proxy comes with every CLI QuotaBar runs (`ToolRunner`); spelled
    /// out here too, so what agy is handed can be checked on its own.
    static func environment(
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        configured: ProxySpec? = HTTP.configuredProxy,
        system: () -> String? = SystemProxy.https) -> [String: String]
    {
        ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"]
            .merging(ToolRunner.proxyEnvironment(inherited: inherited, configured: configured, system: system)) { kept, _ in kept }
    }

    private static let cache = Cache()

    static func read(now: Date = .now) async -> Reading {
        if let cached = cache.reading(now: now) { return .quota(cached) }
        let found = executables()
        let reading = await Task.detached { read(executables: found) }.value
        if case let .quota(snapshot) = reading { cache.store(snapshot, now: now) }
        return reading
    }

    /// Asks the first agy new enough.
    static func read(executables: [String]) -> Reading {
        guard !executables.isEmpty else { return .missing }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("QuotaBar-agy-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        // A signed-out agy opens the browser to sign in. A refresh in the
        // background must not, so the `open` it finds first does nothing.
        let open = folder.appendingPathComponent("open").path
        guard fm.createFile(atPath: open, contents: Data("#!/bin/sh\nexit 1\n".utf8), attributes: [.posixPermissions: 0o700])
        else { return .failed }
        var environment = environment
        environment["PATH"] = ([folder.path] + ToolRunner.searchPaths + [ProcessInfo.processInfo.environment["PATH"] ?? ""])
            .joined(separator: ":")
        environment["BROWSER"] = open

        var sawVersion = false
        for agy in executables {
            guard let version = ToolRunner.run(agy, ["--version"], timeout: 10, in: folder, environment: environment),
                  version.status == 0
            else { continue }
            sawVersion = true
            guard isSupported(version: String(decoding: version.output, as: UTF8.self)) else { continue }
            // Why there is no quota is said on the error stream only.
            let errors = folder.appendingPathComponent("errors")
            fm.createFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let handle = try? FileHandle(forWritingTo: errors)
            defer { try? handle?.close() }
            guard let result = ToolRunner.run(
                agy, ["usage", "--json"], timeout: 90, in: folder, environment: environment, errorsTo: handle ?? .nullDevice)
            else { return .failed }
            if result.status == 0, let snapshot = try? parseReport(result.output) { return .quota(snapshot) }
            return refusal((try? String(contentsOf: errors, encoding: .utf8)) ?? "")
        }
        return sawVersion ? .outdated : .failed
    }

    /// `Error: Eligibility check failed: … Verify your account to continue.`
    /// and the page to do it on. Only a page of Google's sign-in is taken:
    /// the card opens it.
    static func refusal(_ errors: String) -> Reading {
        guard errors.localizedCaseInsensitiveContains("verify your account") else { return .failed }
        let page = errors.split(whereSeparator: \.isWhitespace).lazy
            .compactMap { URL(string: String($0)) }
            .first { $0.scheme == "https" && $0.host == "accounts.google.com" && $0.user == nil }
        return .unverified(page)
    }

    /// `{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":
    /// "Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.86,
    /// "reset_time":"2026-09-17T18:40:27Z"},{"window":"5h",…}]},{"name":
    /// "Claude and GPT models",…}]}}}` — the same groups the app's own quota
    /// summary has, so the card reads the same whichever one answered.
    static func parseReport(_ data: Data) throws -> UsageSnapshot {
        struct Bucket: Decodable {
            let id: String?
            let window: String?
            let remainingFraction: Double?
            let resetTime: String?
            let disabled: Bool?
        }
        struct Group: Decodable {
            let name: String?
            let description: String?
            let buckets: [Bucket]?
        }
        struct Usage: Decodable { let groups: [Group]? }
        struct Command: Decodable {
            let name: String?
            let data: Usage?
        }
        struct Report: Decodable {
            let status: String?
            let command: Command?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let report = try? decoder.decode(Report.self, from: data),
              report.status == "SUCCESS", report.command?.name == "usage"
        else { throw ProviderError.badResponse }
        var windows: [UsageWindow] = []
        for group in report.command?.data?.groups ?? [] {
            let scope = AntigravityLocal.groupName(group.name)
            let buckets = (group.buckets ?? []).compactMap { bucket -> (Int, Bucket)? in
                guard bucket.disabled != true, bucket.remainingFraction != nil,
                      let seconds = AntigravityLocal.windowSeconds(bucket.window ?? bucket.id)
                else { return nil }
                return (seconds, bucket)
            }
            for (seconds, bucket) in buckets.sorted(by: { $0.0 < $1.0 }) {
                let remaining = min(max(bucket.remainingFraction ?? 0, 0), 1)
                windows.append(UsageWindow(
                    title: "\(WindowTitle.forSeconds(seconds)) · \(scope)",
                    usedPercent: (1 - remaining) * 100,
                    resetsAt: resetDate(bucket.resetTime),
                    windowSeconds: seconds,
                    scope: scope,
                    note: models(group.description)))
            }
        }
        guard !windows.isEmpty else { throw ProviderError.badResponse }
        return UsageSnapshot(windows: windows, source: "agy")
    }

    /// "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5" → the
    /// models, for the row's hover; any other sentence is not shown.
    static func models(_ description: String?) -> String? {
        let prefix = "Models within this group: "
        guard let description, description.hasPrefix(prefix) else { return nil }
        let names = description.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return names.isEmpty ? nil : names
    }

    /// A group nobody has used yet comes with `1970-01-01T00:00:00Z`, the
    /// timestamp at its zero value: no reset, not one long past.
    static func resetDate(_ raw: String?) -> Date? {
        guard let date = LocalCredentials.parseFlexibleISO(raw), date.timeIntervalSince1970 > 86_400 else { return nil }
        return date
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var last: (snapshot: UsageSnapshot, readAt: Date)?

        func reading(now: Date) -> UsageSnapshot? {
            lock.withLock {
                guard let last, now.timeIntervalSince(last.readAt) < AntigravityCLI.maxAge else { return nil }
                return last.snapshot
            }
        }

        func store(_ snapshot: UsageSnapshot, now: Date) {
            lock.withLock { last = (snapshot, now) }
        }
    }
}
