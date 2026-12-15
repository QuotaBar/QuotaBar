import QuotaCore
import SwiftUI

// The system's Liquid Glass on the island's buttons, and only there: the
// island and every other surface stay solid black.

// MARK: - The choice

/// What the island's buttons are made of.
enum SurfaceMaterial: String, CaseIterable, Identifiable, Sendable {
    case liquidGlass
    case classic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .liquidGlass: L10n.t("Liquid Glass", "液态玻璃")
        case .classic: L10n.t("Solid", "经典纯色")
        }
    }
}

/// The island buttons' material. Kept on this Mac.
@MainActor
final class MaterialStore: ObservableObject {
    static let shared = MaterialStore()
    private static let materialKey = "surfaceMaterial"

    @Published var material: SurfaceMaterial {
        didSet { UserDefaults.standard.set(material.rawValue, forKey: Self.materialKey) }
    }

    private init() {
        material = UserDefaults.standard.string(forKey: Self.materialKey)
            .flatMap(SurfaceMaterial.init(rawValue:)) ?? .classic
    }
}

/// Whether the island's buttons are glass: chosen, on screen, and
/// transparency allowed.
@MainActor
struct GlassMode: DynamicProperty {
    @ObservedObject private var store = MaterialStore.shared
    @Environment(\.glassDisabled) private var disabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var isOn: Bool { store.material == .liquidGlass && !disabled && !reduceTransparency }
}

// MARK: - Keys

/// A button on the island in the system's own Liquid Glass, interactive so
/// it answers the pointer as the system's controls do. Before macOS 26, a
/// faint fill.
struct GlassKey<S: InsettableShape>: View {
    let shape: S
    var hovered = false
    var pressed = false

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular.interactive(), in: shape)
            } else {
                shape.fill(Color.white.opacity(hovered ? 0.16 : 0.10))
            }
        }
        .scaleEffect(pressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.12), value: pressed)
    }
}

// MARK: - Solid cards

/// A card on the menu panel: a faint wash of the ink.
struct PanelCardBackground: View {
    var radius: CGFloat = 12
    var opacity: Double = 0.05
    @Environment(\.panelInk) private var ink

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(ink.opacity(opacity))
    }
}
