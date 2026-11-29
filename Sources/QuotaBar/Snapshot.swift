import AppKit
import ObjectiveC
import SwiftUI
import QuotaCore

/// Renders the panel off-screen to a PNG: `QuotaBar --snapshot <dir>`.
///
/// Exists so the layout can be inspected without a Mac in front of you — the
/// app is a menu-bar agent, so there is no window to screenshot in CI, and a
/// broken panel would otherwise only show up when a user clicks the icon.
///
/// Two renderer limitations to keep in mind when reading the output, neither of
/// which reflects how the app behaves on screen:
///
/// - `ScrollView` contents are not laid out, so panels render with
///   `scrollable: false`.
/// - AppKit-backed controls (`.borderless` buttons, `ProgressView`) come out as
///   yellow placeholder glyphs.
///
/// `SettingsView` renders too, via `--settings-preview`. Every `@State` in it
/// is seeded from `init` rather than `onAppear` precisely so that it can:
/// `ImageRenderer` runs outside a SwiftUI update transaction and traps on a
/// change queued from `onAppear`.
@MainActor
enum Snapshot {
    /// Representative data: a healthy provider, one in the alert band, one
    /// serving stale numbers, and one that failed outright.
    private static func sampleStates() -> [ProviderID: ProviderPhase] {
        let now = referenceDate
        // One provider at a time: as a single dictionary literal this
        // took Swift 6.2 longer to type-check than it allows.
        var states: [ProviderID: ProviderPhase] = [:]
        states[.codex] = .loaded(UsageSnapshot(
            planName: "Pro",
            account: "dev@example.com",
            windows: [
                UsageWindow(
                    title: WindowTitle.forSeconds(604_800),
                    usedPercent: 36,
                    resetsAt: now.addingTimeInterval(524_721),
                    isActive: true,
                    windowSeconds: 604_800),
                UsageWindow(
                    title: "GPT-5.3-Codex-Spark · \(WindowTitle.forSeconds(18_000))",
                    usedPercent: 4,
                    resetsAt: now.addingTimeInterval(18_000),
                    windowSeconds: 18_000,
                    scope: "GPT-5.3-Codex-Spark"),
            ],
            fetchedAt: now,
            // Deadlines from the real clock: the card lists only those
            // still ahead, and the reference date is long past.
            resetCredits: ResetCredits(available: 3, applicable: 0, totalEarned: 5, credits: [
                ResetCredit(title: "Full reset (Weekly + 5 hr)", expiresAt: Date().addingTimeInterval(5 * 86_400 + 18 * 3600 + 60)),
                ResetCredit(title: "Full reset (Weekly + 5 hr)", expiresAt: Date().addingTimeInterval(18 * 86_400 + 23 * 3600 + 60)),
                ResetCredit(title: "Full reset (Weekly + 5 hr)", expiresAt: Date().addingTimeInterval(19 * 86_400 + 22 * 3600 + 60)),
            ])))
        states[.claude] = .loaded(UsageSnapshot(
            windows: [
                UsageWindow(
                    title: WindowTitle.forSeconds(18_000),
                    usedPercent: 18,
                    resetsAt: now.addingTimeInterval(9_000),
                    isActive: true,
                    windowSeconds: 18_000),
                UsageWindow(
                    title: WindowTitle.forSeconds(604_800),
                    usedPercent: 88,
                    // Well ahead of pace with most of the window left —
                    // the case the pace line exists for.
                    resetsAt: now.addingTimeInterval(400_000),
                    windowSeconds: 604_800),
                UsageWindow(
                    title: "\(WindowTitle.forSeconds(604_800)) · Fable",
                    usedPercent: 10,
                    resetsAt: now.addingTimeInterval(320_000),
                    windowSeconds: 604_800,
                    scope: "Fable"),
            ],
            fetchedAt: now))
        states[.cursor] = .stale(UsageSnapshot(
            planName: "Pro",
            windows: [
                UsageWindow(
                    title: L10n.t("Monthly plan", "月度套餐"),
                    usedPercent: 61,
                    detail: "$12.30 / $20.00",
                    resetsAt: now.addingTimeInterval(900_000)),
            ],
            fetchedAt: now.addingTimeInterval(-4_200)),
            error: ProviderError.unauthorized.errorDescription ?? "")
        states[.zai] = .failed(ProviderError.notConfigured(hint: ProviderID.zai.setupHint)
            .errorDescription ?? "")
        return states
    }

    private static func sampleCost() -> CostSummary {
        // A believable 30 days: quiet weekends, a ramp, one spike.
        let shape: [Double] = [
            12, 18, 4, 2, 22, 31, 27, 19, 6, 3,
            24, 38, 44, 29, 15, 5, 2, 33, 41, 52,
            47, 22, 8, 4, 36, 58, 214, 61, 33, 27,
        ]
        let today = Calendar.current.startOfDay(for: referenceDate)
        let daily = shape.enumerated().compactMap { index, usd -> DailyCost? in
            guard let day = Calendar.current.date(
                byAdding: .day, value: index - (shape.count - 1), to: today) else { return nil }
            return DailyCost(day: day, usd: usd, tokens: Int(usd * 260_000))
        }
        let total = shape.reduce(0, +)
        let todayUSD = shape.last ?? 0
        let yesterdayUSD = shape.dropLast().last ?? 0
        func split(_ amount: Double) -> [CostSource: Double] {
            [.claudeCode: amount * 0.63, .codexCLI: amount * 0.35, .openCode: amount * 0.02]
        }
        var summary = CostSummary(
            todayUSD: todayUSD,
            todayTokens: Int(todayUSD * 260_000),
            windowBySource: split(total),
            windowUSD: total,
            windowTokens: Int(total * 260_000),
            daily: daily,
            topModel: "claude-opus-5")
        summary.windowDays = shape.count
        summary.periods = [
            .today: SpendBreakdown(
                usd: todayUSD, tokens: Int(todayUSD * 260_000), bySource: split(todayUSD)),
            .yesterday: SpendBreakdown(
                usd: yesterdayUSD, tokens: Int(yesterdayUSD * 260_000),
                bySource: split(yesterdayUSD)),
            .window: SpendBreakdown(
                usd: total, tokens: Int(total * 260_000), bySource: split(total)),
        ]
        return summary
    }

    /// Snapshots must not shift with the wall clock, so every sample date is
    /// derived from one fixed instant.
    private static let referenceDate = Date(timeIntervalSince1970: 1_787_760_000)

    /// A fresh store per image: `ImageRenderer` runs outside a SwiftUI update
    /// transaction, so mutating a `@Published` between renders traps with
    /// "no current update to enqueue action to".
    private static func makeStore(selected: ProviderID?) -> UsageStore {
        let store = UsageStore.preview(
            enabled: [.codex, .claude, .cursor, .zai],
            states: sampleStates(),
            cost: sampleCost(),
            history: [
                .codex: [8, 11, 14, 14, 19, 23, 22, 27, 31, 36],
                .claude: [4, 9, 9, 13, 12, 15, 17, 16, 18, 18],
            ])
        store.selected = selected
        // Three kept Codex accounts, the way #6 asked for them: the one signed
        // in, one with its week mostly spent, one whose sign-in has lapsed.
        let now = referenceDate
        store.codexAccounts.seedForPreview(
            saved: [
                CodexAccount(id: "acct-dev", email: "dev@example.com", plan: "pro", savedAt: now),
                CodexAccount(id: "acct-plus", email: "plus@example.com", plan: "plus", savedAt: now),
                CodexAccount(id: "acct-old", email: "spare@example.com", plan: "plus", savedAt: now),
            ],
            activeID: "acct-dev",
            readings: [
                "acct-plus": .init(snapshot: UsageSnapshot(planName: "Plus", windows: [
                    UsageWindow(title: WindowTitle.forSeconds(604_800), usedPercent: 72,
                                resetsAt: now.addingTimeInterval(260_000), windowSeconds: 604_800),
                ])),
                "acct-old": .init(snapshot: nil, error: CodexAccountError.signInAgain(email: "spare@example.com").localizedDescription),
            ])
        seedClaudeSignIns(store)
        return store
    }

    /// Personal and Work, the second reading the team organization.
    private static func seedProfiles(_ store: UsageStore) {
        store.experience.accountProfiles = [
            AccountProfile(id: "personal", name: L10n.t("Personal", "个人")),
            AccountProfile(id: "work", name: L10n.t("Work", "工作"),
                           claudeService: "Claude Code-credentials-1a2b3c4d", codexAccountID: "acct-plus"),
        ]
        store.experience.activeProfileID = "personal"
    }

    /// Two more Claude Code sign-ins, the way #8 has them: a team
    /// organization of the same email, and one left idle until it ran out.
    private static func seedClaudeSignIns(_ store: UsageStore) {
        let now = Date()
        store.claudeSignIns.seedForPreview(
            card: ClaudeProvider.Identity(email: "you@example.com", organization: "you@example.com's Organization"),
            others: [
                ClaudeSignIns.Reading(
                    id: "Claude Code-credentials-1a2b3c4d",
                    identity: ClaudeProvider.Identity(email: "you@example.com", organization: "Acme Studio"),
                    plan: "Team",
                    snapshot: UsageSnapshot(planName: "Team", windows: [
                        UsageWindow(title: WindowTitle.forSeconds(18_000), usedPercent: 38,
                                    resetsAt: now.addingTimeInterval(7_400), windowSeconds: 18_000),
                        UsageWindow(title: WindowTitle.forSeconds(604_800), usedPercent: 61,
                                    resetsAt: now.addingTimeInterval(300_000), windowSeconds: 604_800),
                    ])),
                ClaudeSignIns.Reading(
                    id: "Claude Code-credentials-9f8e7d6c",
                    identity: ClaudeProvider.Identity(email: "side@example.com", organization: "Side Project"),
                    plan: "Pro",
                    error: ClaudeSignIns.expiredMessage),
            ])
    }

    /// The island, off-screen: the collapsed strip with its glow at rest and
    /// alerting, then the open panel on each page and in each chart style.
    /// Uses the sample providers and the real preferences otherwise.
    static func islandPreview(directory: String) {
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = makeStore(selected: nil)
        store.experience.islandGlow = true
        let notch = IslandCoordinator.NotchMetrics(notchWidth: 200, height: 38)
        let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 0, style: .continuous)
        for (name, colour, low) in [("rest", Palette.cobalt, AlertLevel.none), ("alert", Palette.red, .none), ("low-warning", Palette.amber, .warning), ("low-critical", Palette.red, .critical)] {
            let strip = ZStack(alignment: .top) {
                IslandGlow(shape: shape, color: colour, ambient: true, sweeping: false)
                if low != .none {
                    LowQuotaFlash(shape: shape, color: Palette.alert(low), animating: false)
                }
                shape.fill(Color.black)
                NotchStrip(store: store, metrics: notch, slots: 2)
            }
            .frame(width: notch.totalWidth(slots: 2), height: notch.height)
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
            .environment(\.colorScheme, .dark)
            render(strip, to: url, name: "island-strip-\(name)", backing: Color(hex: "D8D8D8"))
        }
        if let strip = MenuBarIcon.strip([(id: .claude, percent: 63), (id: .codex, percent: 100), (id: .cursor, percent: 7)]),
           let tiff = strip.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:])
        {
            try? png.write(to: url.appendingPathComponent("menubar-strip.png"))
        }
        // The reset moment: the strip with its banner, a row saying it just
        // reset, and the glyph in its refill green.
        let banner = ResetBanner(provider: .claude, name: L10n.t("5-hour", "5 小时"), others: 1, usedBefore: 96, usedNow: 0)
        let bannerWidth = max(notch.totalWidth(slots: 2), 400)
        let resetStrip = ZStack(alignment: .top) {
            IslandGlow(shape: shape, color: banner.provider.accent, ambient: true, sweeping: false)
            shape.fill(Color.black)
            VStack(spacing: 0) {
                NotchStrip(store: store, metrics: notch, slots: 2)
                ResetBannerRow(banner: banner, settled: true)
            }
        }
        .frame(width: bannerWidth, height: notch.height + ResetBannerRow.height)
        .padding(.horizontal, 22)
        .padding(.bottom, 22)
        .environment(\.colorScheme, .dark)
        render(resetStrip, to: url, name: "island-reset-banner", backing: Color(hex: "D8D8D8"))
        if let window = store.states[.claude]?.snapshot?.windows.first {
            store.recentResets["\(ProviderID.claude.rawValue)|\(window.id)"] = Date().addingTimeInterval(600)
            let row = QuotaRowView(store: store, id: .claude, window: window)
                .frame(width: 320)
                .padding(16)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
            render(row, to: url, name: "row-just-reset", backing: .black)
            store.recentResets = [:]
        }
        let callout = ResetCallout(store: store, banner: banner, settled: true)
            .padding(20)
            .background(Color(hex: "1A1D24"))
        render(callout, to: url, name: "dock-reset-callout", backing: Color(hex: "1A1D24"))
        let sweep = ZStack {
            ProviderRing(id: .claude, percent: 0, mode: store.meterMode, showsLabel: false)
            ResetSweep(color: ProviderID.claude.accent, diameter: ProviderRing.defaultDiameter)
        }
        .frame(width: 74, height: 74)
        .background(Color.black)
        render(sweep, to: url, name: "dock-reset-ring", backing: .black)
        // Every provider's mark in a dock ring, to check the marks against
        // the black disc: a dark mark taken for a coloured one vanishes.
        let rings = LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 8), count: 6), spacing: 8) {
            ForEach(ProviderID.allCases) { id in
                VStack(spacing: 4) {
                    ProviderRing(id: id, percent: 40, mode: .used, showsLabel: false)
                    Text(id.displayName).font(.system(size: 8)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
        }
        .padding(12)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        render(rings, to: url, name: "dock-rings-all", backing: .black)
        for (name, used) in [("low-warning", 88.0), ("low-critical", 97.0)] {
            let dockShape = EdgeDockView.dockShape(onLeft: false)
            let handle = ZStack {
                LowQuotaFlash(shape: dockShape, color: Palette.alert(LowQuota.level(used: used)), animating: false)
                dockShape.fill(Color.black)
                DockHandle(fraction: CGFloat(store.meterMode.shownPercent(fromUsed: used) / 100), tint: Color(hex: UsageRamp.hex(used: used)), onLeft: false)
            }
            .frame(width: EdgeDockCoordinator.handleWidth, height: EdgeDockCoordinator.handleHeight)
            .padding(22)
            .environment(\.colorScheme, .dark)
            render(handle, to: url, name: "dock-handle-\(name)", backing: Color(hex: "D8D8D8"))
        }

        let bridge = IslandCoordinator.Bridge()
        // Open, the window is the panel with no margin round it. Rows follow
        // the owner's slots setting, which is read here, never written.
        let rows = min(store.islandSlots, max(1, store.islandProviders.count))
        // The classic panel, then codex-island's wide one.
        for wide in [false, true] {
            store.experience.islandWidePanel = wide
            for page in IslandPanel.Page.allCases {
                for chart in page == .quota ? IslandChartStyle.allCases : [IslandChartStyle.stepped] {
                    store.experience.islandChart = chart
                    bridge.page = page
                    let size = NSSize(
                        width: IslandPanelLayout.width(notchWidth: notch.notchWidth, wide: wide),
                        height: IslandPanelLayout.height(rows: rows, notch: notch.height, wide: wide))
                    let panel = ZStack(alignment: .top) {
                        shape.fill(Color.black)
                        IslandPanel(store: store, notch: notch, bridge: bridge)
                    }
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark)
                    render(panel, to: url, name: "island-\(wide ? "wide-" : "")\(page)-\(chart.rawValue)", backing: Color(hex: "D8D8D8"))
                }
            }
        }
        store.experience.islandWidePanel = false
        // The overview with two tools, where the bars keep the tiles' height.
        bridge.page = .overview
        for period in Array(store.cost.periods.keys) {
            store.cost.periods[period]?.bySource[.openCode] = nil
        }
        let twoTools = ZStack(alignment: .top) {
            shape.fill(Color.black)
            IslandPanel(store: store, notch: notch, bridge: bridge)
        }
        .frame(width: IslandPanelLayout.width(notchWidth: notch.notchWidth), height: IslandPanelLayout.height(rows: rows, notch: notch.height))
        .environment(\.colorScheme, .dark)
        render(twoTools, to: url, name: "island-overview-two-tools", backing: Color(hex: "D8D8D8"))

        notUpdatingPreview(directory: url, notch: notch, shape: shape)
    }

    /// Providers that are not updating, as the island, the menu card, the
    /// dock's card and the settings row show them, in both languages.
    /// Dated from the real clock: how old a reading is and whether a reset
    /// has passed are read against it.
    private static func failingStates(extra: Int = 0) -> [ProviderID: ProviderPhase] {
        let now = Date()
        var states: [ProviderID: ProviderPhase] = [
            .codex: .loaded(UsageSnapshot(
                planName: "Pro 200",
                windows: [
                    UsageWindow(
                        title: WindowTitle.forSeconds(604_800),
                        usedPercent: 100,
                        resetsAt: now.addingTimeInterval(2 * 86_400 + 5 * 3600),
                        isActive: true,
                        windowSeconds: 604_800),
                ],
                fetchedAt: now.addingTimeInterval(-120))),
            // Signed out three hours ago: the last reading stands in, and
            // its 5-hour window has reset since.
            .claude: .stale(UsageSnapshot(
                planName: "Max",
                windows: [
                    UsageWindow(
                        title: WindowTitle.forSeconds(18_000),
                        usedPercent: 25,
                        resetsAt: now.addingTimeInterval(-40 * 60),
                        isActive: true,
                        windowSeconds: 18_000),
                    UsageWindow(
                        title: WindowTitle.forSeconds(604_800),
                        usedPercent: 40,
                        resetsAt: now.addingTimeInterval(3 * 86_400),
                        windowSeconds: 604_800),
                ],
                fetchedAt: now.addingTimeInterval(-3 * 3600)),
                error: ProviderError.sessionExpired(LocalCredentials.claudeSignedOutHint).errorDescription ?? ""),
            .antigravity: .failed(ProviderError.notConfigured(hint: L10n.t(
                "Antigravity isn't running, and the sign-in token it saved has expired. Open Antigravity and the quota shows again; no need to sign in.",
                "Antigravity 没有运行，保存的登录令牌也已过期。打开 Antigravity 就能重新读到额度，不用重新登录。")).errorDescription ?? ""),
            .zhipu: .failed(ProviderError.notConfigured(hint: ProviderID.zhipu.setupHint).errorDescription ?? ""),
        ]
        for id in [ProviderID.deepseek, .openrouter, .qwen].prefix(extra) {
            states[id] = .failed(ProviderError.unauthorized.errorDescription ?? "")
        }
        return states
    }

    private static func failingStore(extra: Int = 0, recovered: Bool = false) -> UsageStore {
        var states = failingStates(extra: extra)
        var enabled: [ProviderID] = [.codex, .claude, .antigravity, .zhipu]
        enabled += [ProviderID.deepseek, .openrouter, .qwen].prefix(extra)
        if recovered {
            // Everything read: the reading Claude had, current again.
            states[.claude] = states[.claude]?.snapshot.map { .loaded($0) }
            enabled = [.codex, .claude]
        }
        let store = UsageStore.preview(enabled: enabled, states: states, claudeCredential: recovered ? .available : .signedOut)
        for id in [ProviderID.codex, .claude] {
            store.serviceStatus[id] = ServiceStatus(
                level: .operational,
                description: "",
                pageURL: URL(string: id == .codex ? "https://status.openai.com" : "https://status.anthropic.com")!,
                checkedAt: Date())
        }
        return store
    }

    /// Codex with the plan's week spent and the Luna reserve in use, parsed
    /// through the real decoder from the shape recorded on 2026-09-19.
    /// `logged`: with a month of Codex CLI traffic in the local logs, so the
    /// callout's usage face has bars to draw — what decides the card's
    /// height when the plan reports few windows.
    /// Codex and Claude as they read in October 2026: Codex credits and a
    /// reset, Claude a Full reset and a Cloud session credit.
    /// The default Claude Code sign-in is signed out, so the card reads the
    /// Claude app's, whose keychain key is still to be allowed; a second
    /// sign-in sits beside it, and a third that has run out.
    private static func claudeWebAuthorizationStore() -> UsageStore {
        let hint = ProviderError.needsAuthorization(hint: ClaudeWebSession.authorizationHint).errorDescription ?? ""
        let store = UsageStore.preview(
            enabled: [.claude],
            states: [.claude: .failed(hint)],
            claudeCredential: .signedOut,
            claudeWebNeedsAuthorization: true)
        store.claudeSignIns.seedForPreview(
            card: ClaudeProvider.Identity(email: "you@example.com", accountID: "you", organizationID: "org-you"),
            others: [
                claudeSignInPreview("Claude Code-credentials-9f8e7d6c", email: "side@example.com", account: "side", state: .ready),
                claudeSignInPreview("Claude Code-credentials-1a2b3c4d", email: "you@example.com", account: "you", state: .expired),
            ],
            cardState: .signedOut)
        return store
    }

    /// The Claude app's sign-in answering while Claude Code is signed out: the
    /// address says where it came from, and the menu says what the default
    /// sign-in is doing.
    private static func claudeWebSourceStore() -> UsageStore {
        let snapshot = UsageSnapshot(
            planName: "Pro", account: "app-user@example.com",
            windows: [UsageWindow(title: WindowTitle.forSeconds(18_000), usedPercent: 31,
                                  resetsAt: Date().addingTimeInterval(7_000), windowSeconds: 18_000)],
            source: L10n.t("Claude app", "Claude 桌面应用"))
        let store = UsageStore.preview(enabled: [.claude], states: [.claude: .loaded(snapshot)], claudeCredential: .signedOut)
        store.claudeSignIns.seedForPreview(
            card: ClaudeProvider.Identity(email: "you@example.com", accountID: "you", organizationID: "org-you"),
            others: [claudeSignInPreview("Claude Code-credentials-9f8e7d6c", email: "side@example.com", account: "side", state: .ready)],
            cardState: .signedOut)
        // The status badge shares the line with the address and the source,
        // which is what makes it tight enough to truncate.
        store.serviceStatus[.claude] = ServiceStatus(
            level: .operational,
            description: "",
            pageURL: URL(string: "https://status.anthropic.com")!,
            checkedAt: Date())
        return store
    }

    private static func claudeSignInPreview(
        _ service: String, email: String, account: String, state: ClaudeSignIns.State) -> ClaudeSignIns.Reading
    {
        var reading = ClaudeSignIns.Reading(
            id: service,
            identity: ClaudeProvider.Identity(email: email, accountID: account, organizationID: "org-\(account)"),
            plan: "Pro")
        reading.state = state
        return reading
    }

    /// `expiring`: the same accounts a day from their deadlines — a Codex
    /// reset and a Claude reset in 21 hours, Codex's credits in 47 minutes.
    private static func givenCreditsStore(withClaudeSignIns: Bool = false, expiring: Bool = false) -> UsageStore {
        let codexJSON = """
        {"email":"you@example.com","plan_type":"pro",
         "rate_limit":{"allowed":true,"limit_reached":false,
           "primary_window":{"used_percent":8,"limit_window_seconds":604800,"reset_after_seconds":192904}},
         "additional_rate_limits":[{"limit_name":"gpt-reserve","metered_feature":"base_model_inference",
           "rate_limit":{"allowed":true,"limit_reached":false,
             "primary_window":{"used_percent":0,"limit_window_seconds":604800,"reset_after_seconds":604800}},
           "normal_model_slug":"gpt-5.6-luna"}],
         "credits":{"has_credits":true,"unlimited":false,"balance":"62500","approx_local_messages":[15625,81250]},
         "rate_limit_reset_credits":{"available_count":1,"applicable_available_count":0}}
        """
        var codex = (try? CodexProvider.parse(Data(codexJSON.utf8))) ?? UsageSnapshot(windows: [])
        codex.resetCredits?.credits = [ResetCredit(title: L10n.t("Full reset", "完全重置"), expiresAt: Date().addingTimeInterval(28 * 86_400))]
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(35 * 86_400))
        let claudeJSON = """
        {"five_hour":{"utilization":2.0,"resets_at":null},"seven_day":{"utilization":6.0,"resets_at":null},
         "iguana_necktie":{"utilization":0.0,"resets_at":"\(expiry)","limit_dollars":250,"used_dollars":0.0,"remaining_dollars":250.0},
         "limits":[{"kind":"session","percent":2,"resets_at":null,"is_active":false},
                   {"kind":"weekly_all","percent":6,"resets_at":null,"is_active":true}]}
        """
        var claude = (try? ClaudeProvider.parse(Data(claudeJSON.utf8))) ?? UsageSnapshot(windows: [])
        claude.planName = "Max"
        claude.account = "you@example.com"
        claude.resetCredits = ResetCredits(available: 1, applicable: 0, totalEarned: 1, credits: [
            ResetCredit(id: "launch", title: "Full reset", expiresAt: Date().addingTimeInterval(21 * 86_400)),
        ])
        if expiring {
            codex.resetCredits = ResetCredits(available: 3, applicable: 0, totalEarned: 3, credits: [
                ResetCredit(id: "soon", title: "Full reset", expiresAt: Date().addingTimeInterval(21 * 3600 + 600)),
                ResetCredit(id: "later", title: "Full reset", expiresAt: Date().addingTimeInterval(18 * 86_400 + 60)),
                ResetCredit(id: "last", title: "Full reset", expiresAt: Date().addingTimeInterval(25 * 86_400 + 60)),
            ])
            if let index = codex.windows.firstIndex(where: { $0.credit != nil }) {
                codex.windows[index].credit?.caption = L10n.t("Given 62,500 credits", "赠送 62,500 点")
                codex.windows[index].credit?.expiresAt = Date().addingTimeInterval(47 * 60 + 30)
            }
            claude.resetCredits?.credits = [ResetCredit(id: "launch", title: "Full reset", expiresAt: Date().addingTimeInterval(21 * 3600 + 600))]
        }
        let store = UsageStore.preview(enabled: [.codex, .claude], states: [.codex: .loaded(codex), .claude: .loaded(claude)])
        if withClaudeSignIns { seedClaudeSignIns(store) }
        return store
    }

    private static func codexReserveStore(logged: Bool = false) -> UsageStore {
        let json = """
        {"email":"you@example.com","plan_type":"pro",
         "rate_limit":{"allowed":false,"limit_reached":true,
           "primary_window":{"used_percent":100,"limit_window_seconds":604800,"reset_after_seconds":17880}},
         "additional_rate_limits":[{"limit_name":"gpt-reserve","metered_feature":"base_model_inference",
           "rate_limit":{"allowed":true,"limit_reached":false,
             "primary_window":{"used_percent":19,"limit_window_seconds":604800,"reset_after_seconds":411591}},
           "normal_model_slug":"gpt-5.6-luna"}]}
        """
        let snapshot = (try? CodexProvider.parse(Data(json.utf8))) ?? UsageSnapshot(windows: [])
        var ledger = UsageLedger.empty
        if logged {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            let first = calendar.date(from: DateComponents(year: calendar.component(.year, from: today), month: 1, day: 1)) ?? today
            var days: [UsageDay] = []
            var day = first
            while day <= today {
                var entry = UsageDay(day: day)
                let back = calendar.dateComponents([.day], from: day, to: today).day ?? 0
                if back < 30 {
                    entry.bySource[.codexCLI] = 400_000 + (back * 391_919) % 1_600_000
                    entry.usd = Double(entry.tokens) * 0.000_002
                }
                days.append(entry)
                day = calendar.date(byAdding: .day, value: 1, to: day) ?? today.addingTimeInterval(1)
            }
            ledger = UsageLedger(year: calendar.component(.year, from: today), days: days, today: today)
        }
        let store = UsageStore.preview(enabled: [.codex], states: [.codex: .loaded(snapshot)], ledger: ledger)
        if logged { store.archive.fullScanDone = true }
        store.serviceStatus[.codex] = ServiceStatus(
            level: .operational, description: "",
            pageURL: URL(string: "https://status.openai.com")!, checkedAt: Date())
        return store
    }

    private static func notUpdatingPreview(directory url: URL, notch: IslandCoordinator.NotchMetrics, shape: UnevenRoundedRectangle) {
        let backing = Color(hex: "D8D8D8")
        let chart = ConfigStore.shared.experience.islandChart
        func island(_ store: UsageStore, list: Bool = false) -> some View {
            let bridge = IslandCoordinator.Bridge()
            store.experience.islandChart = chart
            let rows = min(store.islandSlots, max(1, store.islandProviders.count))
            return ZStack(alignment: .top) {
                shape.fill(Color.black)
                IslandPanel(store: store, notch: notch, bridge: bridge, showsFailures: list)
            }
            .frame(
                width: IslandPanelLayout.width(notchWidth: notch.notchWidth),
                height: IslandPanelLayout.height(rows: rows, notch: notch.height))
            .environment(\.colorScheme, .dark)
        }
        for language in [L10n.Language.zhHans, .en] {
            L10n.override = language
            let suffix = language == .en ? "en" : "zh"
            render(island(failingStore()), to: url, name: "island-not-updating-\(suffix)", backing: backing)
            render(island(failingStore(), list: true), to: url, name: "island-not-updating-list-\(suffix)", backing: backing)
            // More than the room above the footer holds.
            render(island(failingStore(extra: 3), list: true), to: url, name: "island-not-updating-list-crowded-\(suffix)", backing: backing)
            let refreshing = failingStore()
            refreshing.isForceRefreshing = true
            render(island(refreshing), to: url, name: "island-refreshing-\(suffix)", backing: backing)
            let stillFailing = failingStore()
            stillFailing.refreshOutcome = RefreshOutcome(failing: stillFailing.failingProviders.count)
            render(island(stillFailing), to: url, name: "island-refreshed-not-updating-\(suffix)", backing: backing)
            let recovered = failingStore(recovered: true)
            recovered.refreshOutcome = .allUpToDate
            render(island(recovered), to: url, name: "island-refreshed-all-up-to-date-\(suffix)", backing: backing)

            let card = ProviderCardView(store: failingStore(), id: .claude)
                .frame(width: 340)
                .padding(12)
                .background(Color(white: 0.06))
                .environment(\.colorScheme, .dark)
            render(card, to: url, name: "panel-card-not-updating-\(suffix)", backing: Color(white: 0.06))
            render(
                ProviderCardView(store: codexReserveStore(), id: .codex)
                    .frame(width: 340)
                    .padding(12)
                    .background(Color(white: 0.06))
                    .environment(\.colorScheme, .dark),
                to: url, name: "panel-card-codex-reserve-\(suffix)", backing: Color(white: 0.06))
            // What the accounts were given — credits and resets — waiting
            // under the arrow, folded and opened.
            for expanded in [false, true] {
                for id in [ProviderID.codex, .claude] {
                    let store = givenCreditsStore()
                    store.experience.expandedCards = expanded ? [id.rawValue] : []
                    render(
                        ProviderCardView(store: store, id: id)
                            .frame(width: 340)
                            .padding(12)
                            .background(Color(white: 0.06))
                            .environment(\.colorScheme, .dark),
                        to: url, name: "panel-card-given-\(id.rawValue)-\(expanded ? "open" : "folded")-\(suffix)",
                        backing: Color(white: 0.06))
                }
            }
            // The same a day from their deadlines: the badge with the card
            // folded, the marked rows opened.
            for expanded in [false, true] {
                for id in [ProviderID.codex, .claude] {
                    let store = givenCreditsStore(expiring: true)
                    store.experience.expandedCards = expanded ? [id.rawValue] : []
                    render(
                        ProviderCardView(store: store, id: id)
                            .frame(width: 340)
                            .padding(12)
                            .background(Color(white: 0.06))
                            .environment(\.colorScheme, .dark),
                        to: url, name: "panel-card-expiring-\(id.rawValue)-\(expanded ? "open" : "folded")-\(suffix)",
                        backing: Color(white: 0.06))
                }
            }
            render(
                ProviderCallout(store: givenCreditsStore(expiring: true), id: .codex, detail: true)
                    .padding(20)
                    .environment(\.colorScheme, .dark),
                to: url, name: "dock-card-expiring-codex-\(suffix)", backing: Color(hex: "3A4A5A"))
            // Claude Code's other config dirs' sign-ins under the arrow (#8).
            let organizations = givenCreditsStore(withClaudeSignIns: true)
            organizations.experience.expandedCards = [ProviderID.claude.rawValue]
            render(
                ProviderCardView(store: organizations, id: .claude)
                    .frame(width: 340)
                    .padding(12)
                    .background(Color(white: 0.06))
                    .environment(\.colorScheme, .dark),
                to: url, name: "panel-card-claude-organizations-\(suffix)",
                backing: Color(white: 0.06))
            // The same cards copied as an image: folded, the card alone;
            // opened, all that is under the arrow too, addresses left out.
            let copied: [(String, () -> UsageStore)] = [
                ("accounts", { makeStore(selected: nil) }),
                ("given", { givenCreditsStore(withClaudeSignIns: true) }),
            ]
            for expanded in [false, true] {
                for id in [ProviderID.codex, .claude] {
                    for (kind, make) in copied {
                        let store = make()
                        store.experience.expandedCards = expanded ? [id.rawValue] : []
                        render(
                            ShareableCard(store: store) { ProviderCardView(store: store, id: id, forExport: true) },
                            to: url, name: "copy-card-\(kind)-\(id.rawValue)-\(expanded ? "open" : "folded")-\(suffix)",
                            backing: .black)
                    }
                }
            }
            // The dock's full card with profiles to switch between (#8). Set
            // on the store directly: `updateExperience` would save them.
            let profiled = givenCreditsStore(withClaudeSignIns: true)
            seedProfiles(profiled)
            render(
                ProviderCallout(store: profiled, id: .claude, detail: true)
                    .padding(20)
                    .environment(\.colorScheme, .dark),
                to: url, name: "dock-callout-claude-profiles-\(suffix)", backing: Color(hex: "3A4A5A"))
            let callout = ProviderCallout(store: failingStore(), id: .claude)
                .padding(20)
                .environment(\.colorScheme, .dark)
            render(callout, to: url, name: "dock-callout-not-updating-\(suffix)", backing: Color(hex: "3A4A5A"))
            // Claude Code signed out, the Claude app's sign-in waiting on its
            // keychain key: the error names a button, and the other sign-in
            // is one press away, on the dock's card and the panel's.
            render(
                ProviderCallout(store: claudeWebAuthorizationStore(), id: .claude)
                    .padding(20)
                    .environment(\.colorScheme, .dark),
                to: url, name: "dock-callout-claude-web-authorization-\(suffix)", backing: Color(hex: "3A4A5A"))
            render(
                ProviderCardView(store: claudeWebAuthorizationStore(), id: .claude)
                    .frame(width: 340)
                    .padding(12)
                    .background(Color(white: 0.06))
                    .environment(\.colorScheme, .dark),
                to: url, name: "panel-card-claude-web-authorization-\(suffix)", backing: Color(white: 0.06))
            render(
                ProviderCallout(store: claudeWebSourceStore(), id: .claude)
                    .padding(20)
                    .environment(\.colorScheme, .dark),
                to: url, name: "dock-callout-claude-web-source-\(suffix)", backing: Color(hex: "3A4A5A"))
            render(
                ProviderCallout(store: claudeWebSourceStore(), id: .claude, detail: true)
                    .padding(20)
                    .environment(\.colorScheme, .dark),
                to: url, name: "dock-callout-claude-web-source-detail-\(suffix)", backing: Color(hex: "3A4A5A"))
            // Two windows on the front and a month of bars on the back: the
            // card must be no taller than the two rows need.
            render(
                ProviderCallout(store: codexReserveStore(logged: true), id: .codex)
                    .padding(20)
                    .environment(\.colorScheme, .dark),
                to: url, name: "dock-callout-codex-reserve-\(suffix)", backing: Color(hex: "3A4A5A"))
            // The same card turned over: the bars at their shortest.
            render(
                ProviderCallout(store: codexReserveStore(logged: true), id: .codex, flipped: true)
                    .padding(20)
                    .environment(\.colorScheme, .dark),
                to: url, name: "dock-callout-codex-reserve-usage-\(suffix)", backing: Color(hex: "3A4A5A"))
            write(
                ProviderSettingsRow(store: failingStore(), id: .claude, isExpanded: false, onToggle: {})
                    .environment(\.glassDisabled, true)
                    .frame(width: 620)
                    .padding(Design.space4),
                to: url,
                name: "settings-row-claude-signed-out-\(suffix)")
        }
        L10n.override = ConfigStore.shared.language
    }

    /// Renders every menu-bar style across a range of levels, so a style can
    /// be judged on whether its gradations are actually readable rather than
    /// on how it sounds.
    static func iconPreview(directory: String) {
        let base = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let levels: [Double] = [0, 12, 25, 40, 50, 63, 75, 88, 100]
        L10n.override = .zhHans

        let sheet = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                Text("").frame(width: 74, alignment: .leading)
                ForEach(levels, id: \.self) { level in
                    Text("\(Int(level))%")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 40)
                }
            }
            ForEach(MenuBarStyle.allCases) { style in
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(style.displayName)
                            .font(.system(size: 11, weight: .semibold))
                        if let steps = style.steps {
                            Text("\(steps) 格")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("连续")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 74, alignment: .leading)
                    ForEach(levels, id: \.self) { level in
                        // `.used` so the fill matches the printed figure.
                        Image(nsImage: MenuBarIcon.render(
                            percent: level, style: style, mode: .used))
                            .frame(width: 40, height: 22)
                    }
                }
            }
        }
        .padding(16)

        render(sheet, to: base, name: "icon-styles", backing: Color(hex: "F5F5F5"))

        // Alert states across levels — this is where an empty meter and a full
        // one can end up looking the same.
        let alertSheet = VStack(alignment: .leading, spacing: 10) {
            ForEach([AlertLevel.none, .warning, .critical], id: \.rawValue) { level in
                HStack(spacing: 0) {
                    Text(level.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 60, alignment: .leading)
                    ForEach([0.0, 25.0, 50.0, 75.0, 100.0], id: \.self) { used in
                        VStack(spacing: 2) {
                            Image(nsImage: MenuBarIcon.render(
                                percent: used, style: .grid, level: level, mode: .remaining))
                                .frame(width: 44, height: 22)
                            Text("用\(Int(used))%")
                                .font(.system(size: 8))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text("mode=remaining：用 100% ⇒ 剩 0% ⇒ 应该 0 格亮")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        render(alertSheet, to: base, name: "icon-alerts", backing: Color(hex: "F5F5F5"))

        // Glanceability comparison: can you read the proportion without
        // consciously counting?
        let compareLevels: [Double] = [0, 20, 40, 60, 80, 100]
        let compare = VStack(alignment: .leading, spacing: 14) {
            Text("同一组「已用」百分比，两种样式对比")
                .font(.system(size: 11, weight: .semibold))
            ForEach([MenuBarStyle.grid, .segments, .ticks, .bar], id: \.rawValue) { style in
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(style.displayName)
                            .font(.system(size: 11, weight: .semibold))
                        Text(style.steps.map { "\($0) 格" } ?? "连续")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 70, alignment: .leading)
                    ForEach(compareLevels, id: \.self) { used in
                        VStack(spacing: 3) {
                            Image(nsImage: MenuBarIcon.render(
                                percent: used, style: style, mode: .used))
                                .frame(width: 46, height: 22)
                            Text("\(Int(used))%")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text("mode=used：填充越多＝用得越多")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        render(compare, to: base, name: "icon-compare", backing: Color(hex: "F5F5F5"))

        // Dual glyph: both horizons, and the single-horizon fallback.
        let cases: [(String, MeterReading)] = [
            ("短5 长39", MeterReading(short: 5, long: 39)),
            ("短25 长39", MeterReading(short: 25, long: 39)),
            ("短80 长20", MeterReading(short: 80, long: 20)),
            ("短10 长95", MeterReading(short: 10, long: 95)),
            ("短100 长100", MeterReading(short: 100, long: 100)),
            ("仅长39 (Pro)", MeterReading(long: 39)),
            ("仅长100", MeterReading(long: 100)),
            ("无数据", MeterReading()),
        ]
        let dualSheet = VStack(alignment: .leading, spacing: 12) {
            Text("双层：上＝短窗口(5h/滚动)　下＝长窗口(7d/30d/账单周期)")
                .font(.system(size: 11, weight: .semibold))
            ForEach([MenuBarStyle.dualBar, .dual], id: \.rawValue) { style in
                HStack(spacing: 0) {
                    Text(style.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 72, alignment: .leading)
                    ForEach(cases, id: \.0) { label, reading in
                        VStack(spacing: 3) {
                            Image(nsImage: MenuBarIcon.render(
                                reading: reading, style: style, mode: .used))
                                .frame(width: 52, height: 24)
                            Text(label)
                                .font(.system(size: 8))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text("已用口径 · 只有一个窗口时收敛成单行居中，而不是画一行空的")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        render(dualSheet, to: base, name: "icon-dual", backing: Color(hex: "F5F5F5"))

        // The Settings picker itself. `SettingsView` as a whole cannot be
        // rendered (it assigns @State from onAppear), but this component can.
        let picker = MenuBarStylePicker(selection: .grid, mode: .remaining, onSelect: { _ in })
            .frame(width: 420)
            .padding(16)
        render(picker, to: base, name: "icon-picker", backing: Color(hex: "F5F5F5"))
        render(
            picker.environment(\.colorScheme, .dark),
            to: base,
            name: "icon-picker-dark",
            backing: Color(hex: "1E1E1E"))
        L10n.override = ConfigStore.shared.language
        FileHandle.standardOutput.write(Data("Wrote icon sheet to \(base.path)\n".utf8))
    }

    /// Renders the settings window section by section: `--settings-preview <dir>`.
    ///
    /// Glass and vibrancy do not survive `ImageRenderer` — the flat stand-in is
    /// what comes out. Read this for spacing, alignment and truncation; judge
    /// the material on screen.
    /// A release as the update card would show it, for previews.
    static var sampleRelease: UpdateRelease {
        let notes = """
        ### 2026-09-14

        #### Added

        - The menu bar icon's right-click menu is redone, with Show in Menu Bar, Check for Updates, Feedback and About.
        - Provider cards in the panel can be dragged into a new order.

        #### Style

        - Each Settings section's title and its explanation share one line.

        #### Fixed

        - With automatic update checks turned off, Check now did nothing.

        ---

        ### 2026-09-14

        #### 新增

        - 菜单栏图标的右键菜单重做：显示在菜单栏、检查更新、反馈、关于。
        - 下拉面板里的服务商卡片可以按住拖动排序。

        #### 样式

        - 设置窗口右侧每个分区的标题和说明文字改为同一行显示。

        #### 修复

        - 关闭自动检查更新后，「立即检查」点了没有反应。
        """
        return UpdateRelease(
            version: "0.5.4", downloadURL: URL(string: "https://quota.bar/download/QuotaBar-0.5.4.zip")!,
            pageURL: URL(string: "https://quota.bar/changelog.html")!, notes: notes, publishedAt: Date())
    }

    static func settingsPreview(directory: String) {
        let base = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let store = makeStore(selected: nil)
        // Both on, so the Presentation page shows the island's and the dock's
        // options together. The store's own values only: nothing is saved.
        store.showsIsland = true
        store.showsDock = true
        for language in [L10n.Language.en, .zhHans] {
            L10n.override = language
            let suffix = language == .en ? "en" : "zh"
            for section in SettingsSection.allCases {
                for dark in [false, true] {
                    write(
                        SettingsView(store: store, scrollable: false, section: section),
                        to: base,
                        name: "settings-\(section.rawValue)-\(suffix)\(dark ? "-dark" : "")",
                        dark: dark)
                }
            }
        }

        // One provider expanded, which is the only state that shows the
        // credential field, the action row and the label column together.
        // One open provider row on its own — the whole pane clips at the
        // top — for the header's quick actions and the label column's
        // baselines. Codex has no action row; Cursor keeps one. Both get a
        // status reading, so the service-status row is drawn too.
        for id in [ProviderID.codex, .cursor] {
            store.serviceStatus[id] = ServiceStatus(
                level: .operational,
                description: "CLI, VS Code extension, Codex API, Codex Web",
                pageURL: URL(string: "https://status.openai.com")!,
                checkedAt: Date())
        }
        for language in [L10n.Language.zhHans, .en] {
            L10n.override = language
            let suffix = language == .en ? "en" : "zh"
            let profiled = makeStore(selected: nil)
            seedProfiles(profiled)
            write(
                ProfilesSettingsCard(store: profiled, signIns: profiled.claudeSignIns, accounts: profiled.codexAccounts)
                    .environment(\.glassDisabled, true)
                    .frame(width: 620)
                    .padding(Design.space4),
                to: base,
                name: "settings-profiles-\(suffix)",
                dark: false)
            for id in [ProviderID.codex, .cursor, .claude] {
                write(
                    ProviderSettingsRow(store: store, id: id, isExpanded: true, onToggle: {})
                        .frame(width: 620)
                        .padding(Design.space4),
                    to: base,
                    name: "settings-row-expanded-\(id.rawValue)-\(suffix)",
                    dark: false)
            }
        }
        // The Alerts page in full — the window's height clips it — for the
        // spend card at its foot.
        for language in [L10n.Language.zhHans, .en] {
            L10n.override = language
            write(
                VStack(alignment: .leading, spacing: Design.space3) { AlertsPane(store: store) }
                    .environment(\.glassDisabled, true)
                    .frame(width: 620)
                    .padding(Design.space4),
                to: base,
                name: "settings-alerts-full-\(language == .en ? "en" : "zh")",
                dark: false)
            // Presentation too: the island's and the dock's cards, both on.
            write(
                VStack(alignment: .leading, spacing: Design.space3) { PresentationPane(store: store) }
                    .environment(\.glassDisabled, true)
                    .frame(width: 620)
                    .padding(Design.space4),
                to: base,
                name: "settings-presentation-full-\(language == .en ? "en" : "zh")",
                dark: false)
        }

        // Quota Run, on sample data and with no key or network: the records
        // alone, the sign-in card over an empty ledger, the code waiting for
        // the browser, a signed-in page, one project open for editing, and a
        // best as the copied image.
        for language in [L10n.Language.zhHans, .en] {
            L10n.override = language
            let suffix = language == .en ? "en" : "zh"
            let records = RunCenter.preview(.records, now: referenceDate)
            let signIn = RunCenter.preview(.signIn, now: referenceDate)
            let signingIn = RunCenter.preview(.signingIn, now: referenceDate)
            let member = RunCenter.preview(.signedIn, now: referenceDate)
            write(runPane(RunRecordsCard(store: store, run: records, now: referenceDate)), to: base, name: "settings-run-records-\(suffix)")
            write(runPane(RunPane(store: store, run: signIn, now: referenceDate)), to: base, name: "settings-run-signin-\(suffix)")
            write(runPane(RunSignInCard(run: signingIn, now: referenceDate)), to: base, name: "settings-run-waiting-\(suffix)")
            write(runPane(RunPane(store: store, run: member, now: referenceDate)), to: base, name: "settings-run-signedin-\(suffix)")
            write(runPane(RunPane(store: store, run: member, now: referenceDate)), to: base, name: "settings-run-signedin-\(suffix)-dark", dark: true)
            if let account = member.account {
                write(runPane(RunProjectsCard(run: member, account: account, editing: 1)), to: base, name: "settings-run-project-editor-\(suffix)")
            }
            // Every provider account standing, including an account id
            // rather than an email and one unbound on this Mac.
            let standings = RunCenter.preview(.signedIn, now: referenceDate)
            standings.previewEveryStanding()
            if let account = standings.account {
                write(
                    runPane(RunProviderAccountsCard(run: standings, account: account, accounts: standings.localAccounts)),
                    to: base, name: "settings-run-provider-accounts-\(suffix)")
            }
            if let best = records.bests.first {
                render(RunShare.card(best, store: store), to: base, name: "run-share-card-\(suffix)", backing: .black)
            }
        }

        for language in [L10n.Language.zhHans, .en] {
            L10n.override = language
            write(
                ResetCalendarCard(store: store, now: referenceDate)
                    .environment(\.glassDisabled, true)
                    .frame(width: 620)
                    .padding(Design.space4),
                to: base,
                name: "usage-resets-\(language == .en ? "en" : "zh")",
                dark: false)
        }

        // The update card: found, and downloaded and verified.
        let sample = Self.sampleRelease
        for language in [L10n.Language.zhHans, .en] {
            L10n.override = language
            let suffix = language == .en ? "en" : "zh"
            for (name, stage) in [("available", Updater.Stage.available(sample)), ("ready", .readyToInstall(sample))] {
                store.updateStage = stage
                write(UpdateCard(store: store, scrollable: false), to: base, name: "update-\(name)-\(suffix)", dark: false)
            }
        }
        store.updateStage = .idle

        L10n.override = ConfigStore.shared.language
        FileHandle.standardOutput.write(Data("Wrote settings preview to \(base.path)\n".utf8))
    }

    /// A settings pane on its own, at the detail column's width.
    private static func runPane(_ content: some View) -> some View {
        VStack(alignment: .leading, spacing: Design.space3) { content }
            .environment(\.glassDisabled, true)
            .frame(width: 612)
            .padding(Design.space4)
    }

    /// Private fixtures exercise the real cards and sync projection without
    /// reading or writing the owner's account cache or preferences.
    static func xSubscriptionPreview(directory: String) {
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        L10n.override = .zhHans
        let now = Date()
        let info = XSubscriptionInfo(tier: "premium", workspaceID: "preview-workspace", seatID: "preview-seat")
        let weekly = L10n.t("Shared weekly usage", "共享每周额度")
        let cursor = UsageSnapshot(planName: "Premium", account: "demo@example.com", windows: [
            UsageWindow(title: weekly, usedPercent: 18, resetsAt: now.addingTimeInterval(604_800), windowSeconds: 604_800),
        ], fetchedAt: now.addingTimeInterval(-60), balance: BalanceSheet(balances: [AccountBalance(currency: "USD", total: 20)]), xSubscription: info)
        let grok = UsageSnapshot(planName: "Premium", account: "demo@example.com", windows: [
            UsageWindow(title: weekly, usedPercent: 42.5, resetsAt: now.addingTimeInterval(604_800), windowSeconds: 604_800),
        ], fetchedAt: now, balance: BalanceSheet(balances: [AccountBalance(currency: "USD", total: 12.34)]), xSubscription: info)
        let fixture = url.appendingPathComponent("shared-cache.json")
        let cache = SnapshotCache(fileURL: fixture)
        cache.store(cursor, for: .cursor)
        cache.store(grok, for: .grok)
        guard let restoredCursor = SnapshotCache(fileURL: fixture).snapshot(for: .cursor),
              let restoredGrok = SnapshotCache(fileURL: fixture).snapshot(for: .grok) else { return }
        let shared = UsageStore.preview(enabled: [.cursor, .grok], states: [.cursor: .loaded(restoredCursor), .grok: .loaded(restoredGrok)])
        shared.meterMode = .used
        shared.experience.hiddenWindows = [:]
        shared.experience.cardWindows = [:]
        let cloud = shared.cloudReadings(now: now)
        guard let encoded = try? JSONEncoder().encode(cloud),
              let decoded = try? JSONDecoder().decode(CloudReadings.self, from: encoded) else { return }
        try? encoded.write(to: url.appendingPathComponent("shared-sync.json"))
        let phone = MergedReadings([decoded])
        let summary: [String: Any] = [
            "macProviders": shared.displayProviders(shared.enabled).map(\.rawValue),
            "macName": shared.displayName(for: .grok),
            "macPercent": shared.headlinePercent(for: .grok) as Any,
            "macBalance": shared.displayPhase(for: .grok)?.snapshot?.balance?.balances.first?.total as Any,
            "phoneProviders": phone.items.map { $0.provider.rawValue },
            "oldCursorSelectionResolves": phone.item(for: .cursor)?.provider == .grok,
        ]
        if let json = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
            try? json.write(to: url.appendingPathComponent("verification.json"))
        }
        render(VStack(alignment: .leading, spacing: 14) {
            Text("独立验证样本 · 合并后只显示一份共享额度").font(.system(size: 12)).foregroundStyle(.white)
            ProviderCallout(store: shared, id: .grok, detail: true)
        }.padding(20).environment(\.colorScheme, .dark), to: url, name: "xsubscription-shared", backing: Color(hex: "303840"))
        // The panel's card opened: the API balance is a row under the arrow.
        shared.experience.expandedCards = [ProviderID.grok.rawValue]
        render(
            ProviderCardView(store: shared, id: .grok)
                .frame(width: 340)
                .padding(12)
                .background(Color(white: 0.06))
                .environment(\.colorScheme, .dark),
            to: url, name: "xsubscription-panel-expanded", backing: Color(white: 0.06))
        shared.experience.expandedCards = []
        var oldCursor = cursor
        oldCursor.xSubscription = nil
        oldCursor.planName = "Pro Plus"
        oldCursor.balance = nil
        oldCursor.windows = [UsageWindow(title: "月度套餐", usedPercent: 18, resetsAt: now.addingTimeInterval(2_592_000), windowSeconds: 2_592_000)]
        var oldGrok = grok
        oldGrok.xSubscription = nil
        oldGrok.planName = "SuperGrok"
        oldGrok.balance = nil
        oldGrok.windows[0].title = "每周额度"
        let legacy = UsageStore.preview(enabled: [.cursor, .grok], states: [.cursor: .loaded(oldCursor), .grok: .loaded(oldGrok)])
        legacy.meterMode = .used
        legacy.experience.hiddenWindows = [:]
        render(HStack(alignment: .top, spacing: 14) {
            ProviderCallout(store: legacy, id: .cursor)
            ProviderCallout(store: legacy, id: .grok)
        }.padding(20).environment(\.colorScheme, .dark), to: url, name: "xsubscription-legacy", backing: Color(hex: "303840"))
        var unknown = grok
        unknown.windows = [UsageWindow(title: "未提供的用量", usedPercent: nil), UsageWindow(title: "明确返回的零用量", usedPercent: 0)]
        let missing = UsageStore.preview(enabled: [.grok], states: [.grok: .loaded(unknown)])
        missing.meterMode = .used
        render(ProviderCallout(store: missing, id: .grok).padding(20).environment(\.colorScheme, .dark), to: url, name: "xsubscription-unknown-zero", backing: Color(hex: "303840"))
    }

    /// The exact dock card, with a private cache fixture: unknown and zero
    /// survive serialization separately without changing any account data.
    static func missingUsagePreview(directory: String) {
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        catch { print("Could not create display preview directory"); return }
        L10n.override = .zhHans
        let file = url.appendingPathComponent("display-fixture.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            let sample = UsageSnapshot(planName: "显示验证样本", windows: [
                UsageWindow(title: "未提供的用量", usedPercent: nil),
                UsageWindow(title: "明确返回的零用量", usedPercent: 0),
            ])
            SnapshotCache(fileURL: file).store(sample, for: .cursor)
        }
        guard let cached = SnapshotCache(fileURL: file).snapshot(for: .cursor) else {
            print("Could not restore display preview fixture"); return
        }
        let store = UsageStore.preview(enabled: [.cursor], states: [.cursor: .loaded(cached)])
        store.meterMode = .used
        store.experience.cardWindows = [:]
        store.experience.hiddenWindows = [:]
        render(VStack(alignment: .leading, spacing: 12) {
            Text("独立验证样本，不是真实账号数据").font(.system(size: 12)).foregroundStyle(.white)
            ProviderCallout(store: store, id: .cursor)
        }.padding(20).environment(\.colorScheme, .dark),
               to: url, name: "sidebar-missing-and-zero", backing: Color(hex: "303840"))
    }

    static func run(directory: String) {
        let base = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        // The menu panel as it opens, in both languages. It is dark whatever
        // the system appearance, so there is no second pass for dark mode.
        for language in [L10n.Language.en, .zhHans] {
            L10n.override = language
            write(
                MenuPanelView(store: makeStore(selected: nil), scrollable: false),
                to: base,
                name: "panel-\(language == .en ? "en" : "zh")",
                dark: true)
            // Compact density: one line a window, so it has to come out
            // visibly shorter than the regular panel.
            let compact = makeStore(selected: nil)
            compact.experience.panelDensity = .compact
            write(
                MenuPanelView(store: compact, scrollable: false),
                to: base,
                name: "panel-compact-\(language == .en ? "en" : "zh")",
                dark: true)
        }
        L10n.override = ConfigStore.shared.language

        // The usage ramp itself. The handle sheet above samples 0/15/25/50/
        // 75/90/100, which steps straight over the slope — this walks it.
        L10n.override = .zhHans
        let rampSheet = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                ForEach(Array(stride(from: 30.0, through: 100.0, by: 2.5)), id: \.self) { used in
                    Rectangle()
                        .fill(Color(hex: UsageRamp.hex(used: used)))
                        .frame(width: 16, height: 46)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            HStack(spacing: 0) {
                ForEach([30, 40, 50, 60, 70, 80, 90, 100], id: \.self) { used in
                    VStack(spacing: 3) {
                        Circle()
                            .fill(Color(hex: UsageRamp.hex(used: Double(used))))
                            .frame(width: 26, height: 26)
                        Text("\(used)%")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.7))
                        Text(UsageRamp.hex(used: Double(used)))
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                    .frame(width: 71)
                }
            }
            Text("用量色标 · 50% 以下与 90% 以上是平的 · 亮度全程递减")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(16)
        render(rampSheet, to: base, name: "usage-ramp", backing: Color(hex: "000000"))

        // Notch strip: the collapsed island on a notched Mac. Rendered against
        // a fake notch, since the CI runner has no display at all.
        L10n.override = .zhHans
        let notchStore = makeStore(selected: nil)
        let notch = IslandCoordinator.NotchMetrics(notchWidth: 190, height: 38)
        let stripSheet = VStack(alignment: .leading, spacing: 10) {
            NotchStrip(store: notchStore, metrics: notch)
            Text("刘海条 · 数字在外侧、logo 贴着刘海，两边镜像")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(16)
        render(stripSheet, to: base, name: "island-notch", backing: Color(hex: "3A3A3C"))

        // Edge dock: the strip and one callout, on a dark ground since both
        // are always dark regardless of appearance.
        L10n.override = .zhHans
        let store = makeStore(selected: nil)
        let dockSheet = HStack(alignment: .top, spacing: 12) {
            ProviderCallout(store: store, id: .claude)
            VStack(spacing: Design.space3) {
                ForEach(store.enabled) { id in
                    ProviderRing(
                        id: id,
                        percent: store.headlinePercent(for: id, on: .dock),
                        mode: store.meterMode,
                        // As the dock draws them: no figure, the pick marked
                        // by the dot under its ring.
                        showsLabel: false,
                        selected: id == .claude,
                        selectionDot: true)
                }
            }
            .padding(.vertical, Design.space4)
            .frame(width: 74)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: Design.radiusPanel + 6,
                    bottomLeadingRadius: Design.radiusPanel + 6,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 0,
                    style: .continuous)
                    .fill(Color.black))
        }
        .padding(20)
        .environment(\.colorScheme, .dark)
        render(dockSheet, to: base, name: "edge-dock", backing: Color(hex: "3A4A5A"))

        // The collapsed handle across levels — this is what sits at the screen
        // edge most of the time, so its scale has to be readable on its own.
        let handleSheet = HStack(spacing: 22) {
            ForEach([0.0, 15.0, 25.0, 50.0, 75.0, 90.0, 100.0], id: \.self) { used in
                VStack(spacing: 6) {
                    DockHandle(
                        fraction: CGFloat(MeterMode.remaining.shownPercent(fromUsed: used) / 100),
                        tint: Color(hex: UsageRamp.hex(used: used)),
                        onLeft: false)
                        // The dock draws this black itself; the handle no
                        // longer carries its own, so the sheet supplies it.
                        .background(EdgeDockView.dockShape(onLeft: false).fill(Color.black))
                    Text("用\(Int(used))%")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(24)
        render(handleSheet, to: base, name: "dock-handle", backing: Color(hex: "3A4A5A"))

        // Desktop widget at each density.
        for density in WidgetDensity.allCases {
            let sample = makeStore(selected: nil)
            let card = DesktopWidgetView(store: sample, density: density, providers: sample.enabled)
                .padding(24)
            render(card, to: base, name: "widget-\(density.rawValue)",
                   backing: Color(hex: "2E3B4E"))
        }
        L10n.override = ConfigStore.shared.language

        writeMenuBarIcons(to: base)
        FileHandle.standardOutput.write(Data("Wrote snapshots to \(base.path)\n".utf8))
    }

    /// `QuotaBar --projects-preview [dir]`: the Projects pane over this Mac's
    /// real logs of the last 90 days, off-screen, in both languages. Reads the
    /// logs; writes only the PNGs.
    static func projectsPreview(directory: String) {
        let base = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let now = Date()
        let cutoff = Calendar.current.date(byAdding: .day, value: -90, to: now) ?? now
        let scan = CostEstimator.archiveScan(since: cutoff, now: now)
        var archive = ProjectArchive()
        archive.merge(scan.projects, infos: scan.projectRefs, scannedAt: now, full: true)
        let store = makeStore(selected: nil)
        store.projectArchive = archive
        for language in [L10n.Language.zhHans, .en] {
            L10n.override = language
            let suffix = language == .en ? "en" : "zh"
            write(SettingsView(store: store, scrollable: false, section: .projects), to: base, name: "settings-projects-\(suffix)")
        }
        L10n.override = ConfigStore.shared.language
        FileHandle.standardOutput.write(Data("Wrote the projects pane to \(base.path)\n".utf8))
    }

    /// Website artwork drawn from the native views and synthetic accounts.
    /// Hosting captures preserve AppKit controls that ImageRenderer omits.
    static func websitePreview(directory: String) async {
        // Resolve native text/control colours before the view hierarchy is
        // constructed. This affects only the isolated capture process.
        NSApp.appearance = NSAppearance(named: .aqua)
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let current = Date()
        func sampleStore() -> UsageStore {
            var fresh = sampleStates().compactMapValues(\.snapshot)
            for id in fresh.keys {
                fresh[id]?.fetchedAt = current
                for index in fresh[id]!.windows.indices {
                    let seconds = id == .codex ? 5 * 86_400 + 16 * 3600 : 2 * 3600 + 41 * 60
                    fresh[id]?.windows[index].resetsAt = current.addingTimeInterval(Double(seconds))
                }
            }
            let store = UsageStore.preview(
                enabled: [.codex, .claude, .cursor, .zai], states: fresh.mapValues { .loaded($0) })
            store.experience.hiddenWindows = [:]
            store.experience.cardWindows = [:]
            return store
        }
        let visible = CommandLine.arguments.contains("--website-visible")
        let requestedLanguage = L10n.override ?? .en
        for (language, suffix) in [(L10n.Language.en, "en"), (.zhHans, "zh")] where !visible || language == requestedLanguage {
            L10n.override = language
            let store = sampleStore()
            let content = SettingsView(store: store, scrollable: true, section: .providers)
                .foregroundStyle(Color.black)
                .environment(\.colorScheme, .light)
                .environment(\.controlActiveState, .key)
            await nativeCapture(content, to: base, name: "settings-\(suffix)", size: NSSize(width: 840, height: 700), dark: false)
        }
        if visible { return }
        L10n.override = .zhHans
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let store = sampleStore()
        store.meterMode = .used
        let notch = IslandCoordinator.NotchMetrics(notchWidth: 200, height: 38)
        let strip = NotchStrip(store: store, metrics: notch, slots: 2)
            .frame(width: notch.totalWidth(slots: 2), height: notch.height)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        await nativeCapture(strip, to: base, name: "notch", size: NSSize(width: notch.totalWidth(slots: 2), height: notch.height))
        L10n.override = ConfigStore.shared.language
        FileHandle.standardOutput.write(Data("Wrote native website artwork to \(base.path)\n".utf8))
    }

    private final class WebsiteCaptureWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }

        static func answerActive() {
            let always: @convention(block) (AnyObject) -> Bool = { _ in true }
            for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "_hasKeyAppearance", "_hasMainAppearance"] {
                let selector = NSSelectorFromString(name)
                guard class_getInstanceMethod(NSWindow.self, selector) != nil else { continue }
                class_addMethod(Self.self, selector, imp_implementationWithBlock(always), "B@:")
            }
        }
    }

    private static var websiteLiveWindow: NSWindow?

    private static func nativeCapture(
        _ view: some View, to directory: URL, name: String, size: NSSize, dark: Bool = true) async
    {
        WebsiteCaptureWindow.answerActive()
        let window = WebsiteCaptureWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = .black
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.appearance = window.appearance
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        if CommandLine.arguments.contains("--website-visible") {
            websiteLiveWindow = window
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let left = NSScreen.screens.map(\.frame.minX).min() ?? 0
        window.setFrameOrigin(NSPoint(x: left - size.width - 4000, y: 0))
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        window.appearance?.performAsCurrentDrawingAppearance {
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try? png.write(to: directory.appendingPathComponent("\(name).png"))
                }
            }
        }
        window.orderOut(nil)
        window.close()
    }

    private static func write(
        _ view: some View,
        to directory: URL,
        name: String,
        dark: Bool = false)
    {
        guard !dark else {
            // Adaptive colours resolve against the drawing appearance, which
            // ImageRenderer does not inherit from the SwiftUI environment.
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                render(
                    view.environment(\.colorScheme, .dark),
                    to: directory,
                    name: name,
                    backing: Color(hex: "1E1E1E"))
            }
            return
        }
        render(view, to: directory, name: name, backing: Color(hex: "ECECEC"))
    }

    private static func render(
        _ view: some View,
        to directory: URL,
        name: String,
        backing: Color)
    {
        // The panel normally sits on the menu-bar window's material. The
        // backing is passed in rather than read from `.windowBackgroundColor`,
        // which resolves outside the dark drawing scope and comes out light.
        let framed = view
            .frame(alignment: .top)
            .background(backing)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else {
            FileHandle.standardError.write(Data("Failed to render \(name)\n".utf8))
            return
        }
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }

    private static func writeMenuBarIcons(to directory: URL) {
        // 34% used — so "remaining" reads 66% and the two modes are obviously
        // different at a glance.
        for style in MenuBarStyle.allCases {
            for mode in MeterMode.allCases {
                let image = MenuBarIcon.render(percent: 34, style: style, mode: mode)
                guard let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let png = bitmap.representation(using: .png, properties: [:])
                else { continue }
                try? png.write(to: directory
                    .appendingPathComponent("menubar-\(style.rawValue)-\(mode.rawValue).png"))
            }
            // At 3x for the website's menu-bar replica, with the same readings
            // its island shows (Claude: 5-hour 18%, week 58%). Drawn from the
            // glyph's own vector closure, so it is sharp rather than upscaled.
            let glyph = MenuBarIcon.render(reading: MeterReading(short: 18, long: 58), style: style, mode: .remaining)
            let scale: CGFloat = 3
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(glyph.size.width * scale), pixelsHigh: Int(glyph.size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            rep.size = glyph.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            glyph.draw(in: NSRect(origin: .zero, size: glyph.size))
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent("glyph-\(style.rawValue)@3x.png"))
        }
    }
}
