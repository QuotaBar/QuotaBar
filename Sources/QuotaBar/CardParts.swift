import SwiftUI
import QuotaCore

// Pieces every provider header has — the card, the ring and the island
// panel — drawn one way.

/// "PRO PLUS · 国际版" where it fits, the plan alone where it does not.
/// Providers spell their tiers every way ("Pro_plus", "pro"); the chip
/// spells them one way.
struct PlanChips: View {
    @Environment(\.panelInk) private var ink
    let labels: [String]
    var help: String = ""

    static func spelled(_ labels: [String]) -> [String] {
        labels.map { $0.replacingOccurrences(of: "_", with: " ").uppercased() }
    }

    var body: some View {
        if !labels.isEmpty {
            ViewThatFits(in: .horizontal) {
                ForEach(Self.spelled(labels), id: \.self) { plan in
                    Text(plan)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(ink.opacity(0.78))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .help(help)
        }
    }
}

/// Refreshes one provider. Spins from the click until the next reading
/// lands, four seconds at most, and while the store is reading it anyway.
struct ProviderRefreshButton: View {
    @ObservedObject var store: UsageStore
    let id: ProviderID
    var box: CGFloat = 22
    @State private var refreshing = false

    var body: some View {
        if refreshing || store.isLoading(id) {
            ProgressView()
                .controlSize(.mini)
                .frame(width: box, height: box)
                .onChange(of: store.tick) { _, _ in refreshing = false }
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    refreshing = false
                }
        } else {
            CalloutButton(
                symbol: "arrow.clockwise",
                help: L10n.t("Refresh \(store.displayName(for: id))", "刷新 \(store.displayName(for: id))"),
                box: box)
            {
                refreshing = true
                CLIRenewal.retryOnRequest()
                store.refresh(id)
            }
        }
    }
}

/// The status page's reading: a dot while all is well, the badge when not.
struct ServiceStatusMark: View {
    let status: ServiceStatus
    var ink: Color = .white.opacity(0.6)

    var body: some View {
        if status.level.isHealthy {
            Circle()
                .fill(Color(hex: status.level.colorHex))
                .frame(width: 6, height: 6)
                .help(status.sourceNote)
        } else {
            ServiceStatusBadge(status: status, size: 10, ink: ink)
        }
    }
}

/// The small spaced capitals over a group: "PIN TO", "TODAY".
struct CapsLabel: View {
    @Environment(\.panelInk) private var ink
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .tracking(0.6)
            .foregroundStyle(ink.opacity(0.55))
    }
}

/// A ring filled clockwise from twelve o'clock over a faint full track.
/// Never quite empty, so a sliver says there is a reading.
struct ArcRing: View {
    @Environment(\.panelInk) private var ink
    /// 0...1.
    let fraction: Double
    let color: Color
    let lineWidth: CGFloat
    var track: Double = 0.14

    var body: some View {
        ZStack {
            Circle().stroke(ink.opacity(track), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.012, min(fraction, 1)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// The account under a provider's name, dim and cut in the middle; with a
/// caret when it opens a menu of the provider's other accounts. One run of
/// text, so the caret cannot land before the address.
struct AccountLine: View {
    @Environment(\.panelInk) private var ink
    let text: String
    var caret = false

    var body: some View {
        (Text(text) + (caret ? Text(" ") + Text(Image(systemName: "chevron.down")).font(.system(size: 8, weight: .semibold)) : Text("")))
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(ink.opacity(0.4))
            .lineLimit(1)
            .truncationMode(.middle)
    }
}
