import Foundation

// MARK: - JetBrains AI

/// JetBrains AI's monthly credits, read from what the IDE keeps on this Mac:
/// the quota file AI Assistant saves under the IDE's options, and the IDE's
/// log, which is more recent — the file can sit weeks behind. Nothing is
/// asked of the network. Endpoints and field mapping follow CodexBar (MIT).
public struct JetBrainsProvider: QuotaProvider {
    public let id = ProviderID.jetbrains

    /// The IDE stores one displayed credit as 100,000 quota units: a plan of
    /// 10 credits a month is `maximum = 1000000`.
    static let unitsPerCredit = 100_000.0

    /// Config folder prefixes, as JetBrains names them, with the name shown.
    static let ides: [(prefix: String, name: String)] = [
        ("IntelliJIdea", "IntelliJ IDEA"), ("PyCharm", "PyCharm"), ("WebStorm", "WebStorm"),
        ("GoLand", "GoLand"), ("CLion", "CLion"), ("DataGrip", "DataGrip"), ("RubyMine", "RubyMine"),
        ("Rider", "Rider"), ("PhpStorm", "PhpStorm"), ("AppCode", "AppCode"), ("Fleet", "Fleet"),
        ("AndroidStudio", "Android Studio"), ("RustRover", "RustRover"), ("Aqua", "Aqua"),
        ("DataSpell", "DataSpell"),
    ]

    struct IDE: Equatable {
        let name: String
        let version: String
        /// …/Application Support/JetBrains/PyCharm2026.2
        let configDir: URL
        let vendor: String

        var displayName: String { version.isEmpty ? name : "\(name) \(version)" }
        var quotaFile: URL { configDir.appendingPathComponent("options/AIAssistantQuotaManager2.xml") }
        var logFile: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/\(vendor)/\(configDir.lastPathComponent)/idea.log")
        }
    }

    /// Every JetBrains IDE (and Android Studio, under Google) with a config
    /// folder on this Mac.
    static func installedIDEs() -> [IDE] {
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        var found: [IDE] = []
        for vendor in ["JetBrains", "Google"] {
            let base = support.appendingPathComponent(vendor)
            for folder in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
                guard let ide = ides.first(where: { folder.lowercased().hasPrefix($0.prefix.lowercased()) }) else { continue }
                found.append(IDE(
                    name: ide.name, version: String(folder.dropFirst(ide.prefix.count)),
                    configDir: base.appendingPathComponent(folder), vendor: vendor))
            }
        }
        return found
    }

    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// The IDE whose quota file was written last, else the one logged to
    /// last. Several IDEs share one account, and the one used most recently
    /// has the freshest figures.
    static func latestIDE() -> IDE? {
        let ides = installedIDEs()
        func newest(_ file: (IDE) -> URL) -> IDE? {
            ides.compactMap { ide in modified(file(ide)).map { (ide, $0) } }.max { $0.1 < $1.1 }?.0
        }
        return newest(\.quotaFile) ?? newest(\.logFile)
    }

    public func isConfigured(config: ConfigStore) -> Bool { Self.latestIDE() != nil }

    public func sourceInfo(config: ConfigStore) -> ProviderSourceInfo? {
        guard let ide = Self.latestIDE() else { return nil }
        return ProviderSourceInfo(
            summary: L10n.t("AI Assistant in \(ide.displayName) on this Mac", "本机 \(ide.displayName) 的 AI Assistant"),
            note: L10n.t("Read from what the IDE saves; it need not be open.", "读取 IDE 保存的额度，不需要打开 IDE。"))
    }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let ide = Self.latestIDE() else { throw ProviderError.notConfigured(hint: id.setupHint) }
        let xml = try? Data(contentsOf: ide.quotaFile)
        let log = Self.readTail(ide.logFile)
        // The log of the same IDE only: another IDE's log may be another account.
        let logged = log.flatMap { Self.latestLogEntry(in: $0) }
        let fileDate = Self.modified(ide.quotaFile)
        if let logged, fileDate.map({ logged.timestamp > $0 }) ?? true {
            return Self.snapshot(logged.quota, refill: logged.refill)
        }
        guard let xml else { throw ProviderError.notConfigured(hint: id.setupHint) }
        do {
            return try Self.parse(xml)
        } catch {
            if let logged { return Self.snapshot(logged.quota, refill: logged.refill) }
            throw error
        }
    }

    // MARK: Parsing

    struct Quota: Equatable {
        var used: Double
        var maximum: Double
        var available: Double
        var until: Date?
        var topUpMaximum: Double?
        var topUpAvailable: Double?
    }

    /// `AIAssistantQuotaManager2.xml`: two options whose values are JSON,
    /// entity-encoded.
    public static func parse(_ data: Data) throws -> UsageSnapshot {
        let text = String(decoding: data, as: UTF8.self)
        guard let raw = optionValue("quotaInfo", in: text),
              let info = ProviderJSON.object(Data(decodeEntities(raw).utf8)) as? [String: Any]
        else { throw ProviderError.badResponse }
        // The monthly tariff alone. The top level adds the top-ups in, and
        // a monthly figure is never paired with a total that includes them.
        let tariff = (info["tariffQuota"] as? [String: Any]).flatMap { quota in
            QwenProvider.number(quota["current"]) != nil && QwenProvider.number(quota["maximum"]) != nil ? quota : nil
        }
        let quota = tariff ?? info
        guard let maximum = QwenProvider.number(quota["maximum"]), maximum > 0 else { throw ProviderError.badResponse }
        let used = QwenProvider.number(quota["current"]) ?? 0
        let topUp = info["topUpQuota"] as? [String: Any]
        let parsed = Quota(
            used: used, maximum: maximum,
            available: QwenProvider.number(tariff?["available"]) ?? max(0, maximum - used),
            until: Dates.parseISO(info["until"] as? String),
            topUpMaximum: QwenProvider.number(topUp?["maximum"]),
            topUpAvailable: QwenProvider.number(topUp?["available"]))
        var refill: Date?
        if let raw = optionValue("nextRefill", in: text),
           let next = ProviderJSON.object(Data(decodeEntities(raw).utf8)) as? [String: Any]
        {
            refill = Dates.parseISO(next["next"] as? String)
        }
        return snapshot(parsed, refill: refill)
    }

    static func snapshot(_ quota: Quota, refill: Date?) -> UsageSnapshot {
        let left = max(0, quota.available) / unitsPerCredit
        let total = quota.maximum / unitsPerCredit
        var windows = [UsageWindow(
            title: L10n.t("Monthly credits", "每月额度"),
            usedPercent: ProviderJSON.percent(used: quota.used, total: quota.maximum),
            detail: L10n.t("\(QuotaFormat.grouped(left)) of \(QuotaFormat.grouped(total)) credits left",
                           "剩余 \(QuotaFormat.grouped(left)) / \(QuotaFormat.grouped(total)) 点"),
            resetsAt: refill)]
        // Bought credits are spent only once the month's are gone: a balance
        // beside the plan, not a limit of it.
        if let maximum = quota.topUpMaximum, maximum > 0, let available = quota.topUpAvailable, available >= 0 {
            var topUp = UsageWindow(title: L10n.t("Top-up credits", "加购额度"))
            topUp.id = "jetbrains-top-up"
            topUp.credit = CreditAmount(amount: L10n.t(
                "\(QuotaFormat.grouped(min(available, maximum) / unitsPerCredit)) credits",
                "\(QuotaFormat.grouped(min(available, maximum) / unitsPerCredit)) 点"))
            topUp.extra = true
            windows.append(topUp)
        }
        return UsageSnapshot(windows: windows)
    }

    static func optionValue(_ name: String, in xml: String) -> String? {
        let patterns = [
            #"<option[^>]*name\s*=\s*["']\#(name)["'][^>]*value\s*=\s*"([^"]*)""#,
            #"<option[^>]*value\s*=\s*"([^"]*)"[^>]*name\s*=\s*["']\#(name)["']"#,
        ]
        for pattern in patterns {
            if let hit = captures(pattern, in: xml)?.first { return hit }
        }
        return nil
    }

    static func decodeEntities(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: idea.log

    struct LogEntry: Equatable {
        let timestamp: Date
        let quota: Quota
        let refill: Date?
    }

    static let quotaMarker = "QuotaManager2Impl - New quota state is: "
    static let refillMarker = "QuotaManager2Impl - New quota refill state is: "
    /// After the move from AI Assistant to Air the IDE stops logging its own
    /// quota; Junie relays it as JSON instead.
    static let junieMarker = "Received message from junie: quota_update:"
    /// Air turns AI Assistant off, and its quota manager then logs this
    /// between Junie's updates — it says nothing about the account.
    static let disabled = "Error(exception=com.intellij.ml.llm.core.AIAssistantForbiddenException"

    /// The last 4 MB, whole lines only.
    static func readTail(_ url: URL, bytes: UInt64 = 4 * 1024 * 1024) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let count = min(size, bytes)
        guard (try? handle.seek(toOffset: size - count)) != nil, let data = try? handle.read(upToCount: Int(count)) else { return nil }
        let newline = UInt8(ascii: "\n")
        // The window can start inside a line, and the IDE may be halfway
        // through writing the last one.
        let start = size > count ? data.firstIndex(of: newline).map { data.index(after: $0) } ?? data.endIndex : data.startIndex
        let end = data.lastIndex(of: newline).map { data.index(after: $0) } ?? data.startIndex
        guard start < end else { return nil }
        return String(decoding: data[start..<end], as: UTF8.self)
    }

    /// The latest quota state the log records, with the refill date logged
    /// last. A latest state that does not read invalidates the log rather
    /// than bring back an older one, which may be another account's.
    static func latestLogEntry(in log: String) -> LogEntry? {
        var quota: (Date, Quota)?
        var refill: Date?
        var refillSeen = false
        for line in log.split(whereSeparator: \.isNewline).reversed() {
            let line = String(line)
            if line.contains(quotaMarker + disabled) { continue }
            if quota == nil, line.contains(quotaMarker) || line.contains(junieMarker) {
                guard let parsed = line.contains(quotaMarker) ? quotaLine(line) : junieLine(line) else { return nil }
                quota = parsed
            } else if !refillSeen, line.contains(refillMarker) {
                refillSeen = true
                refill = refillLine(line)
            }
            if quota != nil, refillSeen { break }
        }
        guard let quota else { return nil }
        return LogEntry(timestamp: quota.0, quota: quota.1, refill: refill)
    }

    private static let number = #"([0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)"#

    /// `Available(current=…, maximum=…, until=…, tariffQuota=QuotaDetails(…), topUpQuota=QuotaDetails(…))`,
    /// and 262.x's `Available(quota=JbaiQuota(…, tariffQuota=Details(…), …))`.
    static func quotaLine(_ line: String) -> (Date, Quota)? {
        guard case let (timestamp, state)? = record(line, quotaMarker), state.hasPrefix("Available(") else { return nil }
        let details = #"(?:Quota)?Details\(current="# + number + #", maximum="# + number + #", available="# + number + #"\)"#
        guard let tariff = captures("tariffQuota=" + details, in: state)?.compactMap(Double.init), tariff.count == 3,
              tariff[1] > 0
        else { return nil }
        let topUp = captures("topUpQuota=" + details, in: state)?.compactMap(Double.init)
        let until = captures(#"until=([^,)\s]+)"#, in: state)?.first.flatMap(Dates.parseISO)
        return (timestamp, Quota(
            used: tariff[0], maximum: tariff[1], available: tariff[2], until: until,
            topUpMaximum: topUp?.count == 3 ? topUp?[1] : nil, topUpAvailable: topUp?.count == 3 ? topUp?[2] : nil))
    }

    /// Junie's JSON. Only the amounts are read; the licence it carries is not kept.
    static func junieLine(_ line: String) -> (Date, Quota)? {
        guard case let (timestamp, state)? = record(line, junieMarker),
              let root = ProviderJSON.object(Data(state.utf8)) as? [String: Any],
              let tariff = root["tariffQuota"] as? [String: Any]
        else { return nil }
        func amount(_ quota: [String: Any]?, _ key: String) -> Double? {
            QwenProvider.number((quota?[key] as? [String: Any])?["amount"])
        }
        guard let maximum = amount(tariff, "maximum"), maximum > 0 else { return nil }
        let used = amount(tariff, "current") ?? 0
        let topUp = root["topUpQuota"] as? [String: Any]
        return (timestamp, Quota(
            used: used, maximum: maximum, available: amount(tariff, "available") ?? max(0, maximum - used),
            until: QwenProvider.date(root["until"]),
            topUpMaximum: amount(topUp, "maximum"), topUpAvailable: amount(topUp, "available")))
    }

    /// `Known(next=…, tariff=…)` or `Known(refill=JbaiQuotaRefill(…, next=…, last=…))`.
    static func refillLine(_ line: String) -> Date? {
        guard case let (_, state)? = record(line, refillMarker), state.hasPrefix("Known(") else { return nil }
        return captures(#"next=([^,)\s]+)"#, in: state)?.first.flatMap(Dates.parseISO)
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss,SSS"
        return formatter
    }()

    /// The log's local timestamp and what follows the marker.
    private static func record(_ line: String, _ marker: String) -> (Date, String)? {
        guard let range = line.range(of: marker), let stamp = stampFormatter.date(from: String(line.prefix(23))) else { return nil }
        return (stamp, String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
