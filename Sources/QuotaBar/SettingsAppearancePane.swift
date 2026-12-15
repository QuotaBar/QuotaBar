import SwiftUI
import ServiceManagement
import QuotaCore

// MARK: - Appearance

struct AppearancePane: View {
    @ObservedObject var store: UsageStore
    @ObservedObject private var themes = ThemeStore.shared
    @ObservedObject private var materials = MaterialStore.shared

    var body: some View {
        SettingsCard(
            L10n.t("Menu-bar glyph", "菜单栏图标"),
            help: L10n.t(
                "Used or left applies everywhere; clicking any percentage flips it too.\n\nThe glyph reports whichever provider the panel is focused on. Pick Overview in the panel to have it cover everything enabled.",
                "已用或剩余在所有界面同步生效，点击任意百分比也能切换。\n\n菜单栏图标显示的是面板中当前选中的服务商。在面板里选「总览」可让它覆盖所有已启用的服务商。"))
        {
            SettingRow(L10n.t("Shows", "显示"), caption: modeHelp) {
                GlassSegmented(
                    options: MenuBarIconMode.allCases.map { (value: $0, label: $0.displayName) },
                    selection: store.menuBarIconMode,
                    onSelect: { store.setMenuBarIconMode($0) })
            }

            switch store.menuBarIconMode {
            case .meter:
                MenuBarStylePicker(
                    selection: store.menuBarStyle,
                    mode: store.meterMode,
                    figures: store.menuBarFigures,
                    onSelect: { store.setMenuBarStyle($0) })
                if store.menuBarStyle.showsSeveral {
                    SettingRow(L10n.t("Providers", "显示服务商")) {
                        MenuBarProviderPicker(store: store)
                    }
                }
            case .text, .logo, .hidden:
                EmptyView()
            }

            SettingRow(L10n.t("Fills with", "填充口径")) {
                GlassSegmented(
                    options: MeterMode.allCases.map { (value: $0, label: $0.displayName) },
                    selection: store.meterMode,
                    onSelect: { store.setMeterMode($0) })
            }

            SettingRow(L10n.t("Bars", "进度条")) {
                GlassSegmented(
                    options: MeterStyle.allCases.map { (value: $0, label: $0.displayName) },
                    selection: store.meterStyle,
                    onSelect: { store.setMeterStyle($0) })
            }
        }

        SettingsCard(L10n.t("Figures and bars", "数字与进度条")) {
            SettingRow(L10n.t("Bar colour", "变色方式"), caption: L10n.t("How a bar shows it is close.", "进度条如何提示快用完。")) {
                GlassSegmented(
                    options: UrgencyStyle.allCases.map { (value: $0, label: $0.displayName) },
                    selection: store.experience.urgencyStyle,
                    onSelect: { value in store.updateExperience { $0.urgencyStyle = value } })
            }
            SettingRow(L10n.t("Reset times", "重置时间"), caption: L10n.t("Click any reset label to flip it too.", "点击任意重置时间也能切换。")) {
                GlassSegmented(
                    options: ResetTimeFormat.allCases.map { (value: $0, label: $0.displayName) },
                    selection: store.experience.resetTimeFormat,
                    onSelect: { value in store.updateExperience { $0.resetTimeFormat = value } })
            }
            SettingRow(L10n.t("Clock", "时钟")) {
                GlassSegmented(
                    options: ClockStyle.allCases.map { (value: $0, label: $0.displayName) },
                    selection: store.experience.clockStyle,
                    onSelect: { value in store.updateExperience { $0.clockStyle = value } })
            }
            SettingToggle(
                L10n.t("Always show pacing", "始终显示节奏"), caption: L10n.t("The even-pace tick and a projection on every bar, not only close ones.", "每条进度条都显示匀速刻度和重置时的预计，而不只是余量紧张的。"),
                isOn: Binding(
                    get: { store.experience.alwaysShowPace },
                    set: { value in store.updateExperience { $0.alwaysShowPace = value } }))
            SettingToggle(
                L10n.t("Reduce animations", "减少动画"), caption: L10n.t("Also follows the system's Reduce Motion.", "同时跟随系统的减弱动态效果设置。"),
                isOn: Binding(
                    get: { store.experience.reduceMotion },
                    set: { value in store.updateExperience { $0.reduceMotion = value } }))
        }

        SettingsCard(L10n.t("Material", "材质")) {
            SettingRow(L10n.t("Notch island buttons", "刘海岛按钮")) {
                GlassSegmented(
                    options: SurfaceMaterial.allCases.map { (value: $0, label: $0.displayName) },
                    selection: materials.material,
                    onSelect: { materials.material = $0 })
            }
        }

        SettingsCard(
            L10n.t("Menu panel", "下拉面板"),
            help: L10n.t(
                "Click the menu-bar item to open it; Esc closes, ⌘R refreshes, ⌘, opens Settings. Right-click a card to copy it as an image.",
                "点菜单栏图标打开；Esc 关闭，⌘R 刷新，⌘, 打开设置。右键卡片可复制为图片。"))
        {
            SettingRow(L10n.t("Density", "密度")) {
                GlassSegmented(
                    options: PanelDensity.allCases.map { (value: $0, label: $0.displayName) },
                    selection: store.experience.panelDensity,
                    onSelect: { value in store.updateExperience { $0.panelDensity = value } })
            }
            SettingRow(L10n.t("Theme", "主题")) {
                GlassSegmented(
                    options: PanelTheme.allCases.map { (value: $0, label: $0.displayName) },
                    selection: themes.theme,
                    onSelect: { themes.theme = $0 })
            }
            SettingToggle(
                L10n.t("Show total spend", "显示花费卡片"),
                isOn: Binding(
                    get: { store.experience.showSpendCard },
                    set: { value in store.updateExperience { $0.showSpendCard = value } }))
            SettingRow(L10n.t("Shortcut", "全局快捷键"), caption: L10n.t("Opens the panel from anywhere.", "在任何地方打开下拉面板。")) {
                HotkeyRecorder(hotkey: store.experience.hotkey) { hotkey in
                    store.updateExperience { $0.hotkey = hotkey }
                }
            }
        }
    }
}

extension AppearancePane {
    /// What the chosen menu-bar mode shows, for the question mark by "Shows".
    fileprivate var modeHelp: String? {
        switch store.menuBarIconMode {
        case .meter:
            nil
        case .text:
            L10n.t(
                "Each provider's mark and its figure — the focused provider alone, or the first three enabled.",
                "每个服务商的 logo 加数字：选中了服务商时只显示它，否则显示前三个已启用的服务商。")
        case .logo:
            L10n.t(
                "The app's mark, drawn in the menu bar's own ink. Click it for the menu panel.",
                "只显示应用标记，按菜单栏自身的颜色绘制。点击打开下拉面板。")
        case .hidden:
            L10n.t(
                "No menu-bar item. Reach Settings from the dock's or island's right-click menu, or by opening QuotaBar again.",
                "菜单栏不显示任何图标。可从停靠条或刘海岛的右键菜单打开设置，或再次打开 QuotaBar。")
        }
    }
}

/// Shows each style as its own glyph at a mid level, so the choice is made on
/// what it will actually look like in the menu bar; the bars and rings with
/// the providers picked for them.
struct MenuBarStylePicker: View {
    let selection: MenuBarStyle
    let mode: MeterMode
    var figures: [Double?] = []
    let onSelect: (MenuBarStyle) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: Design.space2), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: Design.space2) {
            ForEach(MenuBarStyle.allCases) { style in
                Button {
                    onSelect(style)
                } label: {
                    VStack(spacing: Design.space1) {
                        // 34% used, so the glyph shows a partial reading
                        // rather than an empty or a full one.
                        Image(nsImage: MenuBarIcon.render(
                            reading: MeterReading(long: 34),
                            figures: style.showsSeveral ? sample : [],
                            style: style, mode: mode))
                            .frame(height: 22)
                        Text(style.displayName)
                            .font(.system(size: 10))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Design.space2)
                    .background(
                        RoundedRectangle(cornerRadius: Design.radiusTile, style: .continuous)
                            .fill(style == selection ? Design.accent : Design.surfaceStrong))
                    .foregroundStyle(style == selection ? Design.ink : Color.primary)
                }
                .buttonStyle(TileButtonStyle())
                .help(style.displayName)
            }
        }
    }

    /// As many meters as there are providers picked, at levels that tell
    /// them apart even before the first reading.
    private var sample: [Double?] {
        let levels: [Double] = [34, 72, 8]
        return Array(levels.prefix(max(1, figures.count))).map { $0 }
    }
}

/// The providers the bars or rings stand for: each one on is a chip, the
/// picked ones lit with their place in the stack, up to three.
struct MenuBarProviderPicker: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        let picked = store.menuBarProviders
        WrapLayout(spacing: Design.space1) {
            ForEach(store.displayProviders(store.enabled), id: \.self) { id in
                let place = picked.firstIndex(of: id)
                Button {
                    store.toggleMenuBarProvider(id)
                } label: {
                    HStack(spacing: 4) {
                        if let place {
                            Text("\(place + 1)")
                                .font(.system(size: 9, weight: .bold).monospacedDigit())
                        }
                        ProviderGlyph(id: id, size: 12, ink: place != nil)
                        Text(id.displayName)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(place != nil ? Design.accent : Design.surfaceStrong))
                    .foregroundStyle(place != nil ? Design.ink : Color.primary)
                    .opacity(place == nil && picked.count >= MenuBarStyle.maxProviders ? 0.45 : 1)
                }
                .buttonStyle(TileButtonStyle())
                .help(id.displayName)
            }
        }
    }
}

/// Lays its children out in rows, starting a new row when the next one
/// would not fit, right-aligned like the controls beside it.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.maxX - row.width
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
