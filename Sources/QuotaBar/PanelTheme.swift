import SwiftUI
import QuotaCore

/// The menu panel's skin. Only the panel follows it: the island, the dock and
/// the desktop cards are always-dark surfaces and keep their own look, which
/// is why the ink travels through the environment (default white) rather than
/// a global — shared components drawn on the island never see a theme.
enum PanelTheme: String, CaseIterable, Identifiable, Sendable {
    case dark
    case light
    case terminal
    case glass

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dark: L10n.t("Dark", "深色")
        case .light: L10n.t("Light", "浅色")
        case .terminal: L10n.t("Terminal", "终端")
        case .glass: L10n.t("Glass", "玻璃")
        }
    }

    var colorScheme: ColorScheme { self == .light ? .light : .dark }

    /// Text and every hairline, track and card fill derived from it.
    var ink: Color {
        switch self {
        case .light: Color(hex: "1C1C1E")
        case .terminal: Color(hex: "8CFF98")
        case .dark, .glass: .white
        }
    }

    /// What sits on the ink: the label on a filled button.
    var base: Color {
        switch self {
        case .light: Color(hex: "F4F4F6")
        case .terminal: Color(hex: "050A06")
        case .dark, .glass: .black
        }
    }

    /// The footer strip, a step off the panel's ground.
    var footer: Color {
        switch self {
        case .dark: Color(white: 0.06)
        case .light: Color(hex: "E9E9EC")
        case .terminal: Color(hex: "08120A")
        case .glass: Color.white.opacity(0.06)
        }
    }

    var edge: Color {
        switch self {
        case .dark: Color.white.opacity(0.1)
        case .light: Color.black.opacity(0.12)
        case .terminal: Color(hex: "2C5A2E")
        case .glass: Color.white.opacity(0.28)
        }
    }

    var fontDesign: Font.Design { self == .terminal ? .monospaced : .default }

    /// Squarer corners for the terminal; glass rounds a little further.
    var panelRadius: CGFloat {
        switch self {
        case .terminal: 6
        case .glass: 18
        case .dark, .light: Design.radiusPanel
        }
    }
}

private struct PanelInkKey: EnvironmentKey {
    static let defaultValue: Color = .white
}

private struct PanelBaseKey: EnvironmentKey {
    static let defaultValue: Color = .black
}

extension EnvironmentValues {
    /// The panel theme's text colour. White everywhere a theme does not reach.
    var panelInk: Color {
        get { self[PanelInkKey.self] }
        set { self[PanelInkKey.self] = newValue }
    }

    /// The colour under the ink — a filled button's label.
    var panelBase: Color {
        get { self[PanelBaseKey.self] }
        set { self[PanelBaseKey.self] = newValue }
    }
}

/// Holds the chosen theme. Kept apart from `Experience` so the choice stays on
/// this Mac; the old translucent switch maps onto Glass the first time.
@MainActor
final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()
    private static let key = "panelTheme"

    @Published var theme: PanelTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.key) }
    }

    private init() {
        theme = UserDefaults.standard.string(forKey: Self.key).flatMap(PanelTheme.init(rawValue:)) ?? .dark
    }

    /// The first launch with themes: a panel that was translucent becomes Glass.
    func migrate(translucent: Bool) {
        guard UserDefaults.standard.string(forKey: Self.key) == nil else { return }
        theme = translucent ? .glass : .dark
    }
}

/// The panel's ground for a theme.
struct PanelBackground: View {
    let theme: PanelTheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
        switch theme {
        case .dark:
            shape.fill(Color.black)
        case .light:
            shape.fill(theme.base)
        case .terminal:
            shape.fill(theme.base)
                .overlay(
                    // Faint scan lines.
                    Canvas { context, size in
                        var y: CGFloat = 0
                        while y < size.height {
                            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Color(hex: "5BFF6A").opacity(0.035)))
                            y += 3
                        }
                    }
                    .clipShape(shape))
        case .glass:
            // Frosted, and still see-through: a thin material with only a
            // light tint, and a sheen across the top edge like a pane of glass.
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.black.opacity(0.22)))
                .overlay(
                    shape.fill(LinearGradient(
                        colors: [Color.white.opacity(0.14), Color.white.opacity(0.02), .clear],
                        startPoint: .top, endPoint: .center)))
        }
    }
}

/// The panel's outline. Glass gets a lit top edge fading down the sides.
struct PanelEdge: View {
    let theme: PanelTheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
        if theme == .glass {
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.45), Color.white.opacity(0.12), Color.white.opacity(0.22)],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75)
        } else {
            shape.strokeBorder(theme.edge, lineWidth: theme == .terminal ? 1 : 0.5)
        }
    }
}
