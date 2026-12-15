import SwiftUI
import QuotaCore

// MARK: - The island, opened on the agents' tasks

/// Fixed metrics, so the coordinator can size the panel before SwiftUI has
/// laid anything out: the header the notch's height, then a card per task,
/// then the footer.
enum IslandTaskLayout {
    static let inset: CGFloat = 16
    static let cardHeight: CGFloat = 58
    static let subtaskHeight: CGFloat = 20
    static let cardGap: CGFloat = 8
    static let bodyTop: CGFloat = 8
    static let bodyBottom: CGFloat = 8
    static let footerHeight: CGFloat = 40
    static let emptyHeight: CGFloat = 52
    static let maxCards = 4
    static let maxSubtasks = 3

    static func shown(_ tasks: [AgentTask]) -> [AgentTask] { Array(tasks.prefix(maxCards)) }

    static func cardHeight(_ task: AgentTask) -> CGFloat {
        cardHeight + CGFloat(min(task.subtasks.count, maxSubtasks)) * subtaskHeight
    }

    static func height(tasks: [AgentTask], notch: CGFloat) -> CGFloat {
        let cards = shown(tasks)
        let body = cards.isEmpty
            ? emptyHeight
            : cards.map(cardHeight).reduce(0, +) + CGFloat(cards.count - 1) * cardGap
        return IslandPanelLayout.headerHeight(notch: notch) + bodyTop + body + bodyBottom + footerHeight
    }
}

struct IslandTaskPanel: View {
    private let glass = GlassMode()
    @ObservedObject var store: UsageStore
    @ObservedObject var center: TaskCenter
    let notch: IslandCoordinator.NotchMetrics

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: IslandPanelLayout.headerHeight(notch: notch.height))
            VStack(spacing: IslandTaskLayout.cardGap) {
                let cards = IslandTaskLayout.shown(center.tasks)
                if cards.isEmpty {
                    empty
                } else {
                    ForEach(cards) { task in
                        IslandTaskCard(task: task) { center.archive(task.id) }
                            .frame(height: IslandTaskLayout.cardHeight(task))
                    }
                }
            }
            .padding(.top, IslandTaskLayout.bodyTop)
            .padding(.bottom, IslandTaskLayout.bodyBottom)
            footer
                .frame(height: IslandTaskLayout.footerHeight)
        }
        .padding(.horizontal, IslandTaskLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Header: the quota, either side of the notch

    private var header: some View {
        // The chips keep to the left of the notch, the right side stays
        // clear: the hardware takes the middle.
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(Array(store.islandShown.prefix(2)), id: \.self) { id in
                    IslandQuotaChip(store: store, id: id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: notch.notchWidth)
            Color.clear.frame(maxWidth: .infinity)
        }
    }

    // MARK: Nothing running

    private var empty: some View {
        HStack(spacing: 10) {
            Text(L10n.t("No tasks", "没有任务"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
            Spacer(minLength: 0)
            if !center.claudeInstalled {
                Button(L10n.t("Connect Claude Code", "连接 Claude Code")) { center.setClaudeHooks(true) }
                    .buttonStyle(IslandPillButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .frame(height: IslandTaskLayout.emptyHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(L10n.t("\(center.tasks.count) sessions", "\(center.tasks.count) 个会话"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 8)
            Text(counts)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
            Button {
                SettingsWindow.open(section: .presentation)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(glass.isOn ? 0.92 : 0.7))
                    .frame(width: 24, height: 24)
                    .background {
                        if glass.isOn { GlassKey(shape: Circle()) } else { Circle().fill(Color.white.opacity(0.08)) }
                    }
            }
            .buttonStyle(.plain)
            .help(L10n.t("Settings", "设置"))
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
        }
    }

    /// "1 Thinking · 1 Working · 1 Done", in a fixed order.
    private var counts: String {
        let order: [AgentTaskStatus] = [.waiting, .thinking, .working, .compacting, .completed, .failed, .interrupted]
        return order.compactMap { status in
            let n = center.tasks.filter { $0.status == status }.count
            return n > 0 ? "\(n) \(status.label)" : nil
        }.joined(separator: " · ")
    }
}

// MARK: - A provider's quota in the header

private struct IslandQuotaChip: View {
    @ObservedObject var store: UsageStore
    let id: ProviderID

    var body: some View {
        HStack(spacing: 6) {
            IslandGlyph(id: id, size: 13, tint: Color(hex: id.accentHex))
            if let percent {
                Text(QuotaFormat.percent(percent))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(hex: id.accentHex))
            }
            if let resetsAt {
                Text(QuotaFormat.tick(to: resetsAt))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .lineLimit(1)
        .fixedSize()
    }

    private var percent: Double? {
        store.headlinePercent(for: id, on: .island).map { store.meterMode.shownPercent(fromUsed: $0) }
    }

    private var resetsAt: Date? { store.headlineWindow(for: id, on: .island)?.resetsAt }
}

// MARK: - A task's card

struct IslandTaskCard: View {
    let task: AgentTask
    let archive: () -> Void
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 5) {
                titleRow(now: context.date)
                statusRow(now: context.date)
                ForEach(task.subtasks.prefix(IslandTaskLayout.maxSubtasks)) { sub in
                    subtaskRow(sub)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(task.status.isRunning ? 0.08 : 0.05)))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Self.tint(task.status).opacity(task.status == .waiting ? 0.6 : 0.0), lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(L10n.t("Archive", "归档"), action: archive)
        }
    }

    private func titleRow(now: Date) -> some View {
        HStack(spacing: 7) {
            IslandTaskOrb(status: task.status)
                .frame(width: 16, height: 16)
            Text(task.displayTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let model = task.modelLine {
                Text(model)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Text(Self.duration(task.elapsed(now: now)))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
            ZStack {
                if hovering {
                    Button(action: archive) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("Archive", "归档"))
                } else {
                    IslandGlyph(id: task.source == .claude ? .claude : .codex, size: 13,
                                tint: Color(hex: (task.source == .claude ? ProviderID.claude : .codex).accentHex))
                }
            }
            .frame(width: 16, height: 16)
        }
    }

    private func statusRow(now: Date) -> some View {
        HStack(spacing: 6) {
            Text(task.status.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Self.tint(task.status))
                .fixedSize()
            if let detail = task.detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if task.status.isRunning, let rate = task.outputRate(now: now) {
                Text("\(Int(rate.rounded())) tok/s")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize()
            }
            if task.totalTokens > 0 {
                Text("\(QuotaFormat.compact(task.totalTokens)) tok")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize()
            }
        }
    }

    private func subtaskRow(_ sub: AgentSubtask) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.35))
                .frame(width: 14)
            Text(sub.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize()
            Text(sub.status.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Self.tint(sub.status))
                .fixedSize()
            if let detail = sub.detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: IslandTaskLayout.subtaskHeight - 5)
    }

    static func tint(_ status: AgentTaskStatus) -> Color {
        switch status {
        case .thinking: Color(hex: "B49CFF")
        case .working: Color(hex: "6FB2FF")
        case .compacting: Color(hex: "5FD4D4")
        case .waiting: Palette.amber
        case .completed: Palette.live
        case .failed: Color(hex: "FF6B6B")
        case .interrupted: Color.white.opacity(0.5)
        }
    }

    /// "<1m", "12m", "1h 5m".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}

private struct IslandPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.7 : 0.92)))
    }
}

/// The sphere before a task. While the agent runs, coloured light flows
/// round inside it — three soft lobes on their own orbits, blending where
/// they meet — and rings of glow spread out from it; stopped, it settles to
/// one still colour with a check, cross or pause.
private struct IslandTaskOrb: View {
    let status: AgentTaskStatus

    private var alive: Bool { status.isRunning || status == .waiting }

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            ZStack {
                if alive && !Motion.reduced {
                    TimelineView(.animation(minimumInterval: 1 / 60)) { context in
                        let time = context.date.timeIntervalSinceReferenceDate
                        ZStack {
                            ripples(size: size, time: time)
                            sphere(size: size, time: time)
                        }
                    }
                } else {
                    sphere(size: size, time: 0)
                }
                if !alive {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.4, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 1)
                }
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var symbol: String {
        switch status {
        case .completed: "checkmark"
        case .failed: "xmark"
        default: "pause.fill"
        }
    }

    /// The three colours of the light inside, per state.
    private var palette: [Color] {
        switch status {
        case .thinking: [Color(red: 0.66, green: 0.45, blue: 1.0), Color(red: 1.0, green: 0.42, blue: 0.78), Color(red: 0.36, green: 0.55, blue: 1.0)]
        case .working: [Color(red: 0.25, green: 0.62, blue: 1.0), Color(red: 0.30, green: 0.92, blue: 1.0), Color(red: 0.52, green: 0.42, blue: 1.0)]
        case .compacting: [Color(red: 0.25, green: 0.85, blue: 0.80), Color(red: 0.40, green: 0.62, blue: 1.0), Color(red: 0.55, green: 1.0, blue: 0.75)]
        case .waiting: [Color(red: 1.0, green: 0.70, blue: 0.20), Color(red: 1.0, green: 0.45, blue: 0.30), Color(red: 1.0, green: 0.88, blue: 0.45)]
        case .completed: [Color(red: 0.30, green: 0.78, blue: 0.50)]
        case .failed: [Color(red: 0.92, green: 0.36, blue: 0.36)]
        case .interrupted: [Color(white: 0.5)]
        }
    }

    private func sphere(size: CGFloat, time: Double) -> some View {
        let colors = palette
        return Canvas { context, canvas in
            let rect = CGRect(origin: .zero, size: canvas)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = size / 2
            let ball = Path(ellipseIn: rect)
            context.clip(to: ball)
            // A dark glass body.
            context.fill(ball, with: .radialGradient(
                Gradient(colors: [Color(white: 0.16), Color(white: 0.04)]),
                center: center, startRadius: 0, endRadius: radius))
            // The light inside: lobes orbiting at their own speeds, blurred
            // and added, so where two meet they brighten into a third tint.
            var lights = context
            lights.addFilter(.blur(radius: radius * 0.42))
            lights.blendMode = .plusLighter
            for (index, color) in colors.enumerated() {
                let speed = [0.9, -1.3, 0.6][index % 3]
                let phase = Double(index) * 2.1
                let angle = time * speed + phase
                let reach = radius * (0.32 + 0.12 * sin(time * 1.7 + phase))
                let lobe = radius * (colors.count == 1 ? 0.95 : 0.78 + 0.1 * sin(time * 2.3 + phase))
                let spot = CGPoint(x: center.x + cos(angle) * reach, y: center.y + sin(angle) * reach)
                lights.fill(
                    Path(ellipseIn: CGRect(x: spot.x - lobe, y: spot.y - lobe, width: lobe * 2, height: lobe * 2)),
                    with: .color(color.opacity(colors.count == 1 ? 0.85 : 0.9)))
            }
            // A white core that breathes.
            let core = radius * (0.30 + 0.06 * sin(time * 2.6))
            lights.fill(Path(ellipseIn: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2)),
                        with: .color(.white.opacity(colors.count == 1 ? 0.15 : 0.45)))
            // Glass: a window of light top-left, and a rim that catches it.
            var gloss = context
            gloss.addFilter(.blur(radius: radius * 0.06))
            gloss.fill(
                Path(ellipseIn: CGRect(x: rect.minX + radius * 0.34, y: rect.minY + radius * 0.14,
                                       width: radius * 0.95, height: radius * 0.52)),
                with: .linearGradient(Gradient(colors: [.white.opacity(0.85), .white.opacity(0)]),
                                      startPoint: CGPoint(x: center.x, y: rect.minY + radius * 0.14),
                                      endPoint: CGPoint(x: center.x, y: rect.minY + radius * 0.66)))
            context.stroke(ball, with: .linearGradient(
                Gradient(colors: [.white.opacity(0.55), .white.opacity(0.08), .white.opacity(0.3)]),
                startPoint: CGPoint(x: rect.minX, y: rect.minY), endPoint: CGPoint(x: rect.maxX, y: rect.maxY)),
                lineWidth: 1)
        }
        .frame(width: size, height: size)
        .shadow(color: (colors.first ?? .white).opacity(alive ? 0.55 : 0.3), radius: size * 0.22)
    }

    /// Rings of glow leaving the sphere, one every second or so.
    private func ripples(size: CGFloat, time: Double) -> some View {
        let color = palette.first ?? .white
        return ZStack {
            ForEach(0..<3, id: \.self) { index in
                let progress = (time / 1.8 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                Circle()
                    .stroke(color.opacity(0.55 * (1 - progress)), lineWidth: 1.5)
                    .frame(width: size, height: size)
                    .scaleEffect(1 + progress * 0.55)
                    .blur(radius: 1.5)
            }
        }
        .allowsHitTesting(false)
    }
}
