import AppKit
import CoreImage.CIFilterBuiltins
import CoreText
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
        /// A file in the logos folder, printed in black before the name.
        var logo: String? = nil
        var models: [Line] = []
        var id: String { name }
    }

    struct Quota: Equatable, Identifiable {
        struct Window: Equatable, Identifiable {
            let title: String
            let percent: Double
            var id: String { title }
        }

        let name: String
        var logo: String? = nil
        let windows: [Window]
        var id: String { name }
    }

    let period: SpendPeriod
    /// One CLI on its own, or every one when nil.
    let source: CostSource?
    let windowDays: Int
    let day: Date
    let printedAt: Date
    let lines: [Line]
    let tokens: Int
    let usd: Double
    let quotas: [Quota]

    @MainActor
    static func make(store: UsageStore, period: SpendPeriod, source only: CostSource? = nil, now: Date = .now) -> ReceiptData {
        let spend = store.cost.spend(period)
        let counting = store.experience.tokenCounting
        let lines = CostSource.allCases.filter { only == nil || $0 == only }.compactMap { source -> Line? in
            let usd = spend.bySource[source] ?? 0
            let tokens = spend.tokens(from: source, counting)
            guard usd > 0 || tokens > 0 else { return nil }
            // Every model, none folded away: a receipt is the itemised list.
            let rows = spend.models.filter { $0.source == source }.map {
                Line(name: shortModel($0.model), tokens: counting == .all ? $0.tokens : $0.billableTokens, usd: $0.usd)
            }
            return Line(name: source.displayName, tokens: tokens, usd: usd, logo: logo(for: source), models: rows)
        }
        .sorted { $0.usd == $1.usd ? $0.tokens > $1.tokens : $0.usd > $1.usd }

        // Every limit each card shows, not only its headline one.
        let providers = only.map { [provider(for: $0)] } ?? store.panelProviders
        let quotas = providers.compactMap { id -> Quota? in
            let windows = (store.displayPhase(for: id)?.snapshot?.windows ?? []).compactMap { window -> Quota.Window? in
                guard !window.extra, let percent = window.usedPercent else { return nil }
                let title = window.scope.map { scope in
                    window.title.localizedCaseInsensitiveContains(scope) ? window.title : "\(scope) \(window.title)"
                } ?? window.title
                return Quota.Window(title: title, percent: percent)
            }
            guard !windows.isEmpty else { return nil }
            return Quota(name: id.displayName, logo: logo(for: id), windows: windows)
        }

        let day = period == .yesterday
            ? Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
            : now
        return ReceiptData(
            period: period, source: only, windowDays: store.cost.windowDays, day: day, printedAt: now, lines: lines,
            tokens: only.map { spend.tokens(from: $0, counting) } ?? spend.tokens(counting),
            usd: only.map { spend.bySource[$0] ?? 0 } ?? spend.usd, quotas: quotas)
    }

    /// `claude-fable-5-2-20261101` → `claude-fable-5-2`: the build date only
    /// widens the line.
    static func shortModel(_ model: String) -> String {
        model.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
    }

    static func provider(for source: CostSource) -> ProviderID {
        switch source {
        case .claudeCode: .claude
        case .codexCLI: .codex
        case .openCode: .opencodeGo
        case .antigravity: .antigravity
        }
    }

    static func logo(for source: CostSource) -> String {
        switch source {
        case .claudeCode: "claude"
        case .codexCLI: "codex"
        case .openCode: "opencode-go"
        case .antigravity: "antigravity"
        }
    }

    /// The mark a card shows, the dark variant where the light one is a
    /// filled tile that would print as a black square.
    static func logo(for id: ProviderID) -> String? {
        if ProviderGlyph.markURL(named: "\(id.rawValue)-dark") != nil { return "\(id.rawValue)-dark" }
        return ProviderGlyph.markURL(named: id.rawValue) != nil ? id.rawValue : nil
    }

    /// One line, in this Mac's time zone: today to the minute, yesterday its
    /// date, the rolling window its first and last day.
    var dayLine: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        switch period {
        case .today:
            format.dateFormat = "yyyy-MM-dd HH:mm"
            return format.string(from: printedAt)
        case .yesterday:
            return format.string(from: day)
        case .window:
            let first = Calendar.current.date(byAdding: .day, value: -(windowDays - 1), to: printedAt) ?? printedAt
            return format.string(from: first) + " – " + format.string(from: printedAt)
        }
    }

    private var digits: Int { Int(number.filter(\.isNumber).suffix(4)) ?? 0 }

    var table: Int { 1 + digits % 24 }

    private var days: Int { period == .window ? max(1, windowDays) : 1 }

    var flight: String { "QB" + String(number.filter(\.isNumber).suffix(4)) }

    /// Three letters for the CLI flown to, airport style.
    var destinationCode: String {
        switch source {
        case .claudeCode: "CLD"
        case .codexCLI: "CDX"
        case .openCode: "OPC"
        case .antigravity: "AGY"
        case nil: "AGI"
        }
    }

    /// The cabin the day's spend buys.
    var cabin: String {
        let perDay = usd / Double(days)
        if perDay >= 100 { return L10n.t("First", "头等舱") }
        if perDay >= 20 { return L10n.t("Business", "商务舱") }
        return L10n.t("Economy", "经济舱")
    }

    /// Nothing spent in the period: there is nothing to itemise, so no
    /// receipt comes out at all.
    var isEmpty: Bool { usd <= 0 && tokens == 0 }

    /// What the printer says instead of printing an empty receipt.
    var emptyNotice: String {
        let who = source.map { $0.displayName + " " } ?? ""
        switch period {
        case .today: return L10n.t("No \(who)spend today yet — nothing to print", "\(who)今天还没有消费，打不出小票")
        case .yesterday: return L10n.t("No \(who)spend yesterday — nothing to print", "\(who)昨天没有消费，打不出小票")
        case .window: return L10n.t("No \(who)spend in \(windowDays) days — nothing to print", "\(who)近 \(windowDays) 天没有消费，打不出小票")
        }
    }

    /// The stamp the figures earn: the rarest feat first.
    var autoStamp: StampFace {
        let models = lines.reduce(0) { $0 + $1.models.count }
        let hour = Calendar.current.component(.hour, from: printedAt)
        if tokens >= 1_000_000_000 { return StampFace(text: L10n.t("BILLION CLUB", "十亿俱乐部"), shape: .round) }
        if quotas.contains(where: { $0.windows.contains { $0.percent >= 90 } }) {
            return StampFace(text: L10n.t("SQUEEZED DRY", "额度榨干"), shape: .square)
        }
        if period == .today && hour < 5 { return StampFace(text: L10n.t("3 AM CODE", "凌晨三点的代码"), shape: .oval) }
        if models >= 5 { return StampFace(text: L10n.t("MODEL HOPPER", "雨露均沾"), shape: .square) }
        if models == 1 { return StampFace(text: L10n.t("ONE AND ONLY", "专一用户"), shape: .square) }
        let crown = period == .window ? L10n.t("KING OF THE MONTH", "本月之王") : L10n.t("KING OF THE DAY", "本日之王")
        return StampFace(text: crown, shape: .round, sub: lines.first?.name)
    }

    var stampDate: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy.MM.dd"
        return format.string(from: day)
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
    static let warm = Color(hex: "EEE5D1")
    static let tooth: CGFloat = 6
    static let site = "https://quota.bar"

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Model ids, in OpenMono: they are all Latin, and it is the face they
    /// read best in. Falls back to the system mono where it is missing.
    static func model(_ size: CGFloat) -> Font {
        ReceiptFonts.register()
        return .custom("OpenMono", size: size)
    }
}

/// OpenMono ships in `Resources/fonts`, which `ATSApplicationFontsPath`
/// registers for the app bundle. The bare dev binary has no bundle to read
/// it from, so it is registered here by hand from SwiftPM's resource folder.
enum ReceiptFonts {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var done = false

    static func register() {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return }
        guard NSFontManager.shared.availableMembers(ofFontFamily: "OpenMono") == nil else { return }
        let roots = [Bundle.main.resourceURL, Bundle.main.executableURL?.deletingLastPathComponent()].compactMap { $0 }
        for root in roots {
            for folder in ["fonts", "QuotaBar_QuotaBar.bundle/fonts", "QuotaBar_QuotaBar.bundle/Contents/Resources/fonts"] {
                let url = root.appendingPathComponent(folder).appendingPathComponent("OpenMono-Regular.ttf")
                if FileManager.default.fileExists(atPath: url.path) {
                    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
                    return
                }
            }
        }
    }
}

/// What a stamp says and the shape of the rubber it is cut on.
struct StampFace: Equatable {
    enum Shape { case round, bar, oval, square }

    let text: String
    let shape: Shape
    /// Under the words in place of the date.
    var sub: String? = nil
}

/// The rubber stamp across the totals: none, one picked to suit the
/// receipt's figures, or one of the owner's choosing.
enum ReceiptStampKind: String, CaseIterable, Identifiable {
    case none
    case auto
    case muncher
    case humanGPU
    case foreman
    case promptChief
    case supervisor
    case billionClub
    case absolutelyRight
    case lgtm
    case shipIt
    case itWorks
    case vibeCoded
    case hallucination
    case contextFull
    case rateLimited
    case thinking
    case writtenByAI

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: L10n.t("No stamp", "不盖章")
        case .auto: L10n.t("Auto", "自动")
        default: face(for: nil)?.text ?? rawValue
        }
    }

    /// `data` decides the automatic stamp; the rest say the same every time.
    func face(for data: ReceiptData?) -> StampFace? {
        switch self {
        case .none: nil
        case .auto: data?.autoStamp
        case .muncher: StampFace(text: L10n.t("TOKEN MUNCHER", "Token 吞金兽"), shape: .round)
        case .humanGPU: StampFace(text: L10n.t("HUMAN GPU", "人形 GPU"), shape: .round)
        case .foreman: StampFace(text: L10n.t("AGENT FOREMAN", "AI 包工头"), shape: .round)
        case .promptChief: StampFace(text: L10n.t("CHIEF PROMPT OFFICER", "首席提示词官"), shape: .round)
        case .supervisor: StampFace(text: L10n.t("CYBER SUPERVISOR", "赛博监工"), shape: .round)
        case .billionClub: StampFace(text: L10n.t("BILLION CLUB", "十亿俱乐部"), shape: .round)
        case .absolutelyRight: StampFace(text: L10n.t("YOU'RE ABSOLUTELY RIGHT", "你说得完全正确"), shape: .oval)
        case .lgtm: StampFace(text: "LGTM", shape: .bar)
        case .shipIt: StampFace(text: L10n.t("SHIP IT", "一把梭"), shape: .bar)
        case .itWorks: StampFace(text: L10n.t("IT WORKS", "能跑就行"), shape: .bar)
        case .vibeCoded: StampFace(text: L10n.t("VIBE CODED", "Vibe Coding 认证"), shape: .oval)
        case .hallucination: StampFace(text: L10n.t("HALLUCINATION VERIFIED", "幻觉已验证"), shape: .oval)
        case .contextFull: StampFace(text: L10n.t("CONTEXT FULL", "上下文已满"), shape: .bar)
        case .rateLimited: StampFace(text: L10n.t("429 RATE LIMITED", "已被限流 429"), shape: .bar)
        case .thinking: StampFace(text: L10n.t("THINKING…", "思考中…"), shape: .bar)
        case .writtenByAI: StampFace(text: L10n.t("WRITTEN BY AI", "代码都是 AI 写的"), shape: .oval)
        }
    }
}

/// The layouts a receipt can be printed in. The figures are the same in
/// each; only the dressing around them changes.
enum ReceiptTemplate: String, CaseIterable, Identifiable {
    case market
    case bistro
    case boarding
    case cinema

    var id: String { rawValue }

    /// Flying to, or showing, one CLI: no sense with several on the bill.
    var needsSingle: Bool { self == .boarding || self == .cinema }

    var title: String {
        switch self {
        case .market: L10n.t("Market", "超市")
        case .bistro: L10n.t("Bistro", "餐厅")
        case .boarding: L10n.t("Boarding", "登机牌")
        case .cinema: L10n.t("Cinema", "电影票")
        }
    }
}

struct ReceiptPaper: View {
    let data: ReceiptData
    /// The owner's name for themselves, printed under the date when set.
    var customer = ""
    var template: ReceiptTemplate = .market
    var stamp: ReceiptStampKind = .none
    /// Torn off the roll: teeth along the top as well as the bottom.
    var tornTop = true

    private var name: String { customer.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if template.needsSingle { perforation } else { rule }
            items
            rule
            totals
            if !data.quotas.isEmpty {
                rule
                quotas
            }
            if template == .cinema { perforation } else { rule }
            footer
        }
        .font(ReceiptStyle.mono(11))
        .foregroundStyle(ReceiptStyle.ink)
        .padding(.horizontal, 20)
        .padding(.vertical, 22 + ReceiptStyle.tooth)
        .frame(width: ReceiptStyle.width)
        .background(ThermalGround())
        .overlay(ThermalGrain(seed: data.number))
        .clipShape(TornEdges(tooth: ReceiptStyle.tooth, top: tornTop))
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        switch template {
        case .market: marketHeader
        case .bistro: bistroHeader
        case .boarding: boardingHeader
        case .cinema: cinemaHeader
        }
    }

    private var marketHeader: some View {
        VStack(spacing: 6) {
            ReceiptLogo(name: "quotabar-mark", side: 30)
            Text("QUOTABAR")
                .font(ReceiptStyle.mono(17, .bold))
                .tracking(4)
            Text(data.dayLine)
            if !name.isEmpty {
                field(L10n.t("CUSTOMER", "顾客"), name).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var bistroHeader: some View {
        VStack(spacing: 6) {
            ReceiptLogo(name: "quotabar-mark", side: 26)
            Text("QUOTABAR")
                .font(ReceiptStyle.mono(17, .bold))
                .tracking(4)
            Text("— BISTRO —")
                .font(ReceiptStyle.mono(10, .semibold))
                .tracking(3)
                .opacity(0.6)
            VStack(spacing: 4) {
                HStack {
                    field(L10n.t("TABLE", "台号"), String(format: "%02d", data.table))
                    Spacer(minLength: 16)
                    field(L10n.t("GUESTS", "人数"), "\(max(1, data.lines.count))")
                }
                field(L10n.t("DATE", "日期"), data.dayLine)
                if !name.isEmpty { field(L10n.t("CUSTOMER", "顾客"), name) }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }

    private var boardingHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ReceiptLogo(name: "quotabar-mark", side: 16)
                Text("QUOTABAR AIR").font(ReceiptStyle.mono(12, .bold)).tracking(2)
                Spacer(minLength: 8)
                Text(L10n.t("BOARDING PASS", "登机牌")).font(ReceiptStyle.mono(10, .semibold)).opacity(0.55)
            }
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("YOU").font(ReceiptStyle.mono(28, .bold))
                    Text(L10n.t("This Mac", "本机")).font(ReceiptStyle.mono(9)).opacity(0.55)
                }
                Spacer(minLength: 8)
                Image(systemName: "airplane").font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(data.destinationCode).font(ReceiptStyle.mono(28, .bold))
                    HStack(spacing: 4) {
                        if let logo = data.lines.first?.logo { ReceiptLogo(name: logo, side: 9) }
                        Text(data.source?.displayName ?? "—")
                    }
                    .font(ReceiptStyle.mono(9))
                    .opacity(0.7)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    cell(L10n.t("PASSENGER", "乘客"), name.isEmpty ? "—" : name)
                    cell(L10n.t("FLIGHT", "航班"), data.flight)
                }
                GridRow {
                    cell(L10n.t("DATE", "日期"), data.dayLine).gridCellColumns(2)
                }
                GridRow {
                    cell(L10n.t("CLASS", "舱位"), data.cabin)
                    cell(L10n.t("MILES", "里程"), QuotaFormat.compact(data.tokens))
                }
            }
        }
    }

    private var cinemaHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ReceiptLogo(name: "quotabar-mark", side: 16)
                Text("QUOTABAR CINEMA").font(ReceiptStyle.mono(12, .bold)).tracking(2)
                Spacer(minLength: 8)
                Text(L10n.t("ADMIT ONE", "电影票")).font(ReceiptStyle.mono(10, .semibold)).opacity(0.55)
            }
            Text(L10n.t("NOW SHOWING", "正在放映"))
                .font(ReceiptStyle.mono(9, .semibold))
                .tracking(2)
                .opacity(0.5)
                .padding(.top, 6)
            HStack(spacing: 8) {
                if let logo = data.lines.first?.logo { ReceiptLogo(name: logo, side: 20) }
                Text(data.source?.displayName ?? "—").font(ReceiptStyle.mono(22, .bold))
            }
            if let models = data.lines.first?.models, !models.isEmpty {
                Text(L10n.t("Starring ", "主演 ") + models.map(\.name).joined(separator: " · "))
                    .font(ReceiptStyle.model(10.5))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(0.65)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    cell(L10n.t("SHOWTIME", "场次"), data.dayLine).gridCellColumns(2)
                }
                GridRow {
                    cell(L10n.t("RUNTIME", "片长"), QuotaFormat.compact(data.tokens) + " tokens")
                    cell(L10n.t("PRICE", "票价"), QuotaFormat.money(data.usd))
                }
                if !name.isEmpty {
                    GridRow {
                        cell(L10n.t("GUEST", "观众"), name).gridCellColumns(2)
                    }
                }
            }
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Body

    private var items: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
            GridRow {
                Text(template == .bistro ? L10n.t("DISH", "菜品") : L10n.t("ITEM", "项目"))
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
                    HStack(spacing: 6) {
                        if let logo = line.logo { ReceiptLogo(name: logo, side: 12) }
                        Text(line.name).fontWeight(.bold).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(QuotaFormat.compact(line.tokens)).fontWeight(.bold)
                    Text(QuotaFormat.money(line.usd)).fontWeight(.bold)
                }
                ForEach(line.models) { model in
                    GridRow {
                        Text(model.name)
                            .font(ReceiptStyle.model(11.5))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 18)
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
            HStack {
                Text("TOKENS")
                Spacer(minLength: 8)
                Text(data.tokens.formatted())
            }
            if template == .bistro {
                HStack {
                    Text(L10n.t("SUBTOTAL", "小计"))
                    Spacer(minLength: 8)
                    Text(QuotaFormat.money(data.usd))
                }
                HStack {
                    Text(L10n.t("SERVICE 0%", "服务费 0%"))
                    Spacer(minLength: 8)
                    Text(QuotaFormat.money(0))
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.t("TOTAL", "合计")).font(ReceiptStyle.mono(15, .bold))
                Spacer(minLength: 8)
                Text(QuotaFormat.money(data.usd)).font(ReceiptStyle.mono(20, .bold))
            }
        }
        .overlay(alignment: .leading) {
            if let face = stamp.face(for: data) {
                ReceiptStamp(face: face, date: data.stampDate, seed: data.number)
                    .frame(width: 190)
                    .offset(y: -6)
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
                    if let logo = quota.logo { ReceiptLogo(name: logo, side: 12) }
                    Text(quota.name).fontWeight(.bold).lineLimit(1)
                }
                ForEach(quota.windows) { window in
                    HStack(alignment: .firstTextBaseline) {
                        Text(window.title).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(QuotaFormat.percent(window.percent))
                    }
                    .padding(.leading, 18)
                    .opacity(0.72)
                }
            }
        }
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        switch template {
        case .market, .boarding:
            VStack(spacing: 10) {
                Barcode(seed: data.number).frame(height: 34)
                site
            }
        case .bistro:
            VStack(spacing: 12) {
                Text(L10n.t("THANK YOU", "谢谢光临"))
                    .font(ReceiptStyle.mono(14, .bold))
                    .tracking(3)
                    .frame(maxWidth: .infinity)
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text(L10n.t("SIGN", "签名")).opacity(0.55)
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Rectangle().fill(ReceiptStyle.ink.opacity(0.45)).frame(height: 1)
                    }
                    .frame(height: 14)
                }
                site
            }
        case .cinema:
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("STUB", "副券")).font(ReceiptStyle.mono(10, .semibold)).opacity(0.55)
                    Text(data.source?.displayName ?? "—").fontWeight(.bold)
                    Text(QuotaFormat.money(data.usd))
                    Text("No. \(data.number)").font(ReceiptStyle.mono(9)).opacity(0.6)
                }
                Spacer(minLength: 8)
                QRMark(text: ReceiptStyle.site, side: 58)
            }
        }
    }

    /// The QR to the website and the receipt's number beside it.
    private var site: some View {
        HStack(spacing: 10) {
            QRMark(text: ReceiptStyle.site, side: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text("quota.bar").font(ReceiptStyle.mono(12, .bold))
                Text("No. \(data.number)").font(ReceiptStyle.mono(9)).opacity(0.6)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Pieces

    private func field(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).opacity(0.55)
            Spacer(minLength: 8)
            Text(value).fontWeight(.semibold).lineLimit(1)
        }
    }

    private func cell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(ReceiptStyle.mono(9, .semibold)).opacity(0.5)
            Text(value).font(ReceiptStyle.mono(12, .bold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where a ticket's stub tears away: a row of punched holes.
    private var perforation: some View {
        Canvas { context, size in
            var x: CGFloat = 2
            while x < size.width - 2 {
                context.stroke(Path(ellipseIn: CGRect(x: x, y: 0.5, width: 3, height: 3)),
                               with: .color(ReceiptStyle.ink.opacity(0.45)), lineWidth: 0.8)
                x += 7
            }
        }
        .frame(height: 4)
        .padding(.vertical, 2)
    }

    private var rule: some View {
        DashedRule()
            .stroke(ReceiptStyle.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .frame(height: 1)
    }

}

/// Thermal paper: warmer toward the edges of the roll.
struct ThermalGround: View {
    var body: some View {
        ZStack {
            ReceiptStyle.paper
            LinearGradient(stops: [
                .init(color: ReceiptStyle.warm, location: 0),
                .init(color: ReceiptStyle.warm.opacity(0), location: 0.14),
                .init(color: ReceiptStyle.warm.opacity(0), location: 0.86),
                .init(color: ReceiptStyle.warm, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
        }
    }
}

/// What a thermal head leaves: specks the ink missed, the odd fibre, and
/// faint bands where the head ran light. Seeded, so a receipt always
/// prints the same.
struct ThermalGrain: View {
    let seed: String
    /// Square points of paper per speck.
    var spread: CGFloat = 55
    var fibres = true

    var body: some View {
        Canvas { context, size in
            var random = SeededRandom(seed)
            let count = Int(size.width * size.height / spread)
            for _ in 0..<count {
                let x = random.unit() * size.width
                let y = random.unit() * size.height
                let radius = 0.3 + random.unit() * 0.7
                let dot = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                if !fibres || random.unit() < 0.78 {
                    context.fill(dot, with: .color(ReceiptStyle.paper.opacity(0.5 + random.unit() * 0.45)))
                } else {
                    context.fill(dot, with: .color(ReceiptStyle.ink.opacity(0.03 + random.unit() * 0.06)))
                }
            }
            guard fibres else { return }
            var y: CGFloat = 0
            while y < size.height {
                let height = 1 + random.unit() * 2
                if random.unit() < 0.16 {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: height)),
                                 with: .color(ReceiptStyle.paper.opacity(0.12 + random.unit() * 0.14)))
                }
                y += height + random.unit() * 7
            }
        }
        .allowsHitTesting(false)
    }
}

struct SeededRandom {
    private var state: UInt64

    init(_ seed: String) {
        state = seed.utf8.reduce(1469598103934665603) { ($0 ^ UInt64($1)) &* 1099511628211 }
    }

    mutating func unit() -> CGFloat {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return CGFloat(z >> 11) / CGFloat(1 << 53)
    }
}

/// A rubber stamp across the totals, in red ink worn at the edges.
struct ReceiptStamp: View {
    let face: StampFace
    let date: String
    let seed: String

    static let red = Color(hex: "C8362B")

    var body: some View {
        rubber
            .foregroundStyle(Self.red)
            .overlay(ThermalGrain(seed: seed + "stamp", spread: 9, fibres: false))
            .compositingGroup()
            .opacity(0.82)
            .rotationEffect(.degrees(angle))
            .allowsHitTesting(false)
    }

    private var angle: Double {
        switch face.shape {
        case .round: -10
        case .bar: -12
        case .oval: -8
        case .square: -6
        }
    }

    @ViewBuilder
    private var rubber: some View {
        switch face.shape {
        case .round: round
        case .bar: bar
        case .oval: oval
        case .square: square
        }
    }

    /// A seal: the words in the middle, the maker's name round the rim.
    private var round: some View {
        ZStack {
            Circle().strokeBorder(Self.red, lineWidth: 2.4)
            Circle().strokeBorder(Self.red, lineWidth: 0.8).padding(13)
            RingText(text: "QUOTABAR · CERTIFIED AI SPENDER · ", radius: 39, size: 6.5)
            VStack(spacing: 2) {
                Image(systemName: "star.fill").font(.system(size: 6))
                // Break at the space, not mid-word: "Token" over "吞金兽".
                Text(face.text.replacingOccurrences(of: " ", with: "\n", options: [], range: face.text.range(of: " ")))
                    .font(.system(size: 13, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(width: 58)
                Text(face.sub ?? date).font(ReceiptStyle.mono(6.5, .bold)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: 56)
            }
        }
        .frame(width: 96, height: 96)
    }

    private var bar: some View {
        VStack(spacing: 1) {
            Text(face.text).font(.system(size: 16, weight: .heavy)).lineLimit(1)
            Text(face.sub ?? date).font(ReceiptStyle.mono(8, .bold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Self.red, lineWidth: 2.2))
        .padding(3)
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Self.red, lineWidth: 0.9))
    }

    /// A postmark: an oval with the date, the cancel lines trailing off.
    private var oval: some View {
        HStack(spacing: -6) {
            VStack(spacing: 2) {
                Text(face.text)
                    .font(.system(size: 12, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(face.sub ?? date).font(ReceiptStyle.mono(7, .bold))
            }
            .frame(width: 104, height: 50)
            .overlay(Ellipse().strokeBorder(Self.red, lineWidth: 2))
            .padding(3)
            .overlay(Ellipse().strokeBorder(Self.red, lineWidth: 0.8))
            CancelLines()
                .stroke(Self.red, lineWidth: 1.6)
                .frame(width: 44, height: 30)
        }
    }

    /// A chop: four characters two by two, or the words stacked.
    private var square: some View {
        let glyphs = Array(face.text)
        return Group {
            if glyphs.count == 4, glyphs.allSatisfy({ !$0.isASCII }) {
                Grid(horizontalSpacing: 1, verticalSpacing: 0) {
                    GridRow { Text(String(glyphs[0])); Text(String(glyphs[1])) }
                    GridRow { Text(String(glyphs[2])); Text(String(glyphs[3])) }
                }
                .font(.system(size: 19, weight: .black))
            } else {
                Text(face.text)
                    .font(.system(size: 12, weight: .black))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .frame(width: 54)
            }
        }
        .frame(width: 62, height: 62)
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Self.red, lineWidth: 3))
    }
}

/// Letters set round a circle, each turned to face out.
struct RingText: View {
    let text: String
    let radius: CGFloat
    let size: CGFloat

    var body: some View {
        let glyphs = Array(text)
        ZStack {
            ForEach(glyphs.indices, id: \.self) { index in
                Text(String(glyphs[index]))
                    .font(ReceiptStyle.mono(size, .bold))
                    .offset(y: -radius)
                    .rotationEffect(.degrees(Double(index) / Double(glyphs.count) * 360))
            }
        }
    }
}

/// The wavy lines a postmark trails across the stamp.
struct CancelLines: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for row in 0..<3 {
            let y = rect.minY + rect.height * (CGFloat(row) + 0.5) / 3
            path.move(to: CGPoint(x: rect.minX, y: y))
            var x = rect.minX
            let wave: CGFloat = 11
            var up = true
            while x < rect.maxX {
                let next = min(rect.maxX, x + wave)
                path.addQuadCurve(to: CGPoint(x: next, y: y), control: CGPoint(x: (x + next) / 2, y: y + (up ? -3 : 3)))
                x = next
                up.toggle()
            }
        }
        return path
    }
}

/// A QR code in the receipt's ink, sharp at any scale.
struct QRMark: View {
    let text: String
    let side: CGFloat

    var body: some View {
        if let image = Self.image(text) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .renderingMode(.template)
                .foregroundStyle(ReceiptStyle.ink)
                .frame(width: side, height: side)
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: NSImage] = [:]

    static func image(_ text: String) -> NSImage? {
        if let hit = lock.withLock({ cache[text] }) { return hit }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        // Dark modules to opaque, light ones to clear, for a template image.
        guard let code = filter.outputImage else { return nil }
        let inverted = code.applyingFilter("CIColorInvert").applyingFilter("CIMaskToAlpha")
        guard let cg = CIContext().createCGImage(inverted, from: inverted.extent) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        lock.withLock { cache[text] = image }
        return image
    }
}

/// A provider's mark as a thermal head prints it: one ink, no colour. A mark
/// drawn on a transparent ground prints solid; a filled tile prints in grey
/// so it does not come out as a black square.
struct ReceiptLogo: View {
    let name: String
    let side: CGFloat

    var body: some View {
        if let mark = Self.mark(name) {
            Group {
                if mark.tile {
                    Image(nsImage: mark.image).resizable().interpolation(.high)
                        .saturation(0).contrast(1.4)
                } else {
                    Image(nsImage: mark.image).resizable().interpolation(.high)
                        .renderingMode(.template)
                        .foregroundStyle(ReceiptStyle.ink)
                }
            }
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (image: NSImage, tile: Bool)] = [:]

    static func mark(_ name: String) -> (image: NSImage, tile: Bool)? {
        if let hit = lock.withLock({ cache[name] }) { return hit }
        guard let url = ProviderGlyph.markURL(named: name), let image = NSImage(contentsOf: url) else { return nil }
        let entry = (image: image, tile: coverage(image) > 0.8)
        lock.withLock { cache[name] = entry }
        return entry
    }

    /// The share of the image that is opaque.
    private static func coverage(_ image: NSImage) -> Double {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { return 0 }
        var opaque = 0, total = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                total += 1
                if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { opaque += 1 }
            }
        }
        return total == 0 ? 0 : Double(opaque) / Double(total)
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

/// Paper off a roll: saw teeth along the bottom, where the last receipt was
/// torn away, and along the top once this one is torn off too.
struct TornEdges: Shape {
    var tooth: CGFloat
    var top = true

    func path(in rect: CGRect) -> Path {
        let count = max(1, Int((rect.width / (tooth * 2)).rounded()))
        let step = rect.width / CGFloat(count)
        var path = Path()
        if top {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + tooth))
            for index in 0..<count {
                let x = rect.minX + CGFloat(index) * step
                path.addLine(to: CGPoint(x: x + step / 2, y: rect.minY))
                path.addLine(to: CGPoint(x: x + step, y: rect.minY + tooth))
            }
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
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

private enum Printer {
    static let width: CGFloat = 392
    static let body = Color(hex: "2A2A2D")
    static let bodyLight = Color(hex: "3A3A3E")
    static let key = Color(hex: "3C3C41")
    static let backdrop = Color(hex: "161618")
    /// Clear of the close, minimise and zoom buttons above the printer.
    static let titlebar: CGFloat = 38
    /// Below the paper: room for the drop when it is torn off.
    static let tail: CGFloat = 44
}

struct ReceiptStudioView: View {
    @ObservedObject var store: UsageStore
    var onHeight: (CGFloat) -> Void = { _ in }

    @State private var period: SpendPeriod = .today
    @State private var data: ReceiptData?
    @State private var paperHeight: CGFloat = 0
    @State private var fed: CGFloat = 0
    @State private var printing: Task<Void, Never>?
    @State private var torn = false
    @State private var drop: CGFloat = 0
    @State private var tilt: Double = 0
    @State private var blink = false
    @State private var showcase: Showcase?

    private struct Showcase {
        let image: NSImage
        let file: URL
    }
    @AppStorage("receiptCustomer") private var customer = ""
    @AppStorage("receiptTemplate") private var chosenTemplate: ReceiptTemplate = .market
    @AppStorage("receiptSource") private var sourceKey = ""
    @AppStorage("receiptStamp") private var stamp: ReceiptStampKind = .none
    @State private var stampAnchor = ControlAnchor.Handle()

    private var source: CostSource? { CostSource(rawValue: sourceKey) }
    /// A ticket for one CLI falls back to the till roll when all are printed.
    private var template: ReceiptTemplate {
        chosenTemplate.needsSingle && source == nil ? .market : chosenTemplate
    }
    private var templates: [ReceiptTemplate] {
        ReceiptTemplate.allCases.filter { source != nil || !$0.needsSingle }
    }

    /// Paper comes out a line at a time, the way a thermal head steps it.
    private static let line: CGFloat = 14
    private static let stepPause: Duration = .milliseconds(55)

    private var ready: Bool { store.logsReady || store.cost.hasData }
    private var isPrinting: Bool { printing != nil }
    /// A receipt is out of the slot: there was something to print.
    private var hasPaper: Bool { data.map { !$0.isEmpty } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            printer
                .zIndex(1)
            ScrollView(.vertical, showsIndicators: false) {
                paperRun
            }
            .scrollDisabled(isPrinting)
            .padding(.top, -9)
        }
        .padding(.top, Printer.titlebar)
        .padding(.horizontal, 28)
        .frame(width: Printer.width + 56)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Printer.backdrop.ignoresSafeArea())
        .overlay {
            if let showcase {
                ReceiptShowcase(image: showcase.image, file: showcase.file, onSave: save) {
                    self.showcase = nil
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { if ready { print() } }
        .onChange(of: ready) { _, isReady in if isReady && data == nil { print() } }
        .onChange(of: period) { _, _ in print() }
        .onChange(of: template) { _, _ in print() }
        .onChange(of: sourceKey) { _, _ in print() }
        .onDisappear { printing?.cancel() }
    }

    // MARK: Printer

    private var printer: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isPrinting ? Color(hex: "FF9F0A") : Color(hex: "30D158"))
                    .frame(width: 7, height: 7)
                    .shadow(color: (isPrinting ? Color(hex: "FF9F0A") : Color(hex: "30D158")).opacity(0.9), radius: 4)
                    .opacity(isPrinting && blink ? 0.25 : 1)
                sourceSwitch
                Spacer(minLength: 8)
                periodSwitch
            }
            display
            HStack(spacing: 8) {
                key(L10n.t("Print", "打印"), "printer.fill", prominent: true) { print() }
                    .disabled(!ready)
                key(L10n.t("Copy", "复制"), "doc.on.doc") { tear { copy() } }
                    .disabled(!hasPaper)
                key(L10n.t("Save", "保存"), "square.and.arrow.down") { tear { save() } }
                    .disabled(!hasPaper)
                key(L10n.t("Share", "分享"), "square.and.arrow.up") { tear { share() } }
                    .disabled(!hasPaper)
            }
            slot
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .frame(width: Printer.width)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [Printer.bodyLight, Printer.body], startPoint: .top, endPoint: .bottom)))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
    }

    /// The CLIs with any spend over the window, each by its mark.
    private var sources: [CostSource] {
        let spend = store.cost.spend(.window)
        return CostSource.allCases.filter { (spend.bySource[$0] ?? 0) > 0 || $0 == source }
    }

    private var sourceSwitch: some View {
        HStack(spacing: 2) {
            chip(selected: source == nil, help: L10n.t("All", "全部")) {
                Text(L10n.t("All", "全部")).font(.system(size: 11, weight: source == nil ? .semibold : .medium))
            } select: { sourceKey = "" }
            ForEach(sources, id: \.self) { option in
                chip(selected: source == option, help: option.displayName) {
                    if let mark = ReceiptLogo.mark(ReceiptData.logo(for: option)) {
                        Image(nsImage: mark.image).resizable().interpolation(.high)
                            .renderingMode(.template)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 12, height: 12)
                    } else {
                        Text(option.displayName).font(.system(size: 11, weight: .medium))
                    }
                } select: { sourceKey = option.rawValue }
            }
        }
        .padding(2)
        .background(Capsule().fill(.black.opacity(0.35)))
    }

    private func chip(selected: Bool, help: String, @ViewBuilder label: () -> some View, select: @escaping () -> Void) -> some View {
        label()
            .foregroundStyle(.white.opacity(selected ? 0.95 : 0.5))
            .frame(minWidth: 18)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(.white.opacity(selected ? 0.16 : 0)))
            .contentShape(Capsule())
            .help(help)
            .onTapGesture {
                guard !selected else { return }
                withAnimation(Motion.animation(Motion.spring)) { select() }
            }
    }

    private var periodSwitch: some View {
        HStack(spacing: 2) {
            ForEach(SpendPeriod.allCases) { option in
                Text(option.displayName(windowDays: store.cost.windowDays))
                    .font(.system(size: 11, weight: option == period ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(option == period ? 0.95 : 0.5))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.white.opacity(option == period ? 0.16 : 0)))
                    .contentShape(Capsule())
                    .onTapGesture {
                        guard option != period else { return }
                        withAnimation(Motion.animation(Motion.spring)) { period = option }
                    }
            }
        }
        .padding(2)
        .background(Capsule().fill(.black.opacity(0.35)))
    }

    /// The printer's little screen: the name the receipt is made out to.
    private var display: some View {
        HStack(spacing: 8) {
            Text(L10n.t("Customer", "顾客"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(hex: "9BE7A8").opacity(0.6))
            TextField("", text: $customer, prompt: Text(L10n.t("Nickname", "昵称")).foregroundStyle(Color(hex: "9BE7A8").opacity(0.3)))
                .textFieldStyle(.plain)
                .font(ReceiptStyle.mono(12, .medium))
                .foregroundStyle(Color(hex: "9BE7A8"))
                .onChange(of: customer) { _, value in
                    if value.count > 24 { customer = String(value.prefix(24)) }
                }
            Rectangle()
                .fill(Color(hex: "9BE7A8").opacity(0.18))
                .frame(width: 1, height: 14)
            HStack(spacing: 2) {
                lcdArrow("chevron.left") { stepTemplate(-1) }
                Text(template.title)
                    .font(ReceiptStyle.mono(11, .medium))
                    .foregroundStyle(Color(hex: "9BE7A8"))
                    .frame(minWidth: 40)
                lcdArrow("chevron.right") { stepTemplate(1) }
            }
            Rectangle()
                .fill(Color(hex: "9BE7A8").opacity(0.18))
                .frame(width: 1, height: 14)
            Button {
                stampAnchor.popUp(ReceiptStampKind.allCases.map { kind in
                    (title: kind.title, isOn: kind == stamp, action: {
                        withAnimation(Motion.animation(Motion.spring)) { stamp = kind }
                    })
                }, overControl: true)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "seal").font(.system(size: 9, weight: .semibold))
                    Text(stamp.title).font(ReceiptStyle.mono(11, .medium)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
                }
                .foregroundStyle(Color(hex: "9BE7A8").opacity(stamp == .none ? 0.45 : 1))
                .frame(maxWidth: 104)
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(ControlAnchor(handle: stampAnchor))
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: "0E1A12"))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.black.opacity(0.6), lineWidth: 1)))
    }

    private func lcdArrow(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color(hex: "9BE7A8").opacity(0.7))
                .frame(width: 16, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func stepTemplate(_ by: Int) {
        let all = templates
        let index = all.firstIndex(of: template) ?? 0
        chosenTemplate = all[(index + by + all.count) % all.count]
    }

    private func key(_ title: String, _ symbol: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                Text(title).font(.system(size: 10, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
        }
        .buttonStyle(PrinterKeyStyle(prominent: prominent))
    }

    /// The mouth of the printer, the paper hanging out of it.
    private var slot: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.55))
                .frame(height: 18)
            Capsule()
                .fill(Color.black)
                .frame(width: ReceiptStyle.width + 12, height: 5)
                .overlay(alignment: .bottom) {
                    Capsule().fill(.white.opacity(0.08)).frame(height: 1).offset(y: 2)
                }
        }
        .padding(.horizontal, -4)
        .padding(.bottom, 10)
    }

    // MARK: Paper

    private var paperRun: some View {
        ZStack(alignment: .top) {
            if let data, data.isEmpty {
                Text(data.emptyNotice)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .padding(.top, 40)
                    .padding(.horizontal, 24)
            } else if let data {
                ReceiptPaper(data: data, customer: customer, template: template, stamp: stamp, tornTop: torn)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: PaperHeightKey.self, value: proxy.size.height)
                    })
                    .shadow(color: .black.opacity(0.35), radius: torn ? 10 : 4, y: torn ? 6 : 2)
                    // Down out of the slot: the paper's lower edge first.
                    .offset(y: fed - paperHeight + drop)
                    .rotationEffect(.degrees(tilt), anchor: .top)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .padding(.top, 48)
            }
        }
        .frame(width: Printer.width, height: max(paperHeight, hasPaper ? 0 : 120) + Printer.tail, alignment: .top)
        // Held up in the showcase, not left behind it.
        .opacity(showcase == nil ? 1 : 0)
        // Cut off above the slot only, so a torn receipt can tilt past the sides.
        .mask(alignment: .top) {
            Rectangle().frame(width: Printer.width + 200, height: paperHeight + Printer.tail + 400)
        }
        .onPreferenceChange(PaperHeightKey.self) { height in
            let changed = height != paperHeight
            paperHeight = height
            // New figures under a receipt already out: shown at once.
            if changed && !isPrinting { fed = height }
            onHeight(Printer.titlebar + 224 + (hasPaper ? height : 120) + Printer.tail)
        }
    }

    // MARK: Actions

    private func print() {
        printing?.cancel()
        let replacing = data != nil
        printing = Task { @MainActor in
            blinking()
            // A torn receipt on the desk drops away before the next one.
            if replacing, torn, !Motion.reduced {
                withAnimation(.easeIn(duration: 0.3)) { drop += paperHeight + 200 }
                try? await Task.sleep(for: .milliseconds(320))
            }
            guard !Task.isCancelled else { return }
            torn = false
            drop = 0
            tilt = 0
            fed = 0
            let next = ReceiptData.make(store: store, period: period, source: source)
            data = next
            // Nothing spent: the printer says so instead of feeding paper.
            if next.isEmpty {
                paperHeight = 0
                onHeight(Printer.titlebar + 224 + 120 + Printer.tail)
                printing = nil
                return
            }
            // One pass of layout first, so the paper's height is known.
            try? await Task.sleep(for: .milliseconds(60))
            if Motion.reduced {
                fed = paperHeight
            } else {
                while !Task.isCancelled, fed < paperHeight {
                    withAnimation(.linear(duration: 0.045)) {
                        fed = min(paperHeight, fed + Self.line)
                    }
                    try? await Task.sleep(for: Self.stepPause)
                }
            }
            guard !Task.isCancelled else { return }
            fed = paperHeight
            printing = nil
        }
    }

    private func blinking() {
        Task { @MainActor in
            while printing != nil {
                blink.toggle()
                try? await Task.sleep(for: .milliseconds(260))
            }
            blink = false
        }
    }

    /// Tears the receipt off at the slot, then hands it on.
    private func tear(then action: @escaping () -> Void) {
        guard hasPaper else { return }
        if isPrinting {
            printing?.cancel()
            printing = nil
            fed = paperHeight
        }
        guard !torn else { action(); return }
        TearSound.play()
        if Motion.reduced {
            torn = true
            action()
            return
        }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.5)) {
            torn = true
            drop = 16
            tilt = -2.2
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { action() }
    }

    private func image() -> (NSImage, Data)? {
        guard let data, let image = CardImageExporter.image(ReceiptPaper(data: data, customer: customer, template: template, stamp: stamp)),
              let png = CardImageExporter.pngData(image) else { return nil }
        return (image, png)
    }

    private var fileName: String {
        "QuotaBar-\(L10n.t("receipt", "小票"))-\(data?.number ?? "").png"
    }

    private func copy() {
        guard let data else { return }
        if CardImageExporter.copy(ReceiptPaper(data: data, customer: customer, template: template, stamp: stamp)) {
            store.flashNotice(L10n.t("Copied to clipboard", "已复制到剪贴板"))
        }
    }

    private func save() {
        guard let (_, png) = image() else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = fileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url) } catch { NSSound.beep() }
    }

    /// The torn receipt held up on its own, with the ways to send it.
    private func share() {
        guard let (image, png) = image() else { NSSound.beep(); return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do { try png.write(to: url) } catch { NSSound.beep(); return }
        showcase = Showcase(image: image, file: url)
    }
}

/// A key on the printer's face: raised, and pressed in when clicked.
private struct PrinterKeyStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .foregroundStyle(prominent ? Color.black.opacity(0.85) : Color.white.opacity(isEnabled ? 0.85 : 0.3))
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(prominent
                        ? LinearGradient(colors: [Color(hex: "F2F2F4"), Color(hex: "C9C9CE")], startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: [Printer.key, Color(hex: "2E2E33")], startPoint: .top, endPoint: .bottom)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(pressed ? 0.04 : 0.12), lineWidth: 1))
            .shadow(color: .black.opacity(pressed ? 0.2 : 0.45), radius: pressed ? 1 : 3, y: pressed ? 0 : 2)
            .offset(y: pressed ? 1.5 : 0)
            .opacity(isEnabled ? 1 : 0.6)
            .animation(.easeOut(duration: 0.08), value: pressed)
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
                contentRect: NSRect(x: 0, y: 0, width: Printer.width + 56, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false)
            // No title bar of its own: the close, minimise and zoom buttons
            // sit on the backdrop, as in the update window.
            window.title = L10n.t("Receipt", "小票")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = NSColor(Printer.backdrop)
            window.isReleasedWhenClosed = false
            window.center()
            return window
        }()
        // A fresh view each time: it prints on appearing.
        window.contentView = NSHostingView(rootView: ReceiptStudioView(store: store, onHeight: { [weak window] height in
            fit(window, toHeight: height)
        }))
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// As tall as printer and paper, top edge kept, bottom on the screen.
    private static func fit(_ window: NSWindow?, toHeight height: CGFloat) {
        guard let window, height > 0 else { return }
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let target = min(height.rounded(.up), visible.height - 40)
        let content = window.contentRect(forFrameRect: window.frame)
        guard abs(content.height - target) >= 1 else { return }
        var frame = window.frameRect(forContentRect: NSRect(
            x: content.minX, y: content.maxY - target, width: content.width, height: target))
        if frame.minY < visible.minY { frame.origin.y = visible.minY }
        window.setFrame(frame, display: true, animate: false)
    }
}
