import AppKit
import SwiftUI
import QuotaCore

/// Renders the dynamic menu-bar icon in the user-selected style.
/// Template (monochrome) normally; tinted orange/red while an alert is active.
enum MenuBarIcon {
    /// `percent` is always the *used* figure — the alert level is derived from
    /// it upstream. `mode` decides whether the glyph fills with that or with
    /// what is left; the tint is unaffected either way.
    /// Convenience for callers with a single figure (previews, settings).
    /// The app's own mark — the three bars off the icon, without the green
    /// tile — as a template, so the bar draws it in its own ink, white on
    /// dark and black on light, the way every system item is drawn.
    /// openusage's text strip: each provider's mark and its figure, drawn
    /// as a template so the menu bar inks it for light and dark.
    @MainActor
    static func strip(_ items: [(id: ProviderID, percent: Double?)]) -> NSImage? {
        guard !items.isEmpty else { return nil }
        let view = HStack(spacing: 7) {
            ForEach(items, id: \.id) { item in
                HStack(spacing: 3) {
                    ProviderGlyph(id: item.id, size: 13, tint: .black)
                    Text(item.percent.map(QuotaFormat.percent) ?? "—")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.black)
                }
            }
        }
        .padding(.horizontal, 1)
        .frame(height: 18)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cgImage = renderer.cgImage else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width) / 2, height: CGFloat(cgImage.height) / 2))
        image.isTemplate = true
        return image
    }

    static func appMark() -> NSImage {
        if let url = ProviderGlyph.markURL(named: "quotabar-mark"), let image = NSImage(contentsOf: url) {
            image.isTemplate = true
            image.size = NSSize(width: 16, height: 16)
            return image
        }
        let fallback = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "QuotaBar")
            ?? NSImage()
        fallback.isTemplate = true
        return fallback
    }

    static func render(
        percent: Double?,
        style: MenuBarStyle,
        level: AlertLevel = .none,
        mode: MeterMode = .remaining) -> NSImage
    {
        render(
            reading: MeterReading(long: percent),
            style: style,
            level: level,
            mode: mode)
    }

    /// `figures` are the used percentages of the providers picked for the
    /// menu bar, for the bars and rings; with none, they draw the headline.
    static func render(
        reading: MeterReading,
        figures: [Double?] = [],
        style: MenuBarStyle,
        level: AlertLevel = .none,
        mode: MeterMode = .remaining) -> NSImage
    {
        let ink: NSColor = level.hex.map { NSColor(hex: $0) } ?? .black
        let trackInk = ink.withAlphaComponent(0.35)
        // No reading at all stays empty in both modes: a full bar would claim
        // the quota is untouched when we simply do not know.
        let shown = reading.headline.map { mode.shownPercent(fromUsed: $0) }
        let several = (figures.isEmpty ? [reading.headline] : Array(figures.prefix(MenuBarStyle.maxProviders)))
            .map { $0.map { mode.shownPercent(fromUsed: $0) } }
        let image: NSImage
        switch style {
        case .ring: image = renderRings([shown], ink: ink, track: trackInk)
        case .rings: image = renderRings(several, ink: ink, track: trackInk)
        case .bars: image = renderBars(several, ink: ink, track: trackInk)
        case .percent: image = renderPercent(shown, ink: ink)
        }
        image.isTemplate = level == .none
        return image
    }

    private static func fraction(_ percent: Double?) -> CGFloat {
        guard let percent else { return 0 }
        return CGFloat(min(max(percent, 0), 100) / 100)
    }

    // MARK: 圆环 — rings starting at 12 o'clock, one inside the next

    /// One ring is the classic ring; two or three nest, the first provider
    /// outermost, thinner as there are more so each still reads.
    private static func renderRings(_ values: [Double?], ink: NSColor, track: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 22, height: 22), flipped: false) { _ in
            let center = NSPoint(x: 11, y: 11)
            let (radii, width): ([CGFloat], CGFloat) = switch values.count {
            case 0, 1: ([7.5], 3)
            case 2: ([8.4, 4.6], 2.4)
            default: ([9, 6, 3], 2)
            }
            for (index, value) in values.prefix(radii.count).enumerated() {
                let radius = radii[index]
                let trackPath = NSBezierPath()
                trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
                trackPath.lineWidth = width
                track.setStroke()
                trackPath.stroke()

                guard let value else { continue }
                let sweep = 360 * fraction(value)
                guard sweep > 1 else { continue }
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
                arc.lineWidth = width
                arc.lineCapStyle = .round
                ink.setStroke()
                arc.stroke()
            }
            return true
        }
    }

    // MARK: 数据条 — the app's mark: capsules stacked, filled left to right

    private static func renderBars(_ values: [Double?], ink: NSColor, track: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 20, height: 22), flipped: false) { _ in
            let count = max(values.count, 1)
            let height: CGFloat = count == 1 ? 5 : count == 2 ? 4.5 : 3.6
            let gap: CGFloat = count == 3 ? 2.3 : 3
            let total = height * CGFloat(count) + gap * CGFloat(count - 1)
            var y = 11 + total / 2 - height
            for value in values {
                let lane = NSRect(x: 1, y: y, width: 18, height: height)
                track.setFill()
                NSBezierPath(roundedRect: lane, xRadius: height / 2, yRadius: height / 2).fill()
                if let value, value > 0 {
                    var filled = lane
                    filled.size.width = max(height, lane.width * fraction(value))
                    ink.setFill()
                    NSBezierPath(roundedRect: filled, xRadius: height / 2, yRadius: height / 2).fill()
                }
                y -= height + gap
            }
            return true
        }
    }

    // MARK: 数字 — monospaced percent text

    private static func renderPercent(_ percent: Double?, ink: NSColor) -> NSImage {
        let text = percent.map(QuotaFormat.percent) ?? "--"
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: ink,
            ])
        let textSize = attributed.size()
        let size = NSSize(width: max(20, ceil(textSize.width) + 2), height: 22)
        return NSImage(size: size, flipped: false) { _ in
            attributed.draw(at: NSPoint(
                x: (size.width - textSize.width) / 2,
                y: (size.height - textSize.height) / 2))
            return true
        }
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}

/// Brand logo (thesvg) with SF Symbol fallback.
///
/// Several brand marks ship as a neutral flat colour — Kimi, z.ai and
/// OpenCode are black; Cursor, Grok and Manus are white. Drawn as-is, each of
/// them disappears against one of the two appearances. Monochrome marks are
/// therefore detected and drawn as templates so they take the foreground
/// colour; coloured marks (Codex, Claude, Gemini, DeepSeek, MiniMax) keep theirs.
struct ProviderGlyph: View {
    let id: ProviderID
    var size: CGFloat = 18
    /// Renders the logo as a solid ink silhouette (for selected tiles on accent background).
    var ink: Bool = false
    /// Forces the colour of a monochrome mark.
    ///
    /// Needed wherever the background is not the window's own: the always-dark
    /// surfaces (dock, widget, island) resolve `Color.primary` against the
    /// system appearance, which in light mode is black — and the black marks
    /// (Cursor, OpenCode, z.ai, Kimi) then vanish into a black panel.
    var tint: Color?
    /// `size` is for the drawn mark, not the image's box: a mark that leaves
    /// room round itself in its file is drawn larger to make up for it, so it
    /// stands as big as its neighbours. The artwork itself is not touched.
    var fitsDrawing = false

    private var monochromeColour: Color {
        if let tint { return tint }
        return ink ? Design.ink : Color.primary
    }

    /// The box to draw an image in so its visible part comes out at `size`.
    private func box(_ logo: Logo) -> CGFloat {
        fitsDrawing ? size / max(logo.fill, 0.5) : size
    }

    var body: some View {
        Group {
            content
        }
        // The larger box is centred on the one the caller laid out.
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var content: some View {
        if tint != nil, let mark = Self.logo(for: id, dark: true) {
            // A mark cut for black surfaces — Kimi's white K without the
            // black tile it ships on, which on a black strip left a mark half
            // the size of its neighbours'. Drawn as-is: it already carries the
            // colours it needs against black.
            Image(nsImage: mark.image)
                .resizable()
                .scaledToFit()
                .frame(width: box(mark), height: box(mark))
        } else if let logo = Self.logo(for: id) {
            if logo.isMonochrome {
                Image(nsImage: logo.image)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: box(logo), height: box(logo))
                    .foregroundStyle(monochromeColour)
            } else {
                Image(nsImage: logo.image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: box(logo), height: box(logo))
                    .saturation(ink ? 0 : 1)
                    .brightness(ink ? -1 : 0)
            }
        } else {
            Image(systemName: id.symbolName)
                .font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(monochromeColour)
        }
    }

    struct Logo {
        let image: NSImage
        let isMonochrome: Bool
        /// How much of the image's longer side the visible mark spans, 0…1.
        let fill: CGFloat
    }

    /// `dark`: the `<id>-dark.png` variant, present only for marks whose
    /// shipping form does not survive a black background; nil otherwise.
    static func logo(for id: ProviderID, dark: Bool = false) -> Logo? {
        let key = "\(id.rawValue)\(dark ? "-dark" : "")"
        if let cached = Self.cache[key] { return cached }
        guard let url = Self.logoURL(for: id, dark: dark), let image = NSImage(contentsOf: url) else {
            return nil
        }
        let logo = Logo(image: image, isMonochrome: Self.isMonochrome(image), fill: Self.fill(image))
        Self.cache[key] = logo
        return logo
    }

    /// The share of the image's longer side that its opaque pixels span.
    private static func fill(_ image: NSImage) -> CGFloat {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0
        else { return 1 }
        var minX = bitmap.pixelsWide, minY = bitmap.pixelsHigh, maxX = -1, maxY = -1
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let alpha = bitmap.colorAt(x: x, y: y)?.alphaComponent, alpha > 0.1 else { continue }
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return 1 }
        let span = CGFloat(max(maxX - minX + 1, maxY - minY + 1))
        return min(1, span / CGFloat(max(bitmap.pixelsWide, bitmap.pixelsHigh)))
    }

    /// True when every visible pixel is (near-)unsaturated — i.e. the mark
    /// carries no brand colour of its own and is safe to recolour.
    private static func isMonochrome(_ image: NSImage) -> Bool {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff)
        else { return false }
        let step = max(1, min(bitmap.pixelsWide, bitmap.pixelsHigh) / 24)
        var sampled = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: step) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: step) {
                guard let color = bitmap.colorAt(x: x, y: y),
                      let rgb = color.usingColorSpace(.sRGB),
                      rgb.alphaComponent > 0.5
                else { continue }
                sampled += 1
                if !LogoTone.isNeutral(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent) {
                    return false
                }
            }
        }
        return sampled > 0
    }

    private static var cache: [String: Logo] = [:]

    /// Looks in the packaged app bundle first, then the SwiftPM resource bundle (dev runs).
    /// Never touches `Bundle.module`, whose generated accessor traps when the bundle is absent.
    static func logoURL(for id: ProviderID, dark: Bool = false) -> URL? {
        markURL(named: "\(id.rawValue)\(dark ? "-dark" : "")")
    }

    /// Any file in the logos folder, by name without extension.
    static func markURL(named name: String) -> URL? {
        let fileName = "\(name).png"
        let fm = FileManager.default
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("logos/\(fileName)"))
        }
        // The dev loop runs the bare binary beside SwiftPM's resource bundle.
        // Older toolchains lay that bundle out flat; the current one nests it
        // in Contents/Resources like any macOS bundle, and without that path
        // every mark fell back to its SF Symbol and the copied-image footer
        // lost its icon — in dev builds and the renders made from them only.
        let resourceBundle = Bundle.main.bundleURL.appendingPathComponent("QuotaBar_QuotaBar.bundle")
        candidates.append(resourceBundle.appendingPathComponent("logos/\(fileName)"))
        candidates.append(resourceBundle.appendingPathComponent("Contents/Resources/logos/\(fileName)"))
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }
}
