import AppKit
import SwiftUI
import UniformTypeIdentifiers
import QuotaCore

// MARK: - The figures

/// One day's AI use as a till receipt: each CLI with its models, the totals,
/// and where every limit stands. Read from the same local logs and cards as
/// the rest of the panel, frozen at the moment it is printed.
struct ReceiptData: Equatable {
    struct Line: Equatable, Identifiable {
        let name: String
        let tokens: Int
        let usd: Double
        var models: [Line] = []
        var id: String { name }
    }

    struct Quota: Equatable, Identifiable {
        let name: String
        let window: String
        let percent: Double
        var id: String { name + window }
    }

    let day: Date
    let printedAt: Date
    let lines: [Line]
    let tokens: Int
    let usd: Double
    let quotas: [Quota]

    /// Four models a CLI at most; the rest fold into one line.
    static let modelsShown = 4

    @MainActor
    static func make(store: UsageStore, period: SpendPeriod, now: Date = .now) -> ReceiptData {
        let spend = store.cost.spend(period)
        let counting = store.experience.tokenCounting
        let lines = CostSource.allCases.compactMap { source -> Line? in
            let usd = spend.bySource[source] ?? 0
            let tokens = spend.tokens(from: source, counting)
            guard usd > 0 || tokens > 0 else { return nil }
            let models = spend.models.filter { $0.source == source }
            var rows = models.prefix(modelsShown).map {
                Line(name: shortModel($0.model), tokens: counting == .all ? $0.tokens : $0.billableTokens, usd: $0.usd)
            }
            let rest = models.dropFirst(modelsShown)
            if !rest.isEmpty {
                rows.append(Line(
                    name: L10n.t("\(rest.count) more", "其余 \(rest.count) 个"),
                    tokens: rest.reduce(0) { $0 + (counting == .all ? $1.tokens : $1.billableTokens) },
                    usd: rest.reduce(0) { $0 + $1.usd }))
            }
            return Line(name: source.displayName, tokens: tokens, usd: usd, models: rows)
        }
        .sorted { $0.usd == $1.usd ? $0.tokens > $1.tokens : $0.usd > $1.usd }

        let quotas = store.panelProviders.compactMap { id -> Quota? in
            guard let window = store.headlineWindow(for: id), let percent = window.usedPercent else { return nil }
            let title = window.scope.map { scope in
                window.title.localizedCaseInsensitiveContains(scope) ? window.title : "\(scope) \(window.title)"
            } ?? window.title
            return Quota(name: id.displayName, window: title, percent: percent)
        }

        let day = period == .yesterday
            ? Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
            : now
        return ReceiptData(
            day: day, printedAt: now, lines: lines,
            tokens: spend.tokens(counting), usd: spend.usd, quotas: quotas)
    }

    /// `claude-fable-5-2-20261101` → `claude-fable-5-2`: the build date only
    /// widens the line.
    static func shortModel(_ model: String) -> String {
        model.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
    }

    /// "2026-12-05 周六", in this Mac's time zone.
    var dayLine: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: day) + " " + day.formatted(.dateTime.weekday(.abbreviated))
    }

    var number: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmm"
        return format.string(from: printedAt)
    }
}

// MARK: - The paper

enum ReceiptStyle {
    static let width: CGFloat = 300
    static let paper = Color(hex: "FBF9F4")
    static let ink = Color(hex: "1C1C1E")
    static let tooth: CGFloat = 6

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

struct ReceiptPaper: View {
    let data: ReceiptData

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            rule
            items
            rule
            totals
            if !data.quotas.isEmpty {
                rule
                quotas
            }
            rule
            footer
        }
        .font(ReceiptStyle.mono(11))
        .foregroundStyle(ReceiptStyle.ink)
        .padding(.horizontal, 20)
        .padding(.vertical, 22 + ReceiptStyle.tooth)
        .frame(width: ReceiptStyle.width)
        .background(ReceiptStyle.paper)
        .clipShape(TornEdges(tooth: ReceiptStyle.tooth))
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text("QUOTABAR")
                .font(ReceiptStyle.mono(17, .bold))
                .tracking(4)
            Text(data.dayLine)
                .font(ReceiptStyle.mono(11))
            Text(data.printedAt.formatted(date: .omitted, time: .shortened))
                .font(ReceiptStyle.mono(11))
                .opacity(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    private var items: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
            GridRow {
                Text(L10n.t("ITEM", "项目"))
                Text("TOKENS").gridColumnAlignment(.trailing)
                Text(L10n.t("AMOUNT", "金额")).gridColumnAlignment(.trailing)
            }
            .font(ReceiptStyle.mono(10, .semibold))
            .opacity(0.55)
            if data.lines.isEmpty {
                GridRow {
                    Text("—")
                    Text("0")
                    Text(QuotaFormat.money(0))
                }
            }
            ForEach(data.lines) { line in
                GridRow {
                    Text(line.name).fontWeight(.bold).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(QuotaFormat.compact(line.tokens)).fontWeight(.bold)
                    Text(QuotaFormat.money(line.usd)).fontWeight(.bold)
                }
                ForEach(line.models) { model in
                    GridRow {
                        Text("  " + model.name).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(QuotaFormat.compact(model.tokens))
                        Text(QuotaFormat.money(model.usd))
                    }
                    .opacity(0.72)
                }
            }
        }
    }

    private var totals: some View {
        VStack(spacing: 6) {
            row("TOKENS", data.tokens.formatted())
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.t("TOTAL", "合计")).font(ReceiptStyle.mono(15, .bold))
                Spacer(minLength: 8)
                Text(QuotaFormat.money(data.usd)).font(ReceiptStyle.mono(20, .bold))
            }
        }
    }

    private var quotas: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.t("LIMITS", "额度"))
                .font(ReceiptStyle.mono(10, .semibold))
                .opacity(0.55)
            ForEach(data.quotas) { quota in
                HStack(spacing: 6) {
                    Text(quota.name).fontWeight(.semibold).lineLimit(1)
                    Text(quota.window).opacity(0.6).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(QuotaFormat.percent(quota.percent))
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            Barcode(seed: data.number)
                .frame(height: 34)
            Text("No. \(data.number)")
                .font(ReceiptStyle.mono(9))
                .opacity(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    private var rule: some View {
        DashedRule()
            .stroke(ReceiptStyle.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .frame(height: 1)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            Text(value)
        }
    }
}

struct DashedRule: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// Paper torn off a roll: saw teeth along the top and the bottom.
struct TornEdges: Shape {
    var tooth: CGFloat

    func path(in rect: CGRect) -> Path {
        let count = max(1, Int((rect.width / (tooth * 2)).rounded()))
        let step = rect.width / CGFloat(count)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + tooth))
        for index in 0..<count {
            let x = rect.minX + CGFloat(index) * step
            path.addLine(to: CGPoint(x: x + step / 2, y: rect.minY))
            path.addLine(to: CGPoint(x: x + step, y: rect.minY + tooth))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - tooth))
        for index in (0..<count).reversed() {
            let x = rect.minX + CGFloat(index) * step
            path.addLine(to: CGPoint(x: x + step / 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY - tooth))
        }
        path.closeSubpath()
        return path
    }
}

/// Bars drawn from the receipt's number, the same number the same bars.
struct Barcode: View {
    let seed: String

    var body: some View {
        Canvas { context, size in
            var state: UInt64 = seed.utf8.reduce(1469598103934665603) { ($0 ^ UInt64($1)) &* 1099511628211 }
            var x: CGFloat = 0
            var dark = true
            while x < size.width {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let width = CGFloat(1 + Int((state >> 33) % 3))
                if dark {
                    context.fill(Path(CGRect(x: x, y: 0, width: min(width, size.width - x), height: size.height)),
                                 with: .color(ReceiptStyle.ink))
                }
                x += width
                dark.toggle()
            }
        }
    }
}

// MARK: - The printer

private struct PaperHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ReceiptStudioView: View {
    @ObservedObject var store: UsageStore
    @State private var period: SpendPeriod = .today
    @State private var data: ReceiptData?
    @State private var paperHeight: CGFloat = 0
    @State private var fed: CGFloat = 0
    @State private var printing: Task<Void, Never>?

    /// Paper comes out a line at a time, the way a thermal head steps it.
    private static let line: CGFloat = 14
    private static let stepPause: Duration = .milliseconds(55)

    private var ready: Bool { store.logsReady || store.cost.hasData }

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            Divider()
            ScrollView {
                printer
                    .padding(.top, 24)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 460, minHeight: 520)
        .onAppear { if ready { print() } }
        .onChange(of: ready) { _, isReady in if isReady && data == nil { print() } }
        .onChange(of: period) { _, _ in print() }
        .onDisappear { printing?.cancel() }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Picker("", selection: $period) {
                Text(SpendPeriod.today.displayName(windowDays: store.cost.windowDays)).tag(SpendPeriod.today)
                Text(SpendPeriod.yesterday.displayName(windowDays: store.cost.windowDays)).tag(SpendPeriod.yesterday)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 8)
            Button { print() } label: {
                Label(L10n.t("Print Again", "重新打印"), systemImage: "arrow.clockwise")
            }
            .disabled(!ready)
            Button { copy() } label: {
                Label(L10n.t("Copy Image", "复制图片"), systemImage: "doc.on.doc")
            }
            .disabled(data == nil)
            Button { save() } label: {
                Label(L10n.t("Save PNG", "存为 PNG"), systemImage: "square.and.arrow.down")
            }
            .disabled(data == nil)
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.regular)
    }

    private var printer: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if let data {
                    ReceiptPaper(data: data)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: PaperHeightKey.self, value: proxy.size.height)
                        })
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                        .offset(y: paperHeight - fed)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.top, 40)
                }
            }
            .frame(width: ReceiptStyle.width + 24, height: max(paperHeight, data == nil ? 120 : 0), alignment: .top)
            .clipped()
            slot
        }
        .onPreferenceChange(PaperHeightKey.self) { height in
            let grew = height != paperHeight
            paperHeight = height
            // New figures under a receipt already out: shown at once.
            if grew && printing == nil { fed = height }
        }
    }

    /// The mouth of the printer the paper rises out of.
    private var slot: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(hex: "2C2C2E"))
            Capsule()
                .fill(Color.black)
                .frame(width: ReceiptStyle.width + 8, height: 4)
        }
        .frame(width: ReceiptStyle.width + 40, height: 22)
    }

    private func print() {
        printing?.cancel()
        data = ReceiptData.make(store: store, period: period)
        fed = 0
        guard !Motion.reduced else {
            printing = nil
            DispatchQueue.main.async { fed = paperHeight }
            return
        }
        printing = Task { @MainActor in
            // One pass of layout first, so the paper's height is known.
            try? await Task.sleep(for: .milliseconds(60))
            while !Task.isCancelled, fed < paperHeight {
                withAnimation(.linear(duration: 0.045)) {
                    fed = min(paperHeight, fed + Self.line)
                }
                try? await Task.sleep(for: Self.stepPause)
            }
            guard !Task.isCancelled else { return }
            fed = paperHeight
            printing = nil
        }
    }

    private func copy() {
        guard let data else { return }
        if CardImageExporter.copy(ReceiptPaper(data: data)) {
            store.flashNotice(L10n.t("Copied to clipboard", "已复制到剪贴板"))
        }
    }

    private func save() {
        guard let data, let image = CardImageExporter.image(ReceiptPaper(data: data)),
              let png = CardImageExporter.pngData(image)
        else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "QuotaBar-\(L10n.t("receipt", "小票"))-\(data.number).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url) } catch { NSSound.beep() }
    }
}

@MainActor
enum ReceiptStudio {
    private static var window: NSWindow?

    static func open(store: UsageStore) {
        MenuPanelController.shared.close()
        Task { await store.refreshCostNow() }
        let window = self.window ?? {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false)
            window.title = L10n.t("Receipt", "小票")
            window.isReleasedWhenClosed = false
            window.center()
            return window
        }()
        // A fresh view each time: it prints on appearing.
        window.contentView = NSHostingView(rootView: ReceiptStudioView(store: store))
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
