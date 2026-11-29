import SwiftUI
import QuotaCore

// MARK: - Many accounts, ranked

/// One account or key in a ranked list: Codex's kept accounts, a provider's
/// kept keys.
struct RankedAccount: Identifiable {
    let id: String
    let label: String
    var snapshot: UsageSnapshot?
    var error: String?
    var active = false

    /// What is left of the limit that bites first, nil without a percentage.
    var remaining: Double? {
        snapshot?.headlineWindow?.usedPercent.map { max(0, 100 - $0) }
    }
}

/// Four accounts and more, after CodexBar: the one in use stays as it was
/// drawn; every other one is a line, the closest to its limit first, its dot
/// red under 10% left and amber under 50%; a star marks the one with the
/// most left — the one to switch to. Past four, the ones with half and more
/// left fold into a line of their own until it is clicked.
struct RankedAccountsList: View {
    @ObservedObject var store: UsageStore
    let accounts: [RankedAccount]
    let accent: Color
    var forExport = false
    let onSwitch: (String) -> Void
    @State private var healthyOpen = false

    /// From this many on, the other accounts are drawn a line each.
    static let compactFrom = 4

    private var others: [RankedAccount] {
        accounts.filter { !$0.active }.sorted { ($0.remaining ?? 101) < ($1.remaining ?? 101) }
    }

    private var best: String? {
        others.filter { ($0.remaining ?? 0) > 0 }.max { ($0.remaining ?? 0) < ($1.remaining ?? 0) }?.id
    }

    var body: some View {
        let others = others
        let healthy = others.filter { ($0.remaining ?? 0) >= 50 }
        let folds = others.count > Self.compactFrom && healthy.count > 1
        let shown = folds && !healthyOpen ? others.filter { ($0.remaining ?? 0) < 50 } : others
        VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { line($0) }
            if folds {
                Pressable(action: { withAnimation(Motion.animation(Motion.hoverFade)) { healthyOpen.toggle() } }) {
                    HStack(spacing: 6) {
                        Circle().fill(Palette.live).frame(width: 6, height: 6)
                        Text(healthyOpen
                            ? L10n.t("Fold the \(healthy.count) with plenty left", "收起 \(healthy.count) 个额度充足的")
                            : L10n.t("\(healthy.count) more with plenty left", "另外 \(healthy.count) 个额度充足"))
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.55))
                        Image(systemName: healthyOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.35))
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func dot(_ remaining: Double?) -> Color {
        guard let remaining else { return .white.opacity(0.2) }
        if remaining < 10 { return Palette.alert(.critical) }
        if remaining < 50 { return Palette.amber }
        return Palette.live
    }

    private func line(_ account: RankedAccount) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot(account.remaining)).frame(width: 6, height: 6)
            Text(account.label)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .truncationMode(.middle)
            if account.id == best {
                Image(systemName: "star.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(Palette.amber)
                    .help(L10n.t("Most left: the one to switch to", "剩余最多，适合切换过去"))
            }
            Spacer(minLength: 6)
            Text(figure(account))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(account.error != nil && account.snapshot == nil ? Palette.amber : .white.opacity(0.5))
                .lineLimit(1)
                .help(account.error ?? "")
            if !forExport {
                Pressable(action: { onSwitch(account.id) }) {
                    Text(L10n.t("Use", "使用"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
            }
        }
    }

    private func figure(_ account: RankedAccount) -> String {
        if let used = account.snapshot?.headlineWindow?.usedPercent {
            let shown = store.meterMode.shownPercent(fromUsed: used)
            return store.meterMode == .used
                ? L10n.t("\(QuotaFormat.percent(shown)) used", "已用 \(QuotaFormat.percent(shown))")
                : L10n.t("\(QuotaFormat.percent(shown)) left", "剩余 \(QuotaFormat.percent(shown))")
        }
        if let balance = account.snapshot?.balance?.compactBalance { return balance }
        if account.error != nil { return L10n.t("Not updating", "未能更新") }
        return L10n.t("Reading…", "读取中…")
    }
}

// MARK: - On the card

/// Under the card's arrow, for a provider with more than one key: the key
/// the card reads, then every other one with what it has left and a button
/// to have the card read it instead.
struct KeyAccountsSection: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var keys: KeyAccountsModel
    let id: ProviderID
    var compact = false
    var forExport = false

    var body: some View {
        let all = keys.keys(for: id)
        if !all.isEmpty {
            let active = keys.activeKeyID(for: id)
            let readings = keys.readings[id] ?? [:]
            let ranked = all.map { key in
                RankedAccount(
                    id: key.id,
                    label: label(key, index: all.firstIndex(of: key) ?? 0),
                    snapshot: key.id == active ? store.states[id]?.snapshot : readings[key.id]?.snapshot,
                    error: key.id == active ? nil : readings[key.id]?.error,
                    active: key.id == active)
            }
            VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                Text(L10n.t("Keys", "Key"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                if let current = ranked.first(where: \.active) {
                    HStack(spacing: 6) {
                        Circle().fill(Color(hex: id.accentHex)).frame(width: 6, height: 6)
                        Text(current.label)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(L10n.t("In use", "使用中"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(hex: id.accentHex))
                    }
                }
                RankedAccountsList(store: store, accounts: ranked, accent: Color(hex: id.accentHex), forExport: forExport) { keyID in
                    store.switchKey(keyID, for: id)
                }
            }
            .task { if !forExport { await keys.readOthers(id) } }
        }
    }

    /// Its name, or "Key 2" in a copied image when names are hidden.
    private func label(_ key: KeyAccountsModel.Key, index: Int) -> String {
        store.hidesAccount(forExport: forExport) ? L10n.t("Key \(index + 1)", "Key \(index + 1)") : key.label
    }
}

// MARK: - In Settings

/// The provider's other keys: each by its name, with a button to forget it;
/// then a name and a secret to keep one more.
struct KeyAccountsSettings: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var keys: KeyAccountsModel
    let id: ProviderID
    @State private var label = ""
    @State private var secret = ""
    @State private var reveal = false
    @State private var failed = false

    var body: some View {
        let kept = ConfigStore.shared.keyAccounts(for: id)
        let active = keys.activeKeyID(for: id)
        VStack(alignment: .leading, spacing: Design.space2) {
            ForEach(kept) { account in
                HStack(spacing: Design.space2) {
                    Image(systemName: "key")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(account.label)
                        .font(.system(size: 12))
                    if account.id == active {
                        Text(L10n.t("On the card", "卡片显示中"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button(L10n.t("Remove", "删除")) {
                        keys.remove(account.id, for: id)
                        if account.id == active { store.switchAccount(id, showing: nil) }
                    }
                    .glassAction()
                }
            }
            HStack(spacing: Design.space2) {
                GlassTextField(placeholder: L10n.t("Name", "名称"), text: $label)
                    .frame(width: 110)
                GlassTextField(
                    placeholder: L10n.t("Another key or cookie", "另一个 Key 或 Cookie"),
                    text: $secret,
                    secure: true,
                    reveal: $reveal,
                    onSubmit: add)
                Button(L10n.t("Add", "添加"), action: add)
                    .glassAction(prominent: true)
                    .disabled(secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if failed, let error = ConfigStore.shared.lastCredentialError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.amber)
            }
        }
        .id(keys.revision)
    }

    private func add() {
        failed = !keys.add(label: label, secret: secret, for: id)
        if !failed {
            label = ""
            secret = ""
        }
    }
}
