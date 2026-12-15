import Foundation

// MARK: - Installing QuotaBar's hooks into Claude Code

/// Adds and removes QuotaBar's hook entries in Claude Code's settings.json.
///
/// Only entries whose command runs the QuotaBar hook helper are ever touched;
/// every other hook, and every other setting, is written back as it was read.
/// A file that cannot be read as a JSON object is refused, not overwritten.
public enum ClaudeHookInstaller {
    public enum Failure: Error, Equatable {
        case unreadable
        case hooksMalformed
        case writeFailed(String)
    }

    /// The flag every QuotaBar entry carries, and the helper's name: an entry
    /// with both is ours.
    static let flag = "--claude-code"
    static let helperName = "QuotaBarHook"

    public static func command(helper: String) -> String {
        "'\(helper.replacingOccurrences(of: "'", with: "'\\''"))' \(flag)"
    }

    static func isOurs(_ entry: [String: Any]) -> Bool {
        guard let command = entry["command"] as? String else { return false }
        return command.contains(helperName) && command.contains(flag)
    }

    // MARK: Pure edits

    /// The settings with QuotaBar's entries, and only the current ones.
    public static func installing(_ settings: [String: Any], command: String) throws -> [String: Any] {
        var settings = try removing(settings)
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in ClaudeHookEvents.all {
            var groups = hooks[event] as? [[String: Any]] ?? []
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": command, "timeout": 5] as [String: Any]],
            ]
            if ClaudeHookEvents.matched.contains(event) { group["matcher"] = "*" }
            groups.append(group)
            hooks[event] = groups
        }
        settings["hooks"] = hooks
        return settings
    }

    /// The settings without any QuotaBar entry. Groups and events left empty
    /// by that go too; nothing else does.
    public static func removing(_ settings: [String: Any]) throws -> [String: Any] {
        var settings = settings
        guard let raw = settings["hooks"] else { return settings }
        guard var hooks = raw as? [String: Any] else { throw Failure.hooksMalformed }
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else {
                if value is [Any] { throw Failure.hooksMalformed }
                continue
            }
            var kept: [[String: Any]] = []
            var changed = false
            for var group in groups {
                guard let entries = group["hooks"] as? [[String: Any]] else {
                    kept.append(group)
                    continue
                }
                let others = entries.filter { !isOurs($0) }
                if others.count == entries.count {
                    kept.append(group)
                    continue
                }
                changed = true
                if others.isEmpty { continue }
                group["hooks"] = others
                kept.append(group)
            }
            guard changed else { continue }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return settings
    }

    /// Every event carries exactly the current command.
    public static func isInstalled(_ settings: [String: Any], command: String) -> Bool {
        guard let hooks = settings["hooks"] as? [String: Any] else { return false }
        return ClaudeHookEvents.all.allSatisfy { event in
            let groups = hooks[event] as? [[String: Any]] ?? []
            return groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command }
            }
        }
    }

    // MARK: The file

    public static func settingsURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath).appendingPathComponent("settings.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    public static func read(_ url: URL) throws -> [String: Any] {
        guard let data = try? Data(contentsOf: url) else {
            // No file yet is an empty one; one that exists and cannot be
            // read is not.
            if FileManager.default.fileExists(atPath: url.path) { throw Failure.unreadable }
            return [:]
        }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.unreadable
        }
        return object
    }

    public static func install(helper: String, at url: URL = settingsURL()) throws {
        try write(installing(try read(url), command: command(helper: helper)), to: url)
    }

    public static func uninstall(at url: URL = settingsURL()) throws {
        let settings = try read(url)
        let stripped = try removing(settings)
        guard !NSDictionary(dictionary: settings).isEqual(to: stripped) else { return }
        try write(stripped, to: url)
    }

    public static func installed(helper: String, at url: URL = settingsURL()) -> Bool {
        guard let settings = try? read(url) else { return false }
        return isInstalled(settings, command: command(helper: helper))
    }

    /// Backed up once, then written whole through a temporary file, keeping
    /// the file's permissions.
    static func write(_ settings: [String: Any], to url: URL) throws {
        // A settings.json kept elsewhere and linked in stays a link.
        let url = url.resolvingSymlinksInPath()
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = url.appendingPathExtension("quotabar-backup")
        if manager.fileExists(atPath: url.path), !manager.fileExists(atPath: backup.path) {
            try? manager.copyItem(at: url, to: backup)
        }
        let data: Data
        do {
            data = try JSONSerialization.data(
                withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        } catch {
            throw Failure.writeFailed(error.localizedDescription)
        }
        let permissions = (try? manager.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".settings.json.quotabar-\(UUID().uuidString)")
        do {
            try (data + Data("\n".utf8)).write(to: temporary)
            if let permissions { try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path) }
            if manager.fileExists(atPath: url.path) {
                _ = try manager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: url)
            }
        } catch {
            try? manager.removeItem(at: temporary)
            throw Failure.writeFailed(error.localizedDescription)
        }
    }
}
