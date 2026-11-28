import Foundation

// MARK: - Which windows a card shows before it is expanded

public extension UsageSnapshot {
    /// The windows a provider card shows up front; the rest wait under its
    /// disclosure arrow.
    ///
    /// Codex and Claude show the plan's own limits — the windows no model
    /// scope applies to — in the order the provider reports them. So a Codex
    /// plan with a 5-hour limit shows the 5-hour and the week, and Pro, which
    /// has no 5-hour limit, the week alone; GPT-5.3-Codex-Spark's limits stay
    /// folded. Claude also puts its per-model limits up front (Fable, the
    /// newest model's week), so it shows the 5-hour, the week and Fable.
    /// A window the provider is serving requests from right now — Codex's
    /// reserve once the plan's own limit is spent — joins them, since that
    /// is the allowance being used up.
    ///
    /// Other providers keep the two most useful windows: the one the ring
    /// follows, then the first of the other horizon.
    ///
    /// `picked` is the window the owner chose for the ring: it is always up
    /// front, since the card marks it; so is a window in use. `shown` is the owner's own choice from
    /// the card's menu, used while any of it still matches a window — window
    /// ids are the provider's titles, and a language switch renames them.
    ///
    /// The choice only speaks for the windows it was made among, `known`. A
    /// limit that appeared since — the 5-hour window of a Codex account that
    /// went from Pro to Plus — was never folded by anyone, and takes the
    /// place the card would have given it. A choice saved before `known` was
    /// kept cannot say what it saw, so only a plan limit missing from a list
    /// of Codex's or Claude's plan limits comes back.
    func upFrontWindows(for provider: ProviderID, picked: String? = nil, shown: [String]? = nil, known: [String]? = nil) -> [UsageWindow] {
        var chosen: [UsageWindow]
        if let shown, case let matching = windows.filter({ shown.contains($0.id) }), !matching.isEmpty {
            chosen = matching
            // Without `known`, the one case read as unseen is a list of plan
            // limits on Codex or Claude missing another plan limit: a list
            // that folded the plan's week for a model's chose to, and
            // elsewhere the card's own choice is two windows picked by use.
            let listsPlanLimits = (provider == .codex || provider == .claude) && matching.contains { $0.scope == nil }
            let unseen = defaultUpFront(for: provider, picked: picked).filter { window in
                guard !shown.contains(window.id) else { return false }
                if let known { return !known.contains(window.id) }
                return listsPlanLimits && window.scope == nil
            }
            chosen += unseen
        } else {
            chosen = defaultUpFront(for: provider, picked: picked)
        }
        var ids = Set(chosen.map(\.id))
        if let picked, !ids.contains(picked), windows.contains(where: { $0.id == picked }) {
            ids.insert(picked)
        }
        // Being drawn on right now outranks a choice made before it was: the
        // reserve shows while it is in use, then goes back to the owner's list.
        for window in windows where window.inUse {
            ids.insert(window.id)
        }
        // A balance is not a limit: it waits under the arrow with the resets.
        return windows.filter { ids.contains($0.id) && $0.credit == nil }
    }

    private func defaultUpFront(for provider: ProviderID, picked: String?) -> [UsageWindow] {
        let chosen: [UsageWindow]
        switch provider {
        case .codex, .claude:
            let plan = windows.filter { $0.scope == nil || $0.inUse || (provider == .claude && $0.usedPercent != nil) }
            chosen = plan.isEmpty ? Array(windows.prefix(1)) : plan
        default:
            chosen = twoMostUseful(picked: picked)
        }
        return chosen
    }

    private func twoMostUseful(picked: String?) -> [UsageWindow] {
        let withFigures = windows.filter { $0.usedPercent != nil }
        guard let lead = headlineWindow(preferring: picked) ?? withFigures.first else {
            return Array(windows.prefix(2))
        }
        var chosen = [lead]
        if let other = withFigures.first(where: { $0.id != lead.id && $0.horizon != lead.horizon && $0.scope == nil })
            ?? withFigures.first(where: { $0.id != lead.id })
        {
            chosen.append(other)
        }
        return chosen
    }
}

// MARK: - Windows the owner hid

public extension UsageSnapshot {
    /// The reading without the windows the owner hid from the card's menu —
    /// GPT-5.3-Codex-Spark for someone who never uses it.
    ///
    /// A reading is never emptied: if every window it reports is on the list
    /// (the provider dropped the rest, or renamed them), it is shown whole,
    /// since a card with nothing on it looks broken.
    func hiding(_ hidden: [String]?) -> UsageSnapshot {
        let hidden = hidden ?? []
        var copy = self
        let kept = windows.filter { !hidden.contains($0.id) }
        if !kept.isEmpty, kept.count != windows.count { copy.windows = kept }
        if hasBalanceBesideLimits { copy.balance = nil }
        return copy
    }

    /// A balance held beside limits of the plan's own — the X API credit of
    /// an X subscription. The card is about the limits, so the balance is
    /// not drawn over them: the dock's card leaves it out, and the panel's
    /// lists it under the arrow with the other credits (`sideBalanceRow`).
    /// A prepaid account's balance is all its card has, and always shows.
    var hasBalanceBesideLimits: Bool {
        guard let balance else { return false }
        return windows.contains { !balance.representedWindowIDs.contains($0.id) }
    }

    /// That balance as a row for under the panel card's arrow.
    var sideBalanceRow: UsageWindow? {
        guard hasBalanceBesideLimits, let balance, !balance.balances.isEmpty else { return nil }
        var row = UsageWindow(title: L10n.t("API balance", "API 余额"))
        row.credit = CreditAmount(amount: balance.balanceLine)
        row.extra = true
        return row
    }
}

// MARK: - Window choices across a language switch

public enum WindowRename {
    /// Old window id → new, for the same limits read in another language.
    ///
    /// Window ids are the provider's own titles — "周窗口" in Chinese, "Weekly
    /// window" in English — and the owner's picks (what the ring follows,
    /// what a card shows) are kept by id. Switching the language rereads every
    /// provider; this lines the two readings up so the picks follow. A window
    /// pairs with the one of the same length and the same kind (plan-wide or
    /// model-scoped) in the same place among its kind; anything ambiguous is
    /// left out rather than guessed.
    public static func pairs(from old: [UsageWindow], to new: [UsageWindow]) -> [String: String] {
        func signature(_ window: UsageWindow) -> String {
            "\(window.windowSeconds ?? -1)|\(window.scope == nil ? "plan" : "scoped")"
        }
        let oldGroups = Dictionary(grouping: old, by: signature)
        let newGroups = Dictionary(grouping: new, by: signature)
        var result: [String: String] = [:]
        for (key, olds) in oldGroups {
            guard let news = newGroups[key], news.count == olds.count else { continue }
            for (from, to) in zip(olds, news) where from.id != to.id {
                result[from.id] = to.id
            }
        }
        return result
    }
}
