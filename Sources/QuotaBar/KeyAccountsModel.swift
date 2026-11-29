import SwiftUI
import QuotaCore

/// Several keys or cookies for one provider — a company key and a personal
/// one — after CodexBar's token accounts. The card reads one of them; the
/// rest are read on the card's beat with their own secret and listed under
/// its arrow, each a click away from being the one the card reads.
///
/// The provider's own credential is the key with the empty id. Kept apart
/// from `UsageSnapshot`, like the Codex accounts, so the other keys' figures
/// stay on this Mac.
@MainActor
final class KeyAccountsModel: ObservableObject {
    struct Reading {
        var snapshot: UsageSnapshot?
        var error: String?
    }

    /// One key a provider has: its own (`id` empty) or a kept one.
    struct Key: Identifiable, Equatable {
        let id: String
        let label: String
        var isOwn: Bool { id.isEmpty }
    }

    /// By provider, then by key id.
    @Published private(set) var readings: [ProviderID: [String: Reading]] = [:]
    /// Bumped whenever the kept keys change, so views re-ask the config.
    @Published private(set) var revision = 0

    private let config: ConfigStore
    private var lastRead: [ProviderID: Date] = [:]
    /// The other keys are read at most this often: the card's own refresh
    /// asks each time, and several keys at a rate-limited endpoint add up.
    static let minimumInterval: TimeInterval = 120

    init(config: ConfigStore = .shared) {
        self.config = config
    }

    /// Every key the provider has, its own first. Empty while it has only its
    /// own — one key is just the card.
    func keys(for id: ProviderID) -> [Key] {
        let kept = config.keyAccounts(for: id)
        guard !kept.isEmpty else { return [] }
        let own = Key(id: "", label: L10n.t("Default", "默认"))
        return [own] + kept.map { Key(id: $0.id, label: $0.label) }
    }

    /// The key the card reads.
    func activeKeyID(for id: ProviderID) -> String { config.activeKeyAccountID(for: id) ?? "" }

    /// Every key but the one on the card, read with its own secret. A
    /// failure keeps the last good figures beside the reason.
    func readOthers(_ id: ProviderID, force: Bool = false) async {
        let keys = keys(for: id)
        guard !keys.isEmpty else {
            readings[id] = nil
            return
        }
        if !force, let last = lastRead[id], Date().timeIntervalSince(last) < Self.minimumInterval { return }
        lastRead[id] = Date()
        let active = activeKeyID(for: id)
        let config = config
        let others: [(String, String?)] = keys.filter { $0.id != active }.map { key in
            if key.isOwn { return (key.id, config.ownCredential(for: id)) }
            let account = KeyAccount(id: key.id, label: key.label)
            return (key.id, config.secret(of: account, for: id))
        }
        let previous = readings[id] ?? [:]
        var fresh: [String: Reading] = [:]
        await withTaskGroup(of: (String, Reading).self) { group in
            for (keyID, secret) in others {
                group.addTask {
                    guard let secret else {
                        return (keyID, Reading(error: L10n.t("No key saved.", "没有保存 Key。")))
                    }
                    do {
                        let snapshot = try await ConfigStore.$credentialOverride.withValue((id, secret)) {
                            try await ProviderRegistry.make(id).fetch(config: config)
                        }
                        return (keyID, Reading(snapshot: snapshot))
                    } catch {
                        return (keyID, Reading(error: error.localizedDescription))
                    }
                }
            }
            for await (keyID, reading) in group {
                var reading = reading
                if reading.snapshot == nil { reading.snapshot = previous[keyID]?.snapshot }
                fresh[keyID] = reading
            }
        }
        readings[id] = fresh
    }

    @discardableResult
    func add(label: String, secret: String, for id: ProviderID) -> Bool {
        guard config.addKeyAccount(label: label, secret: secret, for: id) != nil else { return false }
        revision &+= 1
        Task { await readOthers(id, force: true) }
        return true
    }

    func rename(_ keyID: String, to label: String, for id: ProviderID) {
        config.renameKeyAccount(keyID, to: label, for: id)
        revision &+= 1
    }

    func remove(_ keyID: String, for id: ProviderID) {
        config.removeKeyAccount(keyID, for: id)
        readings[id]?[keyID] = nil
        revision &+= 1
    }

    /// Has the card read this key. The one it read until now joins the
    /// others with its last figures, so nothing goes blank.
    func activate(_ keyID: String, for id: ProviderID, leaving current: UsageSnapshot?) -> UsageSnapshot? {
        let before = activeKeyID(for: id)
        guard keyID != before else { return nil }
        let incoming = readings[id]?[keyID]?.snapshot
        readings[id]?[keyID] = nil
        if let current { readings[id, default: [:]][before] = Reading(snapshot: current) }
        config.setActiveKeyAccount(keyID.isEmpty ? nil : keyID, for: id)
        revision &+= 1
        return incoming
    }
}

extension UsageStore {
    /// Has the card read another of the provider's keys, showing that key's
    /// last figures at once while it is read again.
    func switchKey(_ keyID: String, for id: ProviderID) {
        let current = states[id]?.snapshot
        let incoming = keyAccounts.activate(keyID, for: id, leaving: current)
        UsageHistoryStore.shared.clear(id)
        history[id] = []
        refreshConfigured()
        switchAccount(id, showing: incoming)
        let name = keyAccounts.keys(for: id).first { $0.id == keyID }?.label ?? id.displayName
        flashNotice(L10n.t("Switched to \(name)", "已切换到 \(name)"))
    }
}
