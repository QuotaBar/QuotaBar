import AppKit
import SwiftUI
import QuotaCore

// MARK: - The provider card, shared by the menu panel and the share image

/// One provider as the menu panel shows it, after openusage's card: name,
/// plan and status on top; the one or two windows that matter always
/// visible; everything else — other windows, early resets, the 30-day trend,
/// spend with its model breakdown, links — behind a caret that remembers
/// whether it was open.
struct ProviderCardView: View {
    @ObservedObject var store: UsageStore
    let id: ProviderID
    /// The static version rendered into a PNG: no hover, no caret, no buttons.
    /// It copies the card as it stands — folded, just the card; opened, all
    /// that is under the caret too.
    var forExport = false

    @State private var refreshing = false

    private var phase: ProviderPhase? { store.displayPhase(for: id) }
    private var snapshot: UsageSnapshot? { phase?.snapshot }
    private var expanded: Bool { store.isCardExpanded(id) }
    private var compact: Bool { store.experience.panelDensity == .compact }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            header
            content
        }
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.vertical, compact ? 6 : 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(forExport ? 0.06 : 0.05)))
        .contextMenu { if !forExport { contextItems } }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                ProviderGlyph(id: id, size: compact ? 13 : 16, tint: .white)
                Text(store.displayName(for: id))
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .help(compact ? compactHeaderHelp : "")
                // One line always: plan and edition where they fit, the
                // plan alone where they do not.
                // Compact keeps the header to the name and its controls:
                // the plan and the account are a hover or a caret away.
                if !compact, !planChips.isEmpty {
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
                    // Where the reading came from, for providers with
                    // more than one way in.
                    .help(snapshot?.sourceLabel.map { source in
                        [source, snapshot?.editionLabel].compactMap { $0 }.joined(separator: " · ")
                    } ?? "")
                }
                Spacer(minLength: 6)
                // What runs out under the arrow shows with the card folded.
                if !forExport, let snapshot {
                    CreditExpiryBadge(snapshot: snapshot) {
                        guard !expanded else { return }
                        withAnimation(Motion.animation(Motion.spring)) { store.toggleCardExpanded(id) }
                    }
                }
                if let status = store.serviceStatus[id] {
                    if status.level.isHealthy {
                        Circle()
                            .fill(Color(hex: status.level.colorHex))
                            .frame(width: 6, height: 6)
                            .help(status.sourceNote)
                    } else {
                        ServiceStatusBadge(status: status, size: 10, ink: .white.opacity(0.65))
                    }
                }
                // Beside the service status: the page may say all is well
                // while this reading is hours old.
                if !forExport, let stale = phase?.staleReading {
                    NotUpdatingBadge(id: id, reason: stale.reason, fetchedAt: stale.snapshot.fetchedAt)
                }
                if !forExport {
                    if refreshing || store.isLoading(id) {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: compact ? 18 : 22, height: compact ? 18 : 22)
                            .onChange(of: store.tick) { _, _ in refreshing = false }
                            .task {
                                try? await Task.sleep(for: .seconds(4))
                                refreshing = false
                            }
                    } else {
                        CalloutButton(symbol: "arrow.clockwise", help: L10n.t("Refresh \(store.displayName(for: id))", "刷新 \(store.displayName(for: id))")) {
                            refreshing = true
                            CLIRenewal.retryOnRequest()
                            store.refresh(id)
                        }
                    }
                }
            }
            if !compact || forExport, let account = snapshot?.account, !account.isEmpty, !store.isPrivacyMasked {
                if forExport && store.experience.shareMasksAccount {
                    AccountMosaic()
                } else if id == .claude, !forExport {
                    ClaudeAccountPicker(store: store, signIns: store.claudeSignIns, account: account, source: snapshot?.sourceLabel)
                } else if id == .codex, !forExport {
                    CodexAccountPicker(store: store, accounts: store.codexAccounts, account: account)
                } else {
                    Text(account)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.4))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    /// What compact leaves off the header, on hover over the name.
    private var compactHeaderHelp: String {
        var parts = planChips
        if let account = snapshot?.account, !account.isEmpty, !store.isPrivacyMasked { parts.append(account) }
        return parts.joined(separator: " · ")
    }

    private var planChips: [String] {
        (snapshot?.chipLabels ?? []).map { $0.replacingOccurrences(of: "_", with: " ").uppercased() }
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading, nil:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.t("Loading…", "加载中…"))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
            }
        case let .failed(message):
            failure(message)
            // The account arrow sits on a reading's address, and a failure
            // has none: without this, one sign-in that cannot be read is the
            // end of the card, with the others out of reach.
            if id == .claude, !forExport {
                ClaudeSignInRecovery(store: store, signIns: store.claudeSignIns)
            }
        case let .notice(message):
            Label(message, systemImage: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            if id == .claude, !forExport {
                ClaudeSignInRecovery(store: store, signIns: store.claudeSignIns)
            }
        case let .redirected(_, message):
            Label(message, systemImage: "arrow.turn.down.right")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
        case let .loaded(snapshot), let .stale(snapshot, _):
            VStack(alignment: .leading, spacing: compact ? 4 : 9) {
                if let error = phase?.errorMessage {
                    StaleReadingNote(reason: error, fetchedAt: snapshot.fetchedAt)
                }
                if let sheet = snapshot.balance {
                    BalanceSheetView(store: store, id: id, sheet: sheet, compact: compact, expanded: expanded, forExport: forExport)
                } else if snapshot.windows.isEmpty {
                    Text(L10n.t("No quota windows reported.", "服务商未返回额度窗口。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                }
                ForEach(primary(snapshot)) { window in
                    QuotaRowView(store: store, id: id, window: window, compact: compact, allowsPick: !forExport)
                }
                if hasMore(snapshot) && !forExport {
                    caret
                }
                if expanded {
                    more(snapshot)
                        .transition(.detailReveal)
                }
            }
        }
    }

    /// What the card shows before it is expanded; see `upFrontWindows`.
    private func primary(_ snapshot: UsageSnapshot) -> [UsageWindow] {
        drawn(snapshot).upFrontWindows(
            for: id, picked: store.pickedHeadlineWindow(for: id),
            shown: store.experience.cardWindows[id.rawValue], known: store.experience.cardWindowsKnown[id.rawValue])
    }

    private func rest(_ snapshot: UsageSnapshot) -> [UsageWindow] {
        let shown = Set(primary(snapshot).map(\.id))
        return drawn(snapshot).windows.filter { !shown.contains($0.id) && $0.credit == nil }
    }

    /// Balances the account holds — credits bought or given — drawn as an
    /// amount and a deadline under the arrow.
    private func credits(_ snapshot: UsageSnapshot) -> [UsageWindow] {
        drawn(snapshot).windows.filter { $0.credit != nil }
    }

    /// The windows the card draws as rows: a balance sheet draws its own
    /// figures, so the figure-only windows it stands for are left out.
    private func drawn(_ snapshot: UsageSnapshot) -> UsageSnapshot {
        guard let represented = snapshot.balance?.representedWindowIDs, !represented.isEmpty else { return snapshot }
        var copy = snapshot
        copy.windows.removeAll { represented.contains($0.id) }
        return copy
    }

    private func hasMore(_ snapshot: UsageSnapshot) -> Bool {
        !rest(snapshot).isEmpty || !credits(snapshot).isEmpty || snapshot.resetCredits?.isShown == true || id.costSource != nil
            || snapshot.balance.map(BalanceSheetView.hasMore) == true
            || StatusPages.page(for: id) != nil || store.dashboardURL(for: id) != nil
    }

    private var caret: some View {
        HStack {
            Spacer()
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
                .rotationEffect(.degrees(expanded ? 180 : 0))
                .frame(width: 44, height: 14)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(Motion.animation(Motion.spring)) { store.toggleCardExpanded(id) }
                }
                .help(expanded ? L10n.t("Show less", "收起") : L10n.t("Show more", "展开更多"))
            Spacer()
        }
    }

    // MARK: More

    @ViewBuilder
    private func more(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 9) {
            ForEach(rest(snapshot)) { window in
                QuotaRowView(store: store, id: id, window: window, compact: compact, allowsPick: !forExport)
            }
            if let credits = snapshot.resetCredits, credits.isShown {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: id.accentHex))
                    Text(L10n.t("Early resets", "限额重置次数"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    if let earned = credits.totalEarned, earned > credits.available {
                        Text(L10n.t("\(earned) given ·", "累计获得 \(earned) 次 ·"))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Text(L10n.t("\(credits.available) available", "\(credits.available) 次可用"))
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(credits.available > 0 ? Color(hex: id.accentHex) : .white.opacity(0.5))
                }
                .contentShape(Rectangle())
                .help(store.resetCreditHelp(credits))
                ResetCreditDeadlines(store: store, provider: id, credits: credits, accent: Color(hex: id.accentHex))
            }
            ForEach(credits(snapshot)) { window in
                BalanceCreditRow(store: store, window: window, accent: Color(hex: id.accentHex))
            }
            if id == .codex {
                CodexAccountsSection(store: store, accounts: store.codexAccounts, compact: compact, forExport: forExport)
            }
            if id == .claude {
                ClaudeSignInsSection(store: store, signIns: store.claudeSignIns, compact: compact, forExport: forExport)
            }
            if let source = id.costSource {
                trend(source)
                spendRows(source)
            }
            links(snapshot)
        }
    }

    private func trend(_ source: CostSource) -> some View {
        let days = store.archive.trend(for: source, days: 30, counting: store.experience.tokenCounting)
        return HStack(alignment: .bottom) {
            Text(L10n.t("Usage trend", "用量趋势"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
            Spacer(minLength: 12)
            if days.contains(where: { $0.tokens > 0 }) {
                TrendBars(days: days, accent: Color(hex: id.accentHex))
                    .frame(width: 170)
            } else {
                Text(!store.logsReady ? L10n.t("Reading logs…", "正在读取日志…") : L10n.t("No data", "暂无数据"))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }

    private func spendRows(_ source: CostSource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SpendPeriod.allCases) { period in
                let spend = store.cost.spend(period)
                let usd = spend.bySource[source] ?? 0
                let tokens = spend.tokens(from: source, store.experience.tokenCounting)
                HStack {
                    Text(period.displayName(windowDays: store.cost.windowDays))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(usd > 0 || tokens > 0
                        ? "\(QuotaFormat.money(usd)) · \(QuotaFormat.compact(tokens)) tokens"
                        : L10n.t("No data", "暂无数据"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(usd > 0 || tokens > 0 ? 0.8 : 0.4))
                }
                .contentShape(Rectangle())
                .hoverDetail {
                    ModelBreakdownList(
                        title: "\(id.displayName) · \(period.displayName(windowDays: store.cost.windowDays))",
                        models: spend.models.filter { $0.source == source },
                        counting: store.experience.tokenCounting)
                }
            }
        }
    }

    private func links(_ snapshot: UsageSnapshot) -> some View {
        HStack(spacing: 8) {
            // Buttons to nowhere in a picture: only the age stays.
            if !forExport {
                if let page = StatusPages.page(for: id) {
                    linkButton(L10n.t("Status", "状态页"), "waveform.path.ecg", page)
                }
                if let console = store.dashboardURL(for: id) {
                    linkButton(L10n.t("Console", "控制台"), "arrow.up.right", console)
                }
            }
            Spacer()
            Text(L10n.t("Updated \(QuotaFormat.age(of: snapshot.fetchedAt))", "更新于 \(QuotaFormat.age(of: snapshot.fetchedAt))"))
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.35))
        }
    }

    private func linkButton(_ title: String, _ symbol: String, _ url: URL) -> some View {
        Pressable(action: { NSWorkspace.shared.open(url) }) {
            Label(title, systemImage: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .help(url.absoluteString)
    }

    // MARK: States

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(Palette.amber)
                .fixedSize(horizontal: false, vertical: true)
            if store.needsKeychainAuthorization(id), !forExport {
                AllowKeychainButton(store: store, id: id)
            }
        }
    }

    // MARK: Context menu

    @ViewBuilder
    private var contextItems: some View {
        Button(L10n.t("Refresh \(store.displayName(for: id))", "刷新 \(store.displayName(for: id))")) { store.refresh(id) }
        Button(L10n.t("Copy as Image", "复制为图片")) { copyImage() }
        Divider()
        ProviderQuickMenus(store: store, id: id)
        if id == .claude {
            Button(L10n.t("Manage Claude accounts…", "管理 Claude 账号…")) { SettingsWindow.open(provider: .claude) }
        }
        if id == .codex {
            CodexAccountsMenu(store: store, accounts: store.codexAccounts)
        }
        Divider()
        if store.enabled.first != id {
            Button(L10n.t("Move Up", "上移")) { withAnimation(Motion.animation(Motion.spring)) { store.moveProvider(id, by: -1) } }
        }
        if store.enabled.last != id {
            Button(L10n.t("Move Down", "下移")) { withAnimation(Motion.animation(Motion.spring)) { store.moveProvider(id, by: 1) } }
        }
        Button(L10n.t("Turn off \(id.displayName)", "停用 \(id.displayName)")) { store.setEnabled(id, false) }
        Button(L10n.t("Settings…", "设置…")) { SettingsWindow.open() }
    }

    private func copyImage() {
        let card = ShareableCard(store: store) {
            ProviderCardView(store: store, id: id, forExport: true)
        }
        if CardImageExporter.copy(card, text: "\(id.displayName) · QuotaBar") {
            store.flashNotice(L10n.t("Copied to clipboard", "已复制到剪贴板"))
        }
    }
}

/// The account line of a copied card, as mosaic tiles in the ink the address
/// is drawn in.
///
/// Drawn, not a blurred or pixelated rendering of the address: both of those
/// start from the real glyphs, and a monospaced address at a known size can be
/// read back out of either. The tiles are one fixed pattern and one fixed
/// width, so the image says an account is signed in and nothing about which —
/// not even how long its address is.
private struct AccountMosaic: View {
    private let columns = 30
    private let rows = 3
    private let tile: CGFloat = 4

    var body: some View {
        Canvas { context, _ in
            for row in 0..<rows {
                for column in 0..<columns {
                    // A fixed scatter of five shades around the text's own
                    // 40% white, so it reads as a line of type gone to tiles.
                    // Hashed from the position alone; a sum of the two
                    // indices lined up into diagonal stripes.
                    var hash = UInt32(column) &* 374_761_393 &+ UInt32(row) &* 668_265_263
                    hash = (hash ^ (hash >> 13)) &* 1_274_126_177
                    let shade = Int((hash ^ (hash >> 16)) % 5)
                    let rect = CGRect(
                        x: CGFloat(column) * tile, y: CGFloat(row) * tile,
                        width: tile, height: tile)
                    context.fill(Path(rect), with: .color(.white.opacity(0.14 + Double(shade) * 0.06)))
                }
            }
        }
        .frame(width: CGFloat(columns) * tile, height: CGFloat(rows) * tile)
        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
        .accessibilityLabel(L10n.t("Account hidden", "账号已遮挡"))
    }
}

/// The frame around anything copied as an image: black, padded, and a
/// footer that signs it — the app icon on its green tile with the name on
/// the left, the address on the right, each said once.
struct ShareableCard<Content: View>: View {
    @ObservedObject var store: UsageStore
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 14) {
            content()
            HStack(spacing: 8) {
                if let url = ProviderGlyph.markURL(named: "quotabar-icon"), let image = NSImage(contentsOfFile: url.path) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                }
                Text("QuotaBar")
                    .font(Design.wordmark(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer(minLength: 8)
                Text("quota.bar")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 4)
        }
        .padding(16)
        .frame(width: 380)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }
}

extension UsageStore {
    /// Shows the transient pill for a moment.
    func flashNotice(_ text: String) {
        copiedNotice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            if self?.copiedNotice == text { self?.copiedNotice = nil }
        }
    }
}

/// The three groups a provider's right-click menu carries wherever the
/// provider is shown — its card in the panel, its ring in the dock: which
/// limits its card shows, which window the ring follows, and where it appears.
struct ProviderQuickMenus: View {
    @ObservedObject var store: UsageStore
    let id: ProviderID

    var body: some View {
        if let snapshot = store.displayPhase(for: id)?.snapshot, !snapshot.windows.isEmpty {
            windowsMenu(snapshot)
            if store.reportedWindows(for: id).count > 1 || store.hasHideableBalance(for: id) { hideMenu }
            ringMenu(snapshot)
        }
        placesMenu
    }

    /// Windows taken out altogether: off the card and from under its arrow,
    /// and left out of what the ring, the island and the menu bar follow.
    /// Lists every window reported, so a hidden one can come back.
    private var hideMenu: some View {
        let windows = store.reportedWindows(for: id)
        let showing = windows.filter { !store.isWindowHidden($0.id, for: id) }.count
        return Menu(L10n.t("Hide Limits", "隐藏额度")) {
            ForEach(windows) { window in
                let hidden = store.isWindowHidden(window.id, for: id)
                Toggle(window.title, isOn: Binding(
                    get: { hidden },
                    set: { on in withAnimation(Motion.animation(Motion.spring)) { store.setWindowHidden(window.id, on, for: id) } }))
                    .disabled(!hidden && showing == 1)
            }
            if store.hasHideableBalance(for: id) {
                Toggle(L10n.t("Balance", "余额"), isOn: Binding(
                    get: { store.isWindowHidden(UsageSnapshot.balanceHideID, for: id) },
                    set: { on in withAnimation(Motion.animation(Motion.spring)) { store.setWindowHidden(UsageSnapshot.balanceHideID, on, for: id) } }))
            }
            Divider()
            Button(L10n.t("Show All", "全部显示")) {
                withAnimation(Motion.animation(Motion.spring)) { store.showAllWindows(for: id) }
            }
            .disabled(store.experience.hiddenWindows[id.rawValue] == nil)
        }
    }

    /// Which windows the card shows before it is expanded. The last one
    /// cannot be folded away: a card with nothing on it looks broken.
    private func windowsMenu(_ snapshot: UsageSnapshot) -> some View {
        let upFront = Set(store.upFrontWindows(for: id).map(\.id))
        return Menu(L10n.t("Limits on the Card", "卡片上显示的额度")) {
            ForEach(snapshot.windows) { window in
                Toggle(window.title, isOn: Binding(
                    get: { upFront.contains(window.id) },
                    set: { on in withAnimation(Motion.animation(Motion.spring)) { store.setCardWindow(window.id, upFront: on, for: id) } }))
                    .disabled(upFront.count == 1 && upFront.contains(window.id))
            }
            Divider()
            Button(L10n.t("Restore Default", "恢复默认")) {
                withAnimation(Motion.animation(Motion.spring)) { store.resetCardWindows(for: id) }
            }
            .disabled(store.experience.cardWindows[id.rawValue] == nil)
        }
    }

    /// The limit each place's single figure stands for: the card's ring —
    /// the same choice as double-clicking a window — and the menu bar, the
    /// island and the dock, each on its own.
    private func ringMenu(_ snapshot: UsageSnapshot) -> some View {
        Menu(L10n.t("Limit Shown In", "各处显示的额度")) {
            ForEach(FigurePlace.allCases) { place in
                let picked = store.pickedHeadlineWindow(for: id, on: place)
                Menu(place.displayName) {
                    Toggle(L10n.t("Automatic (fullest)", "自动（用得最满的）"), isOn: Binding(
                        get: { picked == nil },
                        set: { if $0 { store.setHeadlineWindow(nil, for: id, on: place) } }))
                    Divider()
                    ForEach(snapshot.windows.filter { $0.usedPercent != nil }) { window in
                        Toggle(window.menuName, isOn: Binding(
                            get: { picked == window.id },
                            set: { if $0 { store.setHeadlineWindow(window.id, for: id, on: place) } }))
                    }
                }
            }
        }
    }

    /// Where this provider appears: the same switches as Settings → What
    /// each place shows, then the menu bar and a desktop card of its own.
    private var placesMenu: some View {
        Menu(L10n.t("Show In", "显示位置")) {
            ForEach(DisplaySurface.allCases) { surface in
                Toggle(placeName(surface), isOn: Binding(
                    get: { !store.experience.isHidden(id, on: surface) },
                    set: { on in withAnimation(Motion.animation(Motion.spring)) { store.setHidden(!on, id, on: surface) } }))
            }
            Divider()
            Toggle(L10n.t("Menu Bar Shows Only \(id.displayName)", "菜单栏只显示 \(id.displayName)"), isOn: Binding(
                get: { store.selected.map(store.displayProvider) == id },
                set: { store.selected = $0 ? id : nil }))
            Button(L10n.t("Add a \(id.displayName) Desktop Card", "添加一张 \(id.displayName) 桌面卡片")) {
                store.addDeskCard(for: id)
            }
        }
    }

    private func placeName(_ surface: DisplaySurface) -> String {
        switch surface {
        case .panel: L10n.t("Panel", "下拉面板")
        case .dock: L10n.t("Dock (screen edge)", "停靠条（屏幕边缘）")
        case .island: L10n.t("Notch Island", "刘海岛")
        case .desktop: L10n.t("Desktop Cards", "桌面卡片")
        }
    }

}
