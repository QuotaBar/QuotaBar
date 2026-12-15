import SwiftUI
import QuotaCore

/// The menu panel's skin. Only the panel follows it: the island, the dock and
/// the desktop cards are always-dark surfaces and keep their own look, which
/// is why the ink travels through the environment (default white) rather than
/// a global — shared components drawn on the island never see a theme.
enum PanelTheme: String, CaseIterable, Identifiable, Sendable {
    case dark
    case light

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dark: L10n.t("Dark", "深色")
        case .light: L10n.t("Light", "浅色")
        }
    }

    var colorScheme: ColorScheme { self == .light ? .light : .dark }

    /// Text and every hairline, track and card fill derived from it.
    var ink: Color {
        switch self {
        case .dark: .white
        case .light: Color(hex: "1C1C1E")
        }
    }

    /// The panel's ground, and what sits on the ink: a filled button's label.
    var base: Color {
        switch self {
        case .dark: .black
        case .light: Color(hex: "F4F4F6")
        }
    }

    /// The footer strip, a step off the panel's ground.
    var footer: Color {
        switch self {
        case .dark: Color(white: 0.06)
        case .light: Color(hex: "E9E9EC")
        }
    }

    var edge: Color {
        switch self {
        case .dark: Color.white.opacity(0.1)
        case .light: Color.black.opacity(0.12)
        }
    }

    var panelRadius: CGFloat { Design.radiusPanel }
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
/// this Mac. Anything unrecognised reads as Dark.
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
}

/// The panel's ground for a theme.
struct PanelBackground: View {
    let theme: PanelTheme

    var body: some View {
        RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
            .fill(theme.base)
    }
}

/// The panel's outline.
struct PanelEdge: View {
    let theme: PanelTheme

    var body: some View {
        RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
            .strokeBorder(theme.edge, lineWidth: 0.5)
    }
}
