import SwiftUI
import QuotaCore

/// One provider as a ring with its mark in the middle and, where the surface
/// asks for it, the figure below or a selection dot.
///
/// The ring carries the reading and the alert colour at once; the logo says
/// which provider without a label, which is what makes a narrow vertical strip
/// possible at all.
struct ProviderRing: View {
    let id: ProviderID
    /// Used percentage: the colour is judged on it, whichever way it is shown.
    let percent: Double?
    /// Used or remaining, for the arc and the figure — as the menu-bar glyph,
    /// the handle and the bars beside the ring read.
    let mode: MeterMode
    static let defaultDiameter: CGFloat = 46
    var diameter: CGFloat = Self.defaultDiameter
    var showsLabel: Bool = true
    /// Marks the provider the menu-bar glyph is reporting. Picking one is a
    /// single click in the dock; opening the panel is a double click, so
    /// choosing what the icon means does not also throw a window at you.
    var selected: Bool = false
    /// The pointer is over this ring. Only the disc reacts, and only by
    /// scaling, so the strip's height — which the dock derives from
    /// `cellHeight` — is untouched.
    var hovered: Bool = false
    /// Reserve a row under the disc for the selection dot. The row is always
    /// there, so picking a provider never shifts its neighbours; only the
    /// selected ring's dot is drawn.
    var selectionDot: Bool = false

    /// The dot: 5pt, like the Dock's running-app mark, in the live green —
    /// under the ring rather than beside it, the owner's call once the
    /// figures went: the callout has the numbers, the strip needs only the
    /// pick.
    static let markSize: CGFloat = 5
    static let markSpacing: CGFloat = 5
    static let markColor = Color(hex: "3DD68C")

    /// Disc plus the dot row, when reserved.
    static func cellHeight(diameter: CGFloat = defaultDiameter, selectionDot: Bool) -> CGFloat {
        selectionDot ? diameter + markSpacing + markSize : diameter
    }

    /// Only hover lifts the disc. Selection is marked by the strip — a short
    /// bar against the docked edge — not by the ring itself; a halo round the
    /// disc was tried and read as a second, decorative ring.
    private var discScale: CGFloat {
        hovered ? 1.14 : 1
    }

    private static let lift = Animation.spring(response: 0.26, dampingFraction: 0.72)

    /// Green until the warning band, then the alert colour. A provider with no
    /// reading yet gets the neutral track only.
    private var tint: Color {
        // No reading is not 0% used — 0 is the brightest green on the ramp.
        guard let percent else { return .secondary }
        return Color(hex: UsageRamp.hex(used: percent))
    }

    var body: some View {
        VStack(spacing: Self.markSpacing) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(selected ? 0.14 : 0.08))
                Circle()
                    .stroke(Color.white.opacity(0.14), lineWidth: 3)
                if let percent {
                    Circle()
                        .trim(from: 0, to: max(0.012, min(mode.shownPercent(fromUsed: percent), 100) / 100))
                        .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                // Always-dark surface: force the mark light rather than
                // leaving it to resolve against the system appearance.
                // The drawn mark at 0.64 of the disc, measured on what is drawn
                // rather than on the image's box: the owner found the marks small
                // at 0.42, 0.5 and 0.58, and Qoder's, which leaves a quarter of
                // its box empty, smaller than the rest at every one of them. The
                // ring is 3pt on the disc's edge, so the mark still clears it.
                ProviderGlyph(id: id, size: diameter * 0.64, tint: .white, fitsDrawing: true)
            }
            .frame(width: diameter, height: diameter)
            .scaleEffect(discScale)
            .animation(Self.lift, value: hovered)

            if selectionDot {
                Circle()
                    .fill(selected ? Self.markColor : Color.clear)
                    .frame(width: Self.markSize, height: Self.markSize)
                    .animation(.easeOut(duration: 0.18), value: selected)
            }

            if showsLabel {
                // Small and grey: the figure is a caption to the ring, not
                // a second reading of it. At 12pt bold white it competed
                // with the marks; selection lifts it a step, not to white.
                Text(percent.map { QuotaFormat.percent(mode.shownPercent(fromUsed: $0)) } ?? "—")
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(selected ? 0.85 : 0.55))
            }
        }
        .accessibilityLabel(percent.map {
            "\(id.displayName) \(QuotaFormat.percent(mode.shownPercent(fromUsed: $0)))"
        } ?? id.displayName)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// The bubble that appears beside a ring, with one row per quota window.
struct ProviderCallout: View {
    @ObservedObject var store: UsageStore
    let id: ProviderID
    /// The full card: wider, with the trend, the reset credits, when it was
    /// fetched, and the pin row. The summary is what hover shows.
    var detail: Bool = false

    /// Front: the quota windows. Back: what this provider actually consumed,
    /// from the local session logs where there are any. Flipped by the
    /// header button, with the card turning over on its vertical axis.
    @State private var flipped: Bool
    /// The refresh button becomes a spinner until the store's next tick —
    /// the sign the owner asked for that the press did something — or for
    /// four seconds, whichever comes first.
    @State private var refreshing = false
    /// How many days the back face covers: 7, 14 or 30, picked at its foot.
    @State private var range = 14

    /// `flipped`: shown from its usage face, for the previews — hover has
    /// no way to press the header's button.
    init(store: UsageStore, id: ProviderID, detail: Bool = false, flipped: Bool = false) {
        self.store = store
        self.id = id
        self.detail = detail
        _flipped = State(initialValue: flipped)
    }

    private var phase: ProviderPhase? { store.displayPhase(for: id) }
    private var status: ServiceStatus? { store.serviceStatus[id] }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.space3) {
            header
            // Both faces are laid out, so the card is as tall as the taller
            // one and the turn never resizes the panel under the pointer.
            // The back asks for no more than its bars' shortest, and takes
            // what the front leaves: asking for its full chart, it held a
            // two-window card open a row past its last window.
            ZStack(alignment: .topLeading) {
                content
                    .opacity(flipped ? 0 : 1)
                    .rotation3DEffect(.degrees(flipped ? 180 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                usageFace
                    .opacity(flipped ? 1 : 0)
                    .rotation3DEffect(.degrees(flipped ? 0 : -180), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            }
        }
        .padding(Design.space3)
        .frame(width: detail ? EdgeDockCoordinator.detailWidth : EdgeDockCoordinator.calloutWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Design.radiusCard + 2, style: .continuous)
                .fill(Color.black))
        .environment(\.colorScheme, .dark)
    }

    // MARK: Header

    /// Name and plan, the way codex-island heads its panel — "Codex PRO" —
    /// with the account and the status page's reading under it, and two
    /// small buttons: refresh this one provider, and turn the card over.
    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Design.space2) {
                ProviderGlyph(id: id, size: 15, tint: .white)
                Text(store.displayName(for: id))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .layoutPriority(1)
                // One line always: "ALLEGRO · 国际版" where it fits, the
                // plan alone where it does not.
                if !planChips.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        ForEach(planChips, id: \.self) { plan in
                            Text(plan)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .tracking(0.6)
                                .foregroundStyle(.white.opacity(0.78))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    .help(phase?.snapshot?.chipLabel ?? "")
                }
                Spacer(minLength: Design.space2)
                if let snapshot = phase?.snapshot {
                    CreditExpiryBadge(snapshot: snapshot, compact: true)
                }
                if refreshing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 22, height: 22)
                        .onChange(of: store.tick) { _, _ in refreshing = false }
                        .task {
                            try? await Task.sleep(for: .seconds(4))
                            refreshing = false
                        }
                } else {
                    CalloutButton(symbol: "arrow.clockwise", help: L10n.t("Refresh \(store.displayName(for: id))", "刷新 \(store.displayName(for: id))")) {
                        refreshing = true
                        store.refresh(id)
                    }
                }
                // Only where there is something behind: a provider without
                // local logs has nothing to show but its readings, and a
                // chart of twenty-four identical bars said so at length.
                if costSource != nil {
                    CalloutButton(
                        symbol: flipped ? "list.bullet" : "chart.bar.xaxis",
                        help: flipped ? L10n.t("Show quota", "显示额度") : L10n.t("Show usage", "显示用量"))
                    {
                        if !flipped { store.wantLedger() }
                        withAnimation(.easeInOut(duration: 0.45)) { flipped.toggle() }
                    }
                }
            }
            let account = phase?.snapshot?.account.flatMap { $0.isEmpty ? nil : $0 }
            let stale = phase?.staleReading
            if account != nil || status != nil || stale != nil {
                HStack(spacing: Design.space2) {
                    if let account {
                        // A Claude reading from the Claude app or a browser
                        // says so: it can be another account than the default.
                        // The source stays whole and the address gives way,
                        // or one string truncated in the middle eats the dot.
                        let source = id == .claude ? phase?.snapshot?.sourceLabel : nil
                        HStack(spacing: 0) {
                            Text(account)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let source {
                                Text(" · \(source)")
                                    .lineLimit(1)
                                    .fixedSize()
                                    .layoutPriority(1)
                            }
                        }
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.40))
                    }
                    Spacer(minLength: 0)
                    if let status {
                        ServiceStatusBadge(status: status, size: 10, ink: .white.opacity(0.55))
                    }
                    // Next to the page's reading: the service may be fine
                    // while this provider's own reading is hours old.
                    if let stale {
                        NotUpdatingBadge(id: id, reason: stale.reason, fetchedAt: stale.snapshot.fetchedAt)
                    }
                }
            }
        }
    }

    // MARK: Front: quota

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading, nil:
            Text(L10n.t("Loading…", "加载中…"))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
        case let .failed(message):
            VStack(alignment: .leading, spacing: Design.space2) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Color(hex: "FF9F0A"))
                    .fixedSize(horizontal: false, vertical: true)
                recovery
            }
        case let .notice(message):
            VStack(alignment: .leading, spacing: Design.space2) {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                recovery
            }
        case let .redirected(_, message):
            Label(message, systemImage: "arrow.turn.down.right")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
        case let .loaded(snapshot), let .stale(snapshot, _):
            VStack(alignment: .leading, spacing: Design.space3) {
                if let reason = phase?.errorMessage {
                    StaleReadingNote(reason: reason, fetchedAt: snapshot.fetchedAt)
                }
                // A prepaid account draws its balance and spend; the
                // figure-only windows standing for it would be empty bars.
                let represented = snapshot.balance?.representedWindowIDs ?? []
                let windows = snapshot.windows.filter { !represented.contains($0.id) }
                if let sheet = snapshot.balance {
                    BalanceSheetView(store: store, id: id, sheet: sheet, compact: true, expanded: detail)
                } else if windows.isEmpty {
                    Text(L10n.t("No quota windows reported.", "服务商未返回额度窗口。"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                ForEach(windows) { window in
                    row(window)
                }
                if detail {
                    detailExtras(snapshot)
                }
            }
        }
    }

    /// What a reading that cannot be had still offers. The account bar and
    /// the rest of the detail hang on a reading, so an error that told people
    /// to press the keychain button showed no button, and a Claude sign-in
    /// that failed left no way back to the other. Pressables, because this
    /// card is never key.
    @ViewBuilder
    private var recovery: some View {
        let keychain = store.needsKeychainAuthorization(id)
        let signIn = id == .claude && store.claudeCardRepair == .signIn
        if keychain || signIn {
            HStack(spacing: Design.space2) {
                if keychain {
                    AllowKeychainButton(store: store, id: id)
                }
                if signIn {
                    CapsuleButton(title: L10n.t("Sign in", "登录")) {
                        store.repairClaudeSignIn(store.claudeCardService)
                    }
                }
            }
        }
        if id == .claude {
            ClaudeAccountBar(store: store, signIns: store.claudeSignIns)
        }
    }

    // MARK: Detail

    @ViewBuilder
    private func detailExtras(_ snapshot: UsageSnapshot) -> some View {
        let history = store.history[id] ?? []
        if history.count > 1 {
            SparklineView(values: history, accent: Color(hex: id.accentHex))
        }
        if let credits = snapshot.resetCredits, credits.isShown {
            ResetCreditsRow(store: store, credits: credits, accent: Color(hex: id.accentHex))
            ResetCreditDeadlines(store: store, provider: id, credits: credits, accent: Color(hex: id.accentHex))
        }
        // Which account the card reads — its own provider's accounts only —
        // and the others beside it, as under the panel card's arrow.
        if id == .claude { ClaudeAccountBar(store: store, signIns: store.claudeSignIns) }
        if id == .codex { CodexAccountBar(store: store, accounts: store.codexAccounts) }
        if id == .codex {
            CodexAccountsSection(store: store, accounts: store.codexAccounts, compact: true)
        }
        if id == .claude {
            ClaudeSignInsSection(store: store, signIns: store.claudeSignIns, compact: true)
        }
        KeyAccountsSection(store: store, keys: store.keyAccounts, id: id, compact: true)
        Text(L10n.t(
            "Updated \(QuotaFormat.age(of: snapshot.fetchedAt))",
            "更新于 \(QuotaFormat.age(of: snapshot.fetchedAt))"))
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.4))
        pinRow
    }

    /// Where this provider is shown on its own. Each chip is a toggle; the
    /// menu-bar one is the glyph's selection, the others are the surface's
    /// pin, and a pinned surface shows this provider and nothing else.
    private var pinRow: some View {
        VStack(alignment: .leading, spacing: Design.space1 + 2) {
            Text(L10n.t("PIN TO", "钉到"))
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.55))
            HStack(spacing: Design.space1 + 2) {
                pinChip(L10n.t("Menu bar", "菜单栏"), on: store.selected.map(store.displayProvider) == id) {
                    store.selected = store.selected.map(store.displayProvider) == id ? nil : id
                }
                pinChip(L10n.t("Island", "刘海岛"), on: store.islandPin.map(store.displayProvider) == id) {
                    store.setIslandPin(store.islandPin.map(store.displayProvider) == id ? nil : id)
                }
                pinChip(L10n.t("Dock", "停靠条"), on: store.dockPin.map(store.displayProvider) == id) {
                    store.setDockPin(store.dockPin.map(store.displayProvider) == id ? nil : id)
                }
                pinChip(L10n.t("Desktop card", "桌面卡片"), on: store.isPinnedToDesktop(id)) {
                    if store.isPinnedToDesktop(id) {
                        store.setWidgetPin(nil, unpinning: id)
                    } else {
                        store.setWidgetPin(id)
                    }
                }
            }
        }
    }

    private func pinChip(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        // Typed apart from the chain, which older Swift could not type-check
        // in time with the choices inline.
        let weight: Font.Weight = on ? .semibold : .medium
        let ink: Color = on ? .black : .white.opacity(0.7)
        let fill: Color = .white.opacity(on ? 0.92 : 0.08)
        return Text(label)
            .font(.system(size: 10, weight: weight))
            .foregroundStyle(ink)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(fill))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .animation(.easeOut(duration: 0.15), value: on)
    }

    private func row(_ window: UsageWindow) -> some View {
        QuotaRowView(store: store, id: id, window: window, place: .dock)
    }

    /// "Pro_plus" → "PRO PLUS", "pro" → "PRO". Providers spell their tiers
    /// every way; the chip spells them one way. The edition rides along.
    private var planChips: [String] {
        (phase?.snapshot?.chipLabels ?? []).map { $0.replacingOccurrences(of: "_", with: " ").uppercased() }
    }

    // MARK: Back: usage

    private func usageFigure(_ label: String, _ value: String, _ cost: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
            Text(cost)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.4))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The CLI whose local logs this provider's traffic lands in, if any.
    private var costSource: CostSource? {
        switch id {
        case .claude: .claudeCode
        case .codex: .codexCLI
        case .opencodeGo: .openCode
        default: nil
        }
    }

    @ViewBuilder
    private var usageFace: some View {
        if let source = costSource {
            if !store.logsReady || store.ledger.isEmpty {
                Text(!store.logsReady
                    ? L10n.t("Reading local session logs…", "正在读取本地会话日志…")
                    : L10n.t("Nothing logged locally yet.", "本地还没有记录。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                // Today, then the chosen span: its tokens and its estimate.
                // The span is the foot's 7/14/30 switch, and the bars are
                // the same days, so the figures and the chart agree.
                let recent = Array(store.ledger.days(in: .year).suffix(range))
                let today = store.ledger.sum(.today, source: source)
                let span = recent.reduce(into: (tokens: 0, usd: 0.0)) { acc, day in
                    let tokens = day.bySource[source] ?? 0
                    acc.tokens += tokens
                    acc.usd += day.usd * Double(tokens) / Double(max(1, day.tokens))
                }
                VStack(alignment: .leading, spacing: Design.space3) {
                    HStack(alignment: .top, spacing: Design.space3) {
                        usageFigure(L10n.t("Today", "今天"), QuotaFormat.compact(today.tokens), QuotaFormat.usd(today.usd))
                        usageFigure(L10n.t("\(range) days", "\(range) 天"), QuotaFormat.compact(span.tokens), QuotaFormat.usd(span.usd))
                        usageFigure(L10n.t("Per day", "日均"), QuotaFormat.compact(span.tokens / max(1, recent.count)), QuotaFormat.usd(span.usd / Double(max(1, recent.count))))
                    }
                    // On the card's floor, with the bars grown as tall as
                    // the room above allows.
                    DailyBars(days: recent, source: source, accent: Color(hex: source.accentHex)) {
                        HStack(spacing: 2) {
                            ForEach([7, 14, 30], id: \.self) { days in
                                let on = days == range
                                Text("\(days)d")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(on ? 0.95 : 0.45))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(.white.opacity(on ? 0.14 : 0)))
                                    .contentShape(Rectangle())
                                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { range = days } }
                            }
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        } else {
            EmptyView()
        }
    }
}

/// A 22pt glyph button for the card header: dim until hovered, no chrome.
///
/// A tap gesture, not a `Button`: the card and the strip are non-activating
/// panels that are never the key window, and SwiftUI's `Button` never
/// fired there — the pointer highlighted it and the click went nowhere —
/// while the strip's tap gestures always have.
struct CalloutButton: View {
    let symbol: String
    let help: String
    /// When set, the glyph is scaled to fit a square of this side, so marks
    /// of different proportions — a circle, an arrow out of a box, two
    /// sheets — come out the same size and on the same centre line. Left
    /// nil, the glyph is drawn at the text size, as everywhere else.
    var glyphSide: CGFloat? = nil
    var box: CGFloat = 22
    let action: () -> Void
    @State private var hovering = false
    @State private var pressed = false

    init(symbol: String, help: String, glyphSide: CGFloat? = nil, box: CGFloat = 22, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.glyphSide = glyphSide
        self.box = box
        self.action = action
    }

    @ViewBuilder
    private var glyph: some View {
        if let glyphSide {
            let trim = Self.opticalTrim[symbol] ?? (scale: 1, dy: 0)
            Image(systemName: symbol)
                .resizable()
                .fontWeight(.medium)
                .scaledToFit()
                .frame(width: glyphSide, height: glyphSide)
                .scaleEffect(trim.scale)
                .offset(y: trim.dy)
        } else {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
        }
    }

    /// Symbols whose image carries empty room inside its box, measured off
    /// a 2x render: scaled and nudged so the drawn mark matches its
    /// neighbours' height and centre. The box-with-arrow sits 2px short and
    /// 1px low against the circle and the two sheets.
    private static let opticalTrim: [String: (scale: CGFloat, dy: CGFloat)] = [
        "square.and.arrow.up": (scale: 1.08, dy: -0.5),
    ]

    var body: some View {
        glyph
            .foregroundStyle(.white.opacity(hovering ? 0.92 : 0.5))
            .frame(width: box, height: box)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.10 : 0)))
            .scaleEffect(pressed ? 0.88 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture {
                pressed = true
                action()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    pressed = false
                }
            }
            .help(help)
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.12), value: pressed)
    }
}

/// A fortnight of days as bars, sat on the card's floor, with the day
/// under the pointer read out where the caption is. The bars stand as tall
/// as they are given, between a line's worth and their full height.
struct DailyBars<Trailing: View>: View {
    /// What the chart asks for, and the least it can be read at.
    static var shortest: CGFloat { 20 }
    static var tallest: CGFloat { 56 }

    let days: [UsageDay]
    let source: CostSource
    let accent: Color
    /// Sits at the foot's right end: the span switch.
    @ViewBuilder var trailing: Trailing
    @State private var hovered: Int?

    private var peak: Double {
        max(days.map { Double($0.bySource[source] ?? 0) }.max() ?? 1, 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.space2) {
            GeometryReader { chart in
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(days.indices, id: \.self) { index in
                        let tokens = Double(days[index].bySource[source] ?? 0)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(accent.opacity(tokens > 0 ? (hovered == nil || hovered == index ? 0.92 : 0.45) : 0.15))
                            .frame(height: max(3, chart.size.height * CGFloat(tokens / peak)))
                            // The whole column is the day's hover target,
                            // chart top to floor and halfway into the gaps
                            // either side: the bar itself may be three
                            // points tall, and a fixed 60pt reached under a
                            // short chart onto the caption and the switch.
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle().inset(by: -1.5))
                            .onHover { hovered = $0 ? index : (hovered == index ? nil : hovered) }
                            .animation(.easeOut(duration: 0.12), value: hovered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .frame(minHeight: Self.shortest, idealHeight: Self.shortest, maxHeight: Self.tallest)
            HStack(spacing: Design.space2) {
                Text(caption)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(hovered == nil ? 0.4 : 0.7))
                    .lineLimit(1)
                Spacer(minLength: 0)
                trailing
            }
        }
    }

    private var caption: String {
        guard let hovered, days.indices.contains(hovered) else {
            return L10n.t("Last \(days.count) days · tokens incl. cache", "最近 \(days.count) 天 · token 含缓存")
        }
        let day = days[hovered]
        let tokens = day.bySource[source] ?? 0
        let share = Double(tokens) / Double(max(1, day.tokens))
        let date = DateFormatter.localizedString(from: day.day, dateStyle: .short, timeStyle: .none)
        return "\(date) · \(QuotaFormat.compact(tokens)) · \(QuotaFormat.usd(day.usd * share))"
    }
}
