import Foundation

public struct QuotaConfig: Codable, Sendable, Equatable {
    public var enabled: [ProviderID]
    public var refreshMinutes: Int
    public var menuBarStyle: MenuBarStyle
    public var menuBarIconMode: MenuBarIconMode
    public var meterMode: MeterMode
    public var meterStyle: MeterStyle
    /// The notch island and the edge dock, each on or off. They used to be one
    /// three-way choice — menu bar, island or dock — so turning one on turned
    /// the other off; people who use several services wanted two on the
    /// island and two more on the dock. The menu-bar item is always there.
    public var showsIsland: Bool
    public var showsDock: Bool
    public var alerts: AlertSettings
    public var language: L10n.Language
    /// Which provider the panel — and therefore the menu-bar glyph — is
    /// focused on. nil means the overview, where the glyph aggregates.
    public var selected: ProviderID?
    /// Where to look for updates: `owner/repo` for GitHub, or a URL for a
    /// JSON endpoint you host.
    public var updateFeed: String
    public var checksForUpdates: Bool
    public var updatePolicy: UpdatePolicy
    public var dockEdge: DockEdge
    /// Vertical placement of the dock as a fraction of the screen, 0 at the
    /// top. Remembered so the strip stays out of whatever the user keeps at
    /// the middle of that edge.
    public var dockPosition: Double
    /// Providers either side of the notch in the island's collapsed strip, 1–3.
    public var islandSlots: Int
    /// When false the strip hides itself until the pointer reaches the edge.
    public var dockAlwaysVisible: Bool
    /// The desktop widget is independent of the island and the dock: it sits
    /// alongside the menu bar rather than replacing it.
    public var widgetEnabled: Bool
    public var widgetDensity: WidgetDensity
    /// Position as fractions of the screen so it survives a resolution change.
    public var widgetX: Double
    public var widgetY: Double
    /// Desktop level by default — a widget that floats over every window is a
    /// different thing, and an intrusive one.
    public var widgetAlwaysOnTop: Bool
    public var widgetScope: WidgetScope
    /// One provider pinned to a surface, shown there alone. nil = all.
    public var islandPin: ProviderID?
    public var dockPin: ProviderID?
    public var widgetPin: ProviderID?
    /// Display UUID of the screen the dock, island and widget are put on.
    /// nil follows the menu bar (and the notch, for the island); a display
    /// that is not connected right now falls back to the same.
    public var displayScreen: String?
    /// Per provider, the id of the window its card's ring follows, and the
    /// desktop cards drawn like it. Absent = the fullest window. Picked by
    /// double-clicking a row in the provider's card. The menu bar, the island
    /// and the dock keep their own in `ExperiencePrefs.placeWindows`.
    public var headlineWindows: [ProviderID: String]
    /// Everything added in 0.5 — pace, panel, glow, sharing, privacy.
    public var experience: ExperiencePrefs

    /// Only ever populated by decoding a pre-Keychain config file. `ConfigStore`
    /// drains it into the keychain on load and rewrites the file without it;
    /// it is never encoded, so the plaintext cannot come back.
    public var legacyCredentials: [ProviderID: String]

    /// True when the file carried a `credentials` key at all — including an
    /// empty one. Set so the store rewrites the file once and the key stops
    /// appearing next to a keychain-backed install.
    var hasLegacyCredentialKey = false

    public init(
        enabled: [ProviderID] = [.codex, .claude],
        refreshMinutes: Int = 5,
        menuBarStyle: MenuBarStyle = .dualBar,
        menuBarIconMode: MenuBarIconMode = .meter,
        meterMode: MeterMode = .remaining,
        meterStyle: MeterStyle = .stepped,
        showsIsland: Bool = false,
        showsDock: Bool = false,
        alerts: AlertSettings = AlertSettings(),
        language: L10n.Language = .system,
        selected: ProviderID? = nil,
        updateFeed: String = UpdateFeed.default.configValue,
        checksForUpdates: Bool = true,
        updatePolicy: UpdatePolicy = .automatic,
        dockEdge: DockEdge = .right,
        dockPosition: Double = 0.5,
        islandSlots: Int = 1,
        dockAlwaysVisible: Bool = false,
        widgetEnabled: Bool = false,
        widgetDensity: WidgetDensity = .standard,
        widgetX: Double = 0.82,
        widgetY: Double = 0.12,
        widgetAlwaysOnTop: Bool = false,
        widgetScope: WidgetScope = .all,
        islandPin: ProviderID? = nil,
        dockPin: ProviderID? = nil,
        widgetPin: ProviderID? = nil,
        displayScreen: String? = nil,
        headlineWindows: [ProviderID: String] = [:],
        experience: ExperiencePrefs = ExperiencePrefs(),
        legacyCredentials: [ProviderID: String] = [:])
    {
        self.enabled = enabled
        self.refreshMinutes = refreshMinutes
        self.menuBarStyle = menuBarStyle
        self.menuBarIconMode = menuBarIconMode
        self.meterMode = meterMode
        self.meterStyle = meterStyle
        self.showsIsland = showsIsland
        self.showsDock = showsDock
        self.alerts = alerts
        self.language = language
        self.selected = selected
        self.updateFeed = updateFeed
        self.checksForUpdates = checksForUpdates
        self.updatePolicy = updatePolicy
        self.dockEdge = dockEdge
        self.dockPosition = dockPosition
        self.islandSlots = min(max(islandSlots, 1), 3)
        self.dockAlwaysVisible = dockAlwaysVisible
        self.widgetEnabled = widgetEnabled
        self.widgetDensity = widgetDensity
        self.widgetX = widgetX
        self.widgetY = widgetY
        self.widgetAlwaysOnTop = widgetAlwaysOnTop
        self.widgetScope = widgetScope
        self.islandPin = islandPin
        self.dockPin = dockPin
        self.widgetPin = widgetPin
        self.displayScreen = displayScreen
        self.headlineWindows = headlineWindows
        self.experience = experience
        self.legacyCredentials = legacyCredentials
    }

    /// The three-way choice an older build reads.
    var legacyPresentation: Presentation {
        showsIsland ? .island : (showsDock ? .edgeDock : .menuBar)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, refreshMinutes, menuBarStyle, menuBarIconMode, meterMode, meterStyle, presentation, showsIsland, showsDock, alerts, language
        case selected, updateFeed, checksForUpdates, updatePolicy
        case dockEdge, dockPosition, dockAlwaysVisible, islandSlots
        case widgetEnabled, widgetDensity, widgetX, widgetY, widgetAlwaysOnTop, widgetScope, islandPin, dockPin, widgetPin
        case displayScreen, headlineWindows, experience
        case legacyCredentials = "credentials"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = QuotaConfig()
        // Every field is decoded leniently. `decodeIfPresent` only tolerates a
        // *missing* key — an unrecognised enum value throws, which would fail
        // the whole file and silently reset every other preference. That can
        // happen from a hand-edited config, or from running an older build
        // after a newer one wrote a value it does not know.
        enabled = QuotaConfig.decodeProviders(from: container) ?? defaults.enabled
        // Five minutes at least: codex-island found Anthropic's usage
        // endpoint rate-limits anything tighter, and a 1-minute setting from
        // an older build is lifted rather than kept.
        refreshMinutes = QuotaConfig.clampRefresh(
            (try? container.decodeIfPresent(Int.self, forKey: .refreshMinutes)) ?? defaults.refreshMinutes)
        menuBarStyle = QuotaConfig.decodeEnum(from: container, forKey: .menuBarStyle)
            ?? defaults.menuBarStyle
        menuBarIconMode = QuotaConfig.decodeEnum(from: container, forKey: .menuBarIconMode) ?? defaults.menuBarIconMode
        meterMode = QuotaConfig.decodeEnum(from: container, forKey: .meterMode) ?? defaults.meterMode
        meterStyle = QuotaConfig.decodeEnum(from: container, forKey: .meterStyle) ?? defaults.meterStyle
        // A file from before the two switches carries only the three-way
        // choice; it opens showing exactly what it showed.
        let legacy: Presentation? = QuotaConfig.decodeEnum(from: container, forKey: .presentation)
        showsIsland = (try? container.decodeIfPresent(Bool.self, forKey: .showsIsland))
            ?? legacy.map { $0 == .island } ?? defaults.showsIsland
        showsDock = (try? container.decodeIfPresent(Bool.self, forKey: .showsDock))
            ?? legacy.map { $0 == .edgeDock } ?? defaults.showsDock
        alerts = ((try? container.decodeIfPresent(AlertSettings.self, forKey: .alerts))
            ?? defaults.alerts).normalized()
        language = QuotaConfig.decodeEnum(from: container, forKey: .language) ?? defaults.language
        // nil is meaningful here (the overview), so an absent or unreadable
        // value simply means "no provider focused".
        selected = QuotaConfig.decodeProvider(from: container, forKey: .selected)
        updateFeed = (try? container.decodeIfPresent(String.self, forKey: .updateFeed))
            ?? defaults.updateFeed
        checksForUpdates = (try? container.decodeIfPresent(Bool.self, forKey: .checksForUpdates))
            ?? defaults.checksForUpdates
        updatePolicy = QuotaConfig.decodeEnum(from: container, forKey: .updatePolicy) ?? defaults.updatePolicy
        dockEdge = QuotaConfig.decodeEnum(from: container, forKey: .dockEdge) ?? defaults.dockEdge
        // Clamped: a stored value outside 0...1 would park the strip off-screen.
        dockPosition = min(max(
            (try? container.decodeIfPresent(Double.self, forKey: .dockPosition))
                ?? defaults.dockPosition, 0), 1)
        islandSlots = min(max(
            (try? container.decodeIfPresent(Int.self, forKey: .islandSlots)) ?? defaults.islandSlots, 1), 3)
        dockAlwaysVisible = (try? container.decodeIfPresent(Bool.self, forKey: .dockAlwaysVisible))
            ?? defaults.dockAlwaysVisible
        widgetEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .widgetEnabled))
            ?? defaults.widgetEnabled
        widgetDensity = QuotaConfig.decodeEnum(from: container, forKey: .widgetDensity)
            ?? defaults.widgetDensity
        widgetX = min(max(
            (try? container.decodeIfPresent(Double.self, forKey: .widgetX)) ?? defaults.widgetX, 0), 1)
        widgetY = min(max(
            (try? container.decodeIfPresent(Double.self, forKey: .widgetY)) ?? defaults.widgetY, 0), 1)
        widgetAlwaysOnTop = (try? container.decodeIfPresent(Bool.self, forKey: .widgetAlwaysOnTop))
            ?? defaults.widgetAlwaysOnTop
        widgetScope = QuotaConfig.decodeEnum(from: container, forKey: .widgetScope) ?? defaults.widgetScope
        islandPin = QuotaConfig.decodeProvider(from: container, forKey: .islandPin)
        dockPin = QuotaConfig.decodeProvider(from: container, forKey: .dockPin)
        widgetPin = QuotaConfig.decodeEnum(from: container, forKey: .widgetPin)
        displayScreen = (try? container.decodeIfPresent(String.self, forKey: .displayScreen))
            .flatMap { $0.isEmpty ? nil : $0 }
        headlineWindows = QuotaConfig.decodeProviderStrings(from: container, forKey: .headlineWindows)
        experience = (try? container.decodeIfPresent(ExperiencePrefs.self, forKey: .experience)) ?? ExperiencePrefs()
        // Written before the menu bar, the island and the dock chose for
        // themselves: they were following the card, so they start from its
        // choice rather than all changing figure on the day of the update.
        if !experience.placeWindowsSeeded || !container.contains(.experience) {
            for place in FigurePlace.apart {
                for (id, window) in headlineWindows where experience.placeWindow(for: id, on: place) == nil {
                    experience.setPlaceWindow(window, for: id, on: place)
                }
            }
            experience.placeWindowsSeeded = true
        }
        // 0.5.12 kept a choice for the menu bar too; it follows the card again.
        experience.placeWindows["menuBar"] = nil
        legacyCredentials = QuotaConfig.decodeLegacyCredentials(from: container)
        hasLegacyCredentialKey = container.contains(.legacyCredentials)
    }

    public static let minimumRefreshMinutes = 5

    public static func clampRefresh(_ minutes: Int) -> Int {
        max(minimumRefreshMinutes, min(minutes, 24 * 60))
    }

    /// A per-provider string map, stored as an object keyed by provider id —
    /// not the key/value array `Codable` makes of an enum-keyed dictionary.
    private static func decodeProviderStrings(
        from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> [ProviderID: String]
    {
        guard let object = try? container.decodeIfPresent([String: String].self, forKey: key) else { return [:] }
        // A current id wins over an old one folded into it.
        return object.sorted { ProviderID(rawValue: $0.key) == nil && ProviderID(rawValue: $1.key) != nil }
            .reduce(into: [:]) { result, pair in
                if let id = ProviderID(stored: pair.key), !pair.value.isEmpty { result[id] = pair.value }
            }
    }

    /// Decodes a string-backed enum, returning nil for a missing key *or* an
    /// unrecognised value, so the caller can fall back to its default.
    private static func decodeEnum<T: RawRepresentable>(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys) -> T? where T.RawValue == String
    {
        guard let raw = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
        return T(rawValue: raw)
    }

    /// One provider id, an old one read as the provider that took it.
    private static func decodeProvider(
        from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> ProviderID?
    {
        guard let raw = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
        return ProviderID(stored: raw)
    }

    /// Drops provider ids this build does not recognise instead of discarding
    /// the whole list — a newer build's extra provider must not wipe the
    /// user's other selections.
    private static func decodeProviders(
        from container: KeyedDecodingContainer<CodingKeys>) -> [ProviderID]?
    {
        guard let values = try? container.decodeIfPresent([String].self, forKey: .enabled)
        else { return nil }
        var seen = Set<ProviderID>()
        return values.compactMap(ProviderID.init(stored:)).filter { seen.insert($0).inserted }
    }

    /// Older files store the credential map two different ways: Swift's own
    /// `Codable` output for a dictionary keyed by a `String`-raw-value enum is
    /// a *flat array* (`["cursor", "secret", ...]`), while a hand-edited file
    /// is normally a JSON object. Accept both — a credential that fails to
    /// decode here is one that silently never reaches the keychain.
    private static func decodeLegacyCredentials(
        from container: KeyedDecodingContainer<CodingKeys>) -> [ProviderID: String]
    {
        if let object = try? container.decodeIfPresent(
            [String: String].self, forKey: .legacyCredentials)
        {
            return object.reduce(into: [:]) { result, pair in
                if let id = ProviderID(rawValue: pair.key) { result[id] = pair.value }
            }
        }
        if let flat = try? container.decodeIfPresent([String].self, forKey: .legacyCredentials) {
            var result: [ProviderID: String] = [:]
            for index in stride(from: 0, to: flat.count - 1, by: 2) {
                if let id = ProviderID(rawValue: flat[index]) { result[id] = flat[index + 1] }
            }
            return result
        }
        return [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(refreshMinutes, forKey: .refreshMinutes)
        try container.encode(menuBarStyle, forKey: .menuBarStyle)
        try container.encode(menuBarIconMode, forKey: .menuBarIconMode)
        try container.encode(meterStyle, forKey: .meterStyle)
        try container.encode(meterMode, forKey: .meterMode)
        try container.encode(showsIsland, forKey: .showsIsland)
        try container.encode(showsDock, forKey: .showsDock)
        // Still written, for an older build opened on the same file: it can
        // show one of the two, and the island wins as it is the one on top.
        try container.encode(legacyPresentation, forKey: .presentation)
        try container.encode(alerts, forKey: .alerts)
        try container.encode(language, forKey: .language)
        try container.encodeIfPresent(selected, forKey: .selected)
        try container.encode(updateFeed, forKey: .updateFeed)
        try container.encode(checksForUpdates, forKey: .checksForUpdates)
        try container.encode(updatePolicy, forKey: .updatePolicy)
        try container.encode(dockEdge, forKey: .dockEdge)
        try container.encode(dockPosition, forKey: .dockPosition)
        try container.encode(islandSlots, forKey: .islandSlots)
        try container.encode(dockAlwaysVisible, forKey: .dockAlwaysVisible)
        try container.encode(widgetEnabled, forKey: .widgetEnabled)
        try container.encode(widgetDensity, forKey: .widgetDensity)
        try container.encode(widgetX, forKey: .widgetX)
        try container.encode(widgetY, forKey: .widgetY)
        try container.encode(widgetAlwaysOnTop, forKey: .widgetAlwaysOnTop)
        try container.encode(widgetScope, forKey: .widgetScope)
        try container.encodeIfPresent(islandPin, forKey: .islandPin)
        try container.encodeIfPresent(dockPin, forKey: .dockPin)
        try container.encodeIfPresent(widgetPin, forKey: .widgetPin)
        try container.encodeIfPresent(displayScreen, forKey: .displayScreen)
        try container.encode(experience, forKey: .experience)
        if !headlineWindows.isEmpty {
            try container.encode(
                Dictionary(uniqueKeysWithValues: headlineWindows.map { ($0.key.rawValue, $0.value) }),
                forKey: .headlineWindows)
        }
        // `legacyCredentials` intentionally omitted.
    }
}

/// Preferences live in ~/.config/quotabar/config.json (0600); manually entered
/// credentials live in the login keychain. Nothing secret is written to disk.
public final class ConfigStore: @unchecked Sendable {
    public static let shared = ConfigStore()

    private let lock = NSLock()
    private var config: QuotaConfig
    private let credentials: CredentialStorage
    /// Memoized keychain reads. `SecItemCopyMatching` blocks the calling thread
    /// whenever macOS decides to ask the user to authorize access, so it must
    /// not be hit once per refresh — let alone once per SwiftUI render.
    private var credentialCache: [ProviderID: String?] = [:]
    /// A keychain read may finish after a credential was saved or cleared.
    /// Its earlier value must not overwrite the new memoized account.
    private var credentialCacheGeneration: UInt64 = 0
    public let fileURL: URL
    /// No config file existed when this store was created: a first launch.
    public let wasFreshInstall: Bool

    /// Set when the keychain rejects a write, so Settings can explain why a
    /// credential did not stick instead of appearing to save it.
    public private(set) var lastCredentialError: String?

    public init(fileURL: URL? = nil, credentials: CredentialStorage = KeychainStorage()) {
        let url = fileURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/quotabar/config.json")
        self.fileURL = url
        self.credentials = credentials
        self.wasFreshInstall = !FileManager.default.fileExists(atPath: url.path)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(QuotaConfig.self, from: data)
        {
            self.config = decoded
        } else {
            self.config = QuotaConfig()
        }
        L10n.override = config.language
        migrateLegacyCredentials()
    }

    /// Moves any plaintext credentials from an older config file into the
    /// keychain, then rewrites the file without them.
    private func migrateLegacyCredentials() {
        let pending = config.legacyCredentials.filter {
            !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !pending.isEmpty else {
            // Nothing to move, but drop a leftover (possibly empty) key so the
            // file matches what this version writes.
            if config.hasLegacyCredentialKey {
                config.hasLegacyCredentialKey = false
                save(config)
            }
            return
        }
        var migrated: [ProviderID] = []
        for (id, value) in pending where credentials.write(value, account: id.rawValue) {
            migrated.append(id)
            credentialCache[id] = value
        }
        for id in migrated {
            config.legacyCredentials[id] = nil
        }
        if migrated.count < pending.count {
            lastCredentialError = L10n.t(
                "Some credentials could not be moved to the keychain and are still in config.json.",
                "部分凭据无法写入钥匙串，仍留在 config.json 中。")
        }
        // Rewrite unconditionally: encoding drops `legacyCredentials` entirely,
        // so this is what actually erases the plaintext from disk.
        config.hasLegacyCredentialKey = false
        save(config)
    }

    public var snapshot: QuotaConfig {
        lock.lock(); defer { lock.unlock() }
        return config
    }

    public var enabledProviders: [ProviderID] {
        lock.lock(); defer { lock.unlock() }
        return config.enabled
    }

    public func isEnabled(_ id: ProviderID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return config.enabled.contains(id)
    }

    /// Moves an enabled provider within the order every surface lists them in.
    public func moveEnabled(_ id: ProviderID, by offset: Int) {
        mutate { config in
            guard let index = config.enabled.firstIndex(of: id) else { return }
            let target = min(max(index + offset, 0), config.enabled.count - 1)
            guard target != index else { return }
            config.enabled.remove(at: index)
            config.enabled.insert(id, at: target)
        }
    }

    /// Puts the providers one surface shows into the order they were dragged
    /// to. Providers hidden from that surface keep their places; the dragged
    /// ones fill the slots they held, in their new order.
    public func arrangeEnabled(_ arranged: [ProviderID]) {
        mutate { config in
            config.enabled = Self.arranging(config.enabled, as: arranged)
        }
    }

    /// `order`, with the members of `arranged` rearranged into its slots and
    /// everything else where it was. Unchanged unless `arranged` is exactly
    /// a rearrangement of members of `order` — a drag that finished after a
    /// provider was turned off must not resurrect or drop anything.
    public static func arranging(_ order: [ProviderID], as arranged: [ProviderID]) -> [ProviderID] {
        let members = Set(arranged)
        guard members.count == arranged.count, members.isSubset(of: Set(order)) else { return order }
        let slots = order.indices.filter { members.contains(order[$0]) }
        var result = order
        for (slot, id) in zip(slots, arranged) { result[slot] = id }
        return result
    }

    public func setEnabled(_ id: ProviderID, _ on: Bool) {
        lock.lock()
        if on, !config.enabled.contains(id) {
            config.enabled.append(id)
        } else if !on {
            config.enabled.removeAll { $0 == id }
        }
        let snapshot = config
        lock.unlock()
        save(snapshot)
    }

    // MARK: Credentials (keychain-backed)

    /// A credential a read is to use in place of the stored one: how a kept
    /// key other than the card's is read, without touching the card's.
    @TaskLocal public static var credentialOverride: (provider: ProviderID, value: String)?

    public func credential(for id: ProviderID) -> String? {
        if let override = Self.credentialOverride, override.provider == id { return override.value }
        while true {
            lock.lock()
            if let cached = credentialCache[id] {
                lock.unlock()
                return cached
            }
            let generation = credentialCacheGeneration
            lock.unlock()

            let read = credentials.read(account: activeKeychainAccount(for: id))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value = (read?.isEmpty == false) ? read : nil

            lock.lock()
            guard credentialCacheGeneration == generation else {
                lock.unlock()
                continue
            }
            credentialCache.updateValue(value, forKey: id)
            lock.unlock()
            return value
        }
    }

    @discardableResult
    public func setCredential(_ value: String?, for id: ProviderID) -> Bool {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let saved: Bool
        if trimmed.isEmpty {
            saved = credentials.delete(account: id.rawValue)
            lastCredentialError = saved
                ? nil
                : L10n.t("Could not remove the credential from the keychain.", "无法从钥匙串中删除该凭据。")
        } else {
            saved = credentials.write(trimmed, account: id.rawValue)
            lastCredentialError = saved
                ? nil
                : L10n.t("Could not save the credential to the keychain.", "无法将该凭据写入钥匙串。")
        }
        guard saved else { return false }
        // Saved as the provider's own: what the card reads only while no
        // kept key is chosen in its place.
        let own = activeKeyAccountID(for: id) == nil
        lock.lock()
        credentialCacheGeneration &+= 1
        if own {
            credentialCache.updateValue(trimmed.isEmpty ? nil : trimmed, forKey: id)
        } else {
            credentialCache[id] = nil
        }
        lock.unlock()
        return true
    }

    /// The provider's own credential, whichever key the card reads: what
    /// Settings' field shows and saves.
    public func ownCredential(for id: ProviderID) -> String? {
        guard activeKeyAccountID(for: id) != nil else { return credential(for: id) }
        let read = credentials.read(account: id.rawValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return read?.isEmpty == false ? read : nil
    }

    // MARK: Kept keys

    /// The keychain item the card reads: a kept key when one is chosen and
    /// still kept, else the provider's own.
    private func activeKeychainAccount(for id: ProviderID) -> String {
        lock.lock(); defer { lock.unlock() }
        let experience = config.experience
        guard let chosen = experience.activeKeyAccounts[id.rawValue],
              let account = experience.keyAccounts[id.rawValue]?.first(where: { $0.id == chosen })
        else { return id.rawValue }
        return account.keychainAccount(for: id)
    }

    public func keyAccounts(for id: ProviderID) -> [KeyAccount] {
        lock.lock(); defer { lock.unlock() }
        return config.experience.keyAccounts[id.rawValue] ?? []
    }

    /// The kept key the card reads, or nil for the provider's own.
    public func activeKeyAccountID(for id: ProviderID) -> String? {
        lock.lock(); defer { lock.unlock() }
        let chosen = config.experience.activeKeyAccounts[id.rawValue]
        return config.experience.keyAccounts[id.rawValue]?.contains { $0.id == chosen } == true ? chosen : nil
    }

    /// A kept key's secret, read for its own line under the card.
    public func secret(of account: KeyAccount, for id: ProviderID) -> String? {
        let read = credentials.read(account: account.keychainAccount(for: id))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return read?.isEmpty == false ? read : nil
    }

    /// Keeps another key for a provider. False when the keychain refused it.
    @discardableResult
    public func addKeyAccount(label: String, secret: String, for id: ProviderID) -> KeyAccount? {
        let value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = keyAccounts(for: id).count
        let account = KeyAccount(label: name.isEmpty ? L10n.t("Key \(count + 2)", "Key \(count + 2)") : name)
        guard credentials.write(value, account: account.keychainAccount(for: id)) else {
            lastCredentialError = L10n.t("Could not save the credential to the keychain.", "无法将该凭据写入钥匙串。")
            return nil
        }
        lastCredentialError = nil
        mutate { $0.experience.keyAccounts[id.rawValue, default: []].append(account) }
        return account
    }

    public func renameKeyAccount(_ accountID: String, to label: String, for id: ProviderID) {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        mutate { config in
            guard let index = config.experience.keyAccounts[id.rawValue]?.firstIndex(where: { $0.id == accountID }) else { return }
            config.experience.keyAccounts[id.rawValue]?[index].label = name
        }
    }

    /// Forgets a kept key and its secret; the card goes back to the
    /// provider's own if it was reading this one.
    public func removeKeyAccount(_ accountID: String, for id: ProviderID) {
        guard let account = keyAccounts(for: id).first(where: { $0.id == accountID }) else { return }
        _ = credentials.delete(account: account.keychainAccount(for: id))
        mutate { config in
            config.experience.keyAccounts[id.rawValue]?.removeAll { $0.id == accountID }
            if config.experience.keyAccounts[id.rawValue]?.isEmpty == true { config.experience.keyAccounts[id.rawValue] = nil }
            if config.experience.activeKeyAccounts[id.rawValue] == accountID { config.experience.activeKeyAccounts[id.rawValue] = nil }
        }
        forgetCachedCredential(for: id)
    }

    /// Has the card read a kept key, or its own with nil.
    public func setActiveKeyAccount(_ accountID: String?, for id: ProviderID) {
        mutate { $0.experience.activeKeyAccounts[id.rawValue] = accountID }
        forgetCachedCredential(for: id)
    }

    private func forgetCachedCredential(for id: ProviderID) {
        lock.lock()
        credentialCacheGeneration &+= 1
        credentialCache[id] = nil
        lock.unlock()
    }

    // MARK: The OpenAI API key for Codex's API credit

    /// The keychain item that holds it, apart from the providers' own.
    public static let openAIKeyAccount = "codex-openai-api-key"

    private var openAIKeyCache: String??

    /// An OpenAI API key typed in Settings › Codex, for what is left of the
    /// plan's API credit. Read once, then from memory.
    public var openAIKey: String? {
        lock.lock()
        if let cached = openAIKeyCache { lock.unlock(); return cached }
        lock.unlock()
        let read = credentials.read(account: Self.openAIKeyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = read?.isEmpty == false ? read : nil
        lock.lock()
        openAIKeyCache = .some(value)
        lock.unlock()
        return value
    }

    @discardableResult
    public func setOpenAIKey(_ value: String?) -> Bool {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let saved = trimmed.isEmpty
            ? credentials.delete(account: Self.openAIKeyAccount)
            : credentials.write(trimmed, account: Self.openAIKeyAccount)
        lastCredentialError = saved ? nil : (trimmed.isEmpty
            ? L10n.t("Could not remove the key from the keychain.", "无法从钥匙串中删除这个 Key。")
            : L10n.t("Could not save the key to the keychain.", "无法将这个 Key 写入钥匙串。"))
        guard saved else { return false }
        lock.lock()
        openAIKeyCache = .some(trimmed.isEmpty ? nil : trimmed)
        lock.unlock()
        return true
    }

    /// Keychain accounts of providers since removed: `moonshot`, the Kimi open
    /// platform's API key. Deleted at launch — nothing reads them any more,
    /// and a secret nothing uses should not stay behind. Deleting what is not
    /// there is a no-op, so this runs every launch rather than once.
    public static let retiredCredentialAccounts = ["moonshot"]

    public func forgetRetiredCredentials() {
        for account in Self.retiredCredentialAccounts { _ = credentials.delete(account: account) }
    }

    /// Drops the memoized reads so the next lookup goes back to the keychain.
    public func invalidateCredentialCache() {
        lock.lock()
        credentialCacheGeneration &+= 1
        credentialCache.removeAll()
        openAIKeyCache = nil
        lock.unlock()
    }

    // MARK: Preferences

    public var refreshMinutes: Int {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.refreshMinutes
        }
        set { mutate { $0.refreshMinutes = QuotaConfig.clampRefresh(newValue) } }
    }

    public var showsIsland: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.showsIsland
        }
        set { mutate { $0.showsIsland = newValue } }
    }

    public var showsDock: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.showsDock
        }
        set { mutate { $0.showsDock = newValue } }
    }

    public var alerts: AlertSettings {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.alerts
        }
        set { mutate { $0.alerts = newValue.normalized() } }
    }

    public var menuBarStyle: MenuBarStyle {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.menuBarStyle
        }
        set { mutate { $0.menuBarStyle = newValue } }
    }

    public var menuBarIconMode: MenuBarIconMode {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.menuBarIconMode
        }
        set { mutate { $0.menuBarIconMode = newValue } }
    }

    public var meterMode: MeterMode {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.meterMode
        }
        set { mutate { $0.meterMode = newValue } }
    }

    public var meterStyle: MeterStyle {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.meterStyle
        }
        set { mutate { $0.meterStyle = newValue } }
    }

    /// Falls back to the default feed when the stored value is malformed, so
    /// a bad edit disables nothing.
    public var updateFeed: UpdateFeed {
        get {
            lock.lock(); defer { lock.unlock() }
            return UpdateFeed(configValue: config.updateFeed) ?? .default
        }
        set { mutate { $0.updateFeed = newValue.configValue } }
    }

    public var checksForUpdates: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.checksForUpdates
        }
        set { mutate { $0.checksForUpdates = newValue } }
    }

    public var updatePolicy: UpdatePolicy {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.updatePolicy
        }
        set { mutate { $0.updatePolicy = newValue } }
    }

    public var dockEdge: DockEdge {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.dockEdge
        }
        set { mutate { $0.dockEdge = newValue } }
    }

    public var dockPosition: Double {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.dockPosition
        }
        set { mutate { $0.dockPosition = min(max(newValue, 0), 1) } }
    }

    public var islandSlots: Int {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.islandSlots
        }
        set { mutate { $0.islandSlots = min(max(newValue, 1), 3) } }
    }

    public var dockAlwaysVisible: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.dockAlwaysVisible
        }
        set { mutate { $0.dockAlwaysVisible = newValue } }
    }

    public var widgetEnabled: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.widgetEnabled
        }
        set { mutate { $0.widgetEnabled = newValue } }
    }

    public var widgetDensity: WidgetDensity {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.widgetDensity
        }
        set { mutate { $0.widgetDensity = newValue } }
    }

    public var widgetAlwaysOnTop: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.widgetAlwaysOnTop
        }
        set { mutate { $0.widgetAlwaysOnTop = newValue } }
    }

    public var widgetScope: WidgetScope {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.widgetScope
        }
        set { mutate { $0.widgetScope = newValue } }
    }

    public var islandPin: ProviderID? {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.islandPin
        }
        set { mutate { $0.islandPin = newValue } }
    }

    public var dockPin: ProviderID? {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.dockPin
        }
        set { mutate { $0.dockPin = newValue } }
    }

    public var displayScreen: String? {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.displayScreen
        }
        set { mutate { $0.displayScreen = newValue } }
    }

    public var experience: ExperiencePrefs {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.experience
        }
        set { mutate { $0.experience = newValue } }
    }

    /// Changes one or more 0.5 preferences in a single write.
    public func updateExperience(_ body: (inout ExperiencePrefs) -> Void) {
        mutate { body(&$0.experience) }
    }

    public func headlineWindow(for id: ProviderID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return config.headlineWindows[id]
    }

    public func setHeadlineWindow(_ windowID: String?, for id: ProviderID) {
        mutate { $0.headlineWindows[id] = windowID }
    }

    public var widgetPin: ProviderID? {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.widgetPin
        }
        set { mutate { $0.widgetPin = newValue } }
    }

    /// The providers a surface shows: the pinned one when it is pinned and
    /// still enabled, otherwise every enabled one.
    public func providers(pinnedTo pin: ProviderID?) -> [ProviderID] {
        let enabled = enabledProviders
        if let pin, enabled.contains(pin) { return [pin] }
        return enabled
    }

    public var widgetOrigin: (x: Double, y: Double) {
        get {
            lock.lock(); defer { lock.unlock() }
            return (config.widgetX, config.widgetY)
        }
        set {
            mutate {
                $0.widgetX = min(max(newValue.x, 0), 1)
                $0.widgetY = min(max(newValue.y, 0), 1)
            }
        }
    }

    public var language: L10n.Language {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.language
        }
        set {
            mutate { $0.language = newValue }
            L10n.override = newValue
        }
    }

    /// Which provider the panel — and therefore the menu-bar glyph — is
    /// focused on. nil means the overview, where the glyph aggregates.
    public var selected: ProviderID? {
        get {
            lock.lock(); defer { lock.unlock() }
            return config.selected
        }
        set { mutate { $0.selected = newValue } }
    }

    private func mutate(_ body: (inout QuotaConfig) -> Void) {
        lock.lock()
        body(&config)
        let snapshot = config
        lock.unlock()
        save(snapshot)
    }

    private func save(_ snapshot: QuotaConfig) {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: [.atomic])
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path)
        } catch {
            FileHandle.standardError.write(Data("QuotaBar: failed to save config: \(error)\n".utf8))
        }
    }
}
