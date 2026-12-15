import AppKit
import SwiftUI
import QuotaCore

/// Notch-island presentation: a borderless floating panel pinned to the top
/// centre of the screen, over the notch on notched Macs. At rest it is a
/// strip of figures either side of the notch (a virtual one on other displays);
/// hover and it grows downward into the full panel, after codex-island.
/// The menu-bar item stays as the settings entry point.
@MainActor
final class IslandCoordinator {
    private var panel: NSPanel?
    private var collapseTask: Task<Void, Never>?
    private weak var store: UsageStore?
    private(set) var expanded = false
    /// Closed as far as `expanded` goes, and still shrinking on screen.
    private var closing = false
    /// Open, or not yet done closing: a pointer that comes back keeps it
    /// open either way, without waiting out the hover delay again.
    var isOpen: Bool { expanded || closing }
    /// Where the panel is going, and the glow margin it will have there.
    /// The mouse is judged against these, never against `panel.frame`: mid
    /// animation that is neither the shape being left nor the one arrived
    /// at, and a pointer heading down into a panel still growing was told
    /// it had left.
    private var targetFrame: NSRect = .zero
    private var targetMargin: CGFloat = glowMargin
    private var refreshMouseThrough: (() -> Void)?

    /// Room around the silhouette for the glow, after codex-island. The
    /// window is this much wider and taller than the shape; outside the
    /// shape it lets clicks through.
    static let glowMargin: CGFloat = 22

    /// Open, the panel draws no glow, so the window is the panel and nothing
    /// more: a margin there was an empty band round it, and a window
    /// screenshot came out with it.
    static func margin(expanded: Bool) -> CGFloat {
        expanded ? 0 : glowMargin
    }

    /// codex-island's morph springs — open `spring(response: 0.42,
    /// dampingFraction: 0.82)`, close `(0.30, 0.88)` — fitted to curves a
    /// window frame can take: a gentle start, settled in 0.48s and 0.25s.
    /// The faster ease-out it replaced read as rushed beside codex-island.
    static let openDuration: TimeInterval = 0.48
    static let closeDuration: TimeInterval = 0.25
    static let openPoints: (Float, Float, Float, Float) = (0.35, 0.5, 0.1, 1.05)
    static let closePoints: (Float, Float, Float, Float) = (0.25, 0.1, 0.25, 0.95)

    /// The window's frame animation, which the view's margin follows so the
    /// silhouette tracks the frame instead of jumping at the start.
    static func frameCurve(expanded: Bool) -> Animation {
        let (p, duration) = expanded ? (openPoints, openDuration) : (closePoints, closeDuration)
        return .timingCurve(Double(p.0), Double(p.1), Double(p.2), Double(p.3), duration: duration)
    }

    static func frameTiming(expanded: Bool) -> CAMediaTimingFunction {
        let p = expanded ? openPoints : closePoints
        return CAMediaTimingFunction(controlPoints: p.0, p.1, p.2, p.3)
    }

    /// What the view observes that the coordinator decides: a peek request
    /// when a window crosses its warning, whether the island can be seen.
    final class Bridge: ObservableObject {
        @Published var peek = 0
        /// The reset banner on show, if any.
        @Published var banner: ResetBanner?
        @Published var occluded = false
        /// Whether the pointer has come to the island, by the coordinator's
        /// own test. The view's hover follows this, not its tracking area:
        /// that one only hears of a pointer once the panel takes the mouse,
        /// which is a move after it arrived — and a pointer thrown at the
        /// top of the screen stops there and never makes it. A shape that
        /// grew under a resting pointer has not been come to: a peek or a
        /// banner opening over it must still fold away on its own.
        @Published var pointerInside = false
        /// The figures are out either side of the notch: always, unless the
        /// island is set to show only its marks at rest, and then while the
        /// pointer is on it.
        @Published var peeking = false
        @Published var page: IslandPanel.Page = .quota

        /// One page on or back, stopping at either end: a swipe, a
        /// shift-scroll or a drag across the open panel.
        @MainActor
        func turnPage(_ step: Int, store: UsageStore?) {
            let pages = IslandPanel.Page.allCases
            guard let index = pages.firstIndex(of: page) else { return }
            let next = min(max(index + step, 0), pages.count - 1)
            guard next != index else { return }
            if pages[next] != .quota { store?.wantLedger() }
            withAnimation(Motion.animation(Motion.pageSwipe)) { page = pages[next] }
        }
    }

    let bridge = Bridge()
    private var mouseMonitors: [Any] = []
    private var occlusionObserver: NSObjectProtocol?
    private var lastSeverity: AlertLevel = .none
    private var severityBaselined = false
    private var bannerTask: Task<Void, Never>?
    private var bannerShown = false

    /// Windows that just reset: the silhouette grows a row under the notch
    /// that says which, glows green, and folds away after a few seconds.
    /// Nothing happens while the panel is open — its rows say it instead.
    func playReset(_ events: [ResetEvent], store: UsageStore) {
        // Only the providers the island draws. One it has no room for would
        // grow a row and turn the glow its colour for a name the strip never
        // shows, and the open panel has no row for it either.
        let onIsland = store.islandShown
        let shown = events.filter { onIsland.contains($0.provider) }
        guard panel != nil, !expanded, !shown.isEmpty else { return }
        bridge.banner = ResetBanner(events: shown)
        bannerShown = true
        layout(expanded: false, animated: true)
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.dismissBanner()
        }
    }

    private func dismissBanner() {
        bannerTask?.cancel()
        bannerTask = nil
        guard bannerShown else { return }
        bannerShown = false
        bridge.banner = nil
        if !expanded { layout(expanded: false, animated: true) }
    }

    func sync(store: UsageStore) {
        if store.showsIsland {
            show(store: store)
        } else {
            hide()
        }
    }

    func hide() {
        collapseTask?.cancel()
        collapseTask = nil
        for monitor in mouseMonitors { NSEvent.removeMonitor(monitor) }
        mouseMonitors = []
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        refreshMouseThrough = nil
        panel?.orderOut(nil)
        panel = nil
        expanded = false
        closing = false
        // The bridge outlives the panel. A banner left up would size the
        // next panel for it, and `occluded` left set would hold the next
        // panel's light still for good: it is shown visible and hears of no
        // change.
        bannerTask?.cancel()
        bannerTask = nil
        bannerShown = false
        bridge.banner = nil
        bridge.occluded = false
        bridge.pointerInside = false
        bridge.peeking = false
    }

    /// Slides the figures out or back in on an island that shows only its
    /// marks at rest. Open, the panel covers the strip, so only the flag
    /// moves; the close lays the strip out at whichever width it says.
    func setPeeking(_ value: Bool) {
        guard panel != nil, bridge.peeking != value else { return }
        bridge.peeking = value
        guard !expanded, !closing, store?.experience.islandIconsOnly == true else { return }
        layout(expanded: false, animated: true)
    }

    /// Opens the island for a few seconds on a task that just finished or
    /// needs the owner — unless it is already open.
    func peekForTask() {
        guard panel != nil, !expanded else { return }
        bridge.peek &+= 1
    }

    /// Opens the island for a few seconds when a tracked window newly
    /// crosses its warning line — unless it is already open.
    func noteSeverity(_ severity: AlertLevel, enabled: Bool) {
        defer { lastSeverity = severity }
        // What is already past its line at launch is the baseline, not news.
        guard severityBaselined else { severityBaselined = true; return }
        guard enabled, panel != nil, severity > lastSeverity, severity != .none, !expanded else { return }
        bridge.peek &+= 1
    }

    private func show(store: UsageStore) {
        guard panel == nil else { return }
        self.store = store
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size(expanded: false, store: store)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.isMovable = false
        panel.animationBehavior = .none
        let host = IslandHostingView(rootView: IslandView(store: store, coordinator: self, bridge: bridge))
        host.coordinator = self
        // The frame is ours; the content fills whatever it is given.
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        layout(expanded: false, animated: false)
        panel.orderFrontRegardless()
        installMouseTracking()
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main)
        { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                self.bridge.occluded = !panel.occlusionState.contains(.visible)
            }
        }
    }

    /// The silhouette in screen coordinates: the window minus the glow margin.
    func silhouetteContains(screenPoint point: NSPoint) -> Bool {
        guard let panel else { return false }
        // Closing is the one time the frame in flight is the one to ask. The
        // target is already the strip, and the panel is still on screen
        // round it: judged against the strip, a pointer that came back to
        // the panel was told it had not, and a click on the black went to
        // the window beneath. The close has no overshoot, so the frame in
        // flight always holds the strip.
        let frame = closing ? panel.frame : targetFrame
        var shape = NSRect(
            x: frame.minX + targetMargin,
            y: frame.minY + targetMargin,
            width: frame.width - targetMargin * 2,
            height: frame.height - targetMargin)
        // The shape's top edge is the screen's, and a pointer thrown at the
        // top of the screen reports exactly that y — which `contains` counts
        // as outside, so the island went dead for the most natural way to
        // reach it. Nothing is above the edge to take the point instead.
        shape.size.height += 1
        return shape.contains(point)
    }

    /// Asked now, not remembered from the last pointer move.
    var pointerInside: Bool { silhouetteContains(screenPoint: NSEvent.mouseLocation) }

    /// Click-through outside the shape: the margin that holds the glow must
    /// not swallow clicks meant for the menu bar or the window beneath.
    private func installMouseTracking() {
        let update: (Bool) -> Void = { [weak self] moved in
            guard let self, let panel = self.panel else { return }
            let inside = self.pointerInside
            if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
            // Only a pointer that moved has come to the island. Asked again
            // because the shape changed, it can turn out to have been left
            // behind, never to have arrived.
            let here = inside && (moved || self.bridge.pointerInside)
            if self.bridge.pointerInside != here { self.bridge.pointerInside = here }
        }
        mouseMonitors = MouseThrough.monitors { update(true) }
        // The shape changes under a pointer that is not moving — a peek, a
        // banner, a setting — and nothing else would ask again. The dock
        // keeps the same handle for the same reason.
        refreshMouseThrough = { update(false) }
    }

    /// The view's tracking area saw something. It is no witness to a pointer
    /// arriving — it fires late, and for a shape that grew under one — but
    /// it does hear a pointer leave onto one of the app's own windows, where
    /// no pointer move reaches the monitors.
    func pointerMayHaveLeft() { refreshMouseThrough?() }

    /// Re-places the panel after a setting changed the strip's width.
    func relayout() {
        guard panel != nil else { return }
        layout(expanded: expanded, animated: false)
    }

    /// Collapsing is delayed so a quick pointer sweep across the strip does
    /// not make the panel flicker open and shut. The dock's wait, so the two
    /// feel like one hand.
    func requestExpanded(_ value: Bool, apply: @escaping (Bool) -> Void) {
        collapseTask?.cancel()
        collapseTask = nil
        // A view of a panel already hidden, its timers still running.
        guard panel != nil else { return }
        if value {
            closing = false
            if bannerShown {
                bannerTask?.cancel()
                bannerShown = false
                bridge.banner = nil
            }
            expanded = true
            apply(true)
            layout(expanded: true, animated: true)
            return
        }
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            self?.expanded = false
            // Under Reduce Animations it is closed at once.
            self?.closing = !Motion.reduced
            apply(false)
            self?.layout(expanded: false, animated: true)
            guard self?.closing == true else { return }
            // The close's own length: until it is over the panel is still on
            // screen, and coming back to it is coming back to an open island.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.closing = false
            // The test goes back to the strip here, under a pointer that may
            // not move again.
            self?.refreshMouseThrough?()
        }
    }

    /// Anchored at the top centre, so the panel grows downward out of the
    /// notch. `animator()`, never `setFrame(animate:)`, which blocks the main
    /// thread for the whole animation.
    func layout(expanded: Bool, animated: Bool) {
        guard let panel, let screen = Self.hostScreen, let store else { return }
        let peeking = bridge.peeking
        let shape = !expanded && bannerShown
            ? Self.bannerSize(store: store, peeking: peeking)
            : Self.size(expanded: expanded, store: store, peeking: peeking)
        let margin = Self.margin(expanded: expanded)
        let size = NSSize(width: shape.width + margin * 2, height: shape.height + margin)
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height)
        targetFrame = frame
        targetMargin = margin
        defer { refreshMouseThrough?() }
        // Under Reduce Animations the content is placed at once; a window
        // still easing after it was the two coming apart for the length of
        // the animation.
        guard animated, !Motion.reduced else {
            panel.setFrame(frame, display: true)
            return
        }
        let growing = expanded || bannerShown || (peeking && store.experience.islandIconsOnly)
        NSAnimationContext.runAnimationGroup { context in
            // The banner opens like the Dynamic Island, with a clear rebound;
            // the panel keeps its touch of overshoot.
            context.duration = bannerShown && !expanded
                ? 0.52 : (growing ? Self.openDuration : Self.closeDuration)
            context.timingFunction = bannerShown && !expanded
                ? CAMediaTimingFunction(controlPoints: 0.34, 1.36, 0.64, 1)
                : Self.frameTiming(expanded: growing)
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// The screen the owner chose; else the built-in display that actually
    /// has a notch; else the screen holding the menu bar. `NSScreen.main`
    /// follows the key window, which for a menu-bar-only app can be any
    /// display.
    static var hostScreen: NSScreen? {
        ScreenChoice.chosen
            ?? NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
            ?? NSScreen.screens.first
            ?? NSScreen.main
    }

    static func size(expanded: Bool, store: UsageStore, peeking: Bool = false) -> NSSize {
        let slots = store.islandSlots
        // A screen with no notch is laid out around the virtual one.
        let notch = stripMetrics()
        if expanded, store.experience.islandMode == .tasks {
            return NSSize(
                width: IslandPanelLayout.width(notchWidth: notch.notchWidth),
                height: IslandTaskLayout.height(tasks: TaskCenter.shared.tasks, notch: notch.height))
        }
        if expanded {
            // Rows per column: the left column is the fuller one.
            let rows = min(slots, max(1, store.islandProviders.count))
            let wide = store.experience.islandWidePanel
            return NSSize(
                width: IslandPanelLayout.width(notchWidth: notch.notchWidth, wide: wide),
                height: IslandPanelLayout.height(rows: rows, notch: notch.height, wide: wide))
        }
        let strip = stripMetrics()
        let figures = peeking || !store.experience.islandIconsOnly
        return NSSize(width: strip.totalWidth(slots: slots, figures: figures), height: strip.height)
    }

    /// The strip with the reset banner hanging under it.
    static func bannerSize(store: UsageStore, peeking: Bool = false) -> NSSize {
        let collapsed = size(expanded: false, store: store, peeking: peeking)
        return NSSize(width: max(collapsed.width, 400), height: collapsed.height + ResetBannerRow.height)
    }

    /// Where the notch is, and how much room sits either side of it.
    struct NotchMetrics {
        let notchWidth: CGFloat
        let height: CGFloat

        /// One slot is a mark and a column — "70%" over "5d 17h"; two are a
        /// mark and a figure each; three need a little more. Kept narrow enough to stay
        /// in the dead zone — past this the strip starts covering the app's
        /// own menus on the left and the status items on the right.
        func sideWidth(slots: Int) -> CGFloat {
            switch slots {
            case ...1: 88
            case 2: 116
            default: 160
            }
        }

        /// Marks only: each side as narrow as its marks — codex-island's 38pt
        /// tab for one, or 10pt round 13pt marks 10pt apart for more.
        func compactSideWidth(slots: Int) -> CGFloat {
            slots <= 1 ? 38 : 20 + 13 * CGFloat(slots) + 10 * CGFloat(slots - 1)
        }

        func sideWidth(slots: Int, figures: Bool) -> CGFloat {
            figures ? sideWidth(slots: slots) : compactSideWidth(slots: slots)
        }

        func totalWidth(slots: Int, figures: Bool = true) -> CGFloat {
            notchWidth + sideWidth(slots: slots, figures: figures) * 2
        }
    }

    /// A screen with no notch gets the same strip around a notch's worth of
    /// black, so the island is the one shape on every display.
    static let virtualNotch = NotchMetrics(notchWidth: 110, height: 32)

    /// The hardware notch where there is one, else the virtual one.
    static func stripMetrics() -> NotchMetrics { notchMetrics() ?? virtualNotch }

    /// nil on a screen with no notch, which is most external displays. The
    /// caller falls back to the pill; a strip built around a zero-width notch
    /// would just be a centred bar sitting on top of the menu bar's own items.
    static func notchMetrics() -> NotchMetrics? {
        guard let screen = hostScreen else { return nil }
        let height = screen.safeAreaInsets.top
        guard height > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea
        else { return nil }
        let notch = screen.frame.width - left.width - right.width
        guard notch > 40 else { return nil }
        return NotchMetrics(notchWidth: notch, height: height)
    }
}

// MARK: - View

struct IslandView: View {
    @ObservedObject var store: UsageStore
    var coordinator: IslandCoordinator
    @ObservedObject var bridge: IslandCoordinator.Bridge
    @State private var expanded = false
    /// The panel's content fades in a beat after the silhouette starts to
    /// grow, and is gone before it starts to shrink — the shape is the
    /// animation, the content arrives in it.
    @State private var contentVisible = false
    @State private var hovering = false
    @State private var peekTask: Task<Void, Never>?
    /// Opens the island once the pointer has rested on it.
    @State private var dwellTask: Task<Void, Never>?
    /// Gives up on a rest the pointer walked away from.
    @State private var leaveTask: Task<Void, Never>?
    /// The half second ran out during a slip off the edge; coming back
    /// within the grace opens the island without starting it over.
    @State private var rested = false

    /// How long the pointer rests on the closed island before it opens. It
    /// used to open on contact, so a pointer passing on its way to the menu
    /// bar grew and shrank the panel; a click opens it at once. Half a
    /// second, the owner's pick after trying a full one.
    static let hoverDelay: Duration = .milliseconds(500)
    /// How long the pointer may slip off the closed strip and still be
    /// resting on it. The strip is a menu bar tall, and a hand settling on
    /// it grazes its edge; each graze used to start the half second over.
    static let leaveGrace: Duration = .milliseconds(120)

    var body: some View {
        ZStack(alignment: .top) {
            // Round the collapsed island only: open, the panel is the whole
            // story and a ring of light round it was just noise.
            if store.experience.islandGlow {
                IslandGlow(
                    shape: silhouette,
                    color: glowColor,
                    // The halo is a shadow, drawn once and composited; the
                    // sweep is motion, and motion with nothing happening is
                    // what kept a core busy (issue #5).
                    ambient: !expanded,
                    sweeping: !expanded && !bridge.occluded && !Motion.reduced && sweepWanted)
                    // Open, the glow is off: a ring of light round the
                    // panel was just noise.
                    .opacity(expanded ? 0 : 1)
            }
            // The flash is light on the outline too: Glow off means no
            // coloured outline at all, not a dimmer one.
            if store.experience.islandGlow, lowQuota != .none, !expanded {
                LowQuotaFlash(shape: silhouette, color: Palette.alert(lowQuota), animating: !bridge.occluded)
                    .transition(.opacity)
            }
            // Open, the shell is glass under a black top that still merges
            // with the notch; closed, it is the notch, black. The black
            // crossfades rather than switching, so neither end pops.
            silhouette.fill(Color.black)
            silhouette.fill(Color.black)
                .opacity(expanded ? 0 : 1)
                .animation(Motion.animation(.easeInOut(duration: 0.25)), value: expanded)
            if expanded {
                // The panel is its full size from the first frame, whatever
                // it is offered, so a clip on the panel itself cuts nothing.
                // The clear colour takes what the black shape takes, and the
                // panel rides on it: clipped to the shape as it grows and
                // shrinks, and no longer stretching the stack past a window
                // still small.
                Color.clear
                    .overlay(alignment: .top) {
                        Group {
                            if store.experience.islandMode == .tasks {
                                IslandTaskPanel(store: store, center: TaskCenter.shared, notch: IslandCoordinator.stripMetrics())
                            } else {
                                IslandPanel(store: store, notch: IslandCoordinator.stripMetrics(), bridge: bridge)
                            }
                        }
                            .opacity(contentVisible ? 1 : 0)
                            .offset(y: contentVisible ? 0 : -8)
                            .allowsHitTesting(contentVisible)
                    }
                    .clipShape(silhouette)
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    NotchStrip(
                        store: store, metrics: IslandCoordinator.stripMetrics(), slots: store.islandSlots,
                        showsFigures: bridge.peeking || !store.experience.islandIconsOnly)
                    if let banner = bridge.banner {
                        ResetBannerRow(banner: banner).id(banner.id)
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The rectangle the coordinator lets the mouse through to. The
        // rounded silhouette left two corners that took the click and did
        // nothing with it.
        .contentShape(Rectangle())
        // Where the pointer is comes from the coordinator: the tracking
        // area misses a pointer that arrives and stops, and reports one gone
        // that is over a panel still growing.
        .onHover { _ in coordinator.pointerMayHaveLeft() }
        .onChange(of: bridge.pointerInside) { _, _ in pointerMoved() }
        // Shown under a pointer already resting on it.
        .onAppear { pointerMoved() }
        // A click opens the closed island without the wait. Simultaneous, so
        // the open panel's own buttons and chips still take their clicks.
        .simultaneousGesture(TapGesture().onEnded {
            guard !expanded else { return }
            cancelDwell()
            setExpanded(true)
        })
        // The margin rides the window's own curve. Padding has nothing to
        // interpolate, so an animation scoped to it moved nothing: the
        // silhouette jumped to its new margin while the window had barely
        // set off.
        .animation(Motion.animation(IslandCoordinator.frameCurve(expanded: expanded))) { content in
            content.modifier(IslandMargin(margin: IslandCoordinator.margin(expanded: expanded)))
        }
        .onChange(of: bridge.peek) { _, _ in
            // A window just crossed its warning: open for four seconds, then
            // close again unless the pointer has arrived meanwhile.
            setExpanded(true)
            peekTask?.cancel()
            peekTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, !hovering else { return }
                setExpanded(false)
            }
        }
        .environment(\.colorScheme, .dark)
        .honoursReducedMotion()
    }

    private func pointerMoved() {
        let inside = bridge.pointerInside
        guard inside != hovering else { return }
        hovering = inside
        peekTask?.cancel()
        leaveTask?.cancel()
        leaveTask = nil
        guard inside else {
            if coordinator.isOpen {
                cancelDwell()
                coordinator.setPeeking(false)
                setExpanded(false)
            } else {
                leaveTask = Task { @MainActor in
                    try? await Task.sleep(for: Self.leaveGrace)
                    guard !Task.isCancelled, !hovering else { return }
                    cancelDwell()
                    coordinator.setPeeking(false)
                }
            }
            return
        }
        coordinator.setPeeking(true)
        // Back on an open island — or one still closing — keeps it open.
        if coordinator.isOpen {
            cancelDwell()
            setExpanded(true)
            return
        }
        // Back from a slip: the rest it interrupted is either still
        // counting or ran out while the pointer was off the edge.
        if dwellTask != nil {
            if rested {
                cancelDwell()
                setExpanded(true)
            }
            return
        }
        // Click to open: resting the pointer on the closed island does nothing.
        guard store.experience.islandOpensOnHover else { return }
        dwellTask = Task { @MainActor in
            try? await Task.sleep(for: Self.hoverDelay)
            guard !Task.isCancelled else { return }
            guard hovering else {
                rested = true
                return
            }
            cancelDwell()
            setExpanded(true)
        }
    }

    private func cancelDwell() {
        dwellTask?.cancel()
        dwellTask = nil
        rested = false
    }

    private func setExpanded(_ value: Bool) {
        coordinator.requestExpanded(value) { value in
            // The strip and the panel change places in a fade, under the
            // shape's own move; swapped in one frame, the figures landed at
            // the top of a black block that then shrank round them.
            withAnimation(Motion.animation(.easeOut(duration: 0.16))) { expanded = value }
            // codex-island's beats: the content waits for the shape to be
            // mostly open, and is gone in a tenth of a second on the way out.
            if value {
                withAnimation(Motion.animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.28).delay(0.22))) {
                    contentVisible = true
                }
            } else {
                withAnimation(Motion.animation(.easeOut(duration: 0.10))) { contentVisible = false }
            }
        }
    }

    /// What makes the light run when it is not set to run always: a read in
    /// flight, the pointer on the island, a banner, or a quota near its end.
    private var glowEvent: Bool {
        hovering || bridge.banner != nil || store.islandShown.contains { store.isLoading($0) } || store.isComputingCost || severity != .none || lowQuota != .none
    }

    /// Marks only, the light runs while the figures are out and at no other
    /// time: a strip of two marks with a light round it was not quiet. With
    /// the figures always out, as before: always if set, else on an event.
    private var sweepWanted: Bool {
        if store.experience.islandIconsOnly { return bridge.peeking }
        return store.experience.islandSweepAlways || glowEvent
    }

    private var lowQuota: AlertLevel { store.islandLowQuota }
    private var severity: AlertLevel { store.islandSeverity }

    /// Cobalt at rest; amber or red when a tracked window is past its line.
    private var glowColor: Color {
        if let banner = bridge.banner { return banner.provider.accent }
        switch severity {
        case .none: return lowQuota == .none ? Palette.cobalt : Palette.alert(lowQuota)
        case .warning, .critical: return Palette.alert(max(severity, lowQuota))
        }
    }

    /// Flat against the screen's top edge, 14pt at the bottom corners — the
    /// notch's own curve, and codex-island's.
    static let radius: CGFloat = 14

    private var silhouette: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: Self.radius,
            bottomTrailingRadius: Self.radius,
            topTrailingRadius: 0,
            style: .continuous)
    }
}

/// The glow's room round the silhouette, as a value SwiftUI can animate:
/// each frame of the curve lays the shape out again at the margin between.
private struct IslandMargin: ViewModifier, Animatable {
    var margin: CGFloat

    var animatableData: CGFloat {
        get { margin }
        set { margin = newValue }
    }

    func body(content: Content) -> some View {
        // The opening curve overshoots, and a margin below nothing would
        // push the shape past the window's edge.
        let margin = max(0, margin)
        content
            .padding(.horizontal, margin)
            .padding(.bottom, margin)
    }
}

// MARK: - Reset banner

/// The row under the notch when a window resets: a small ring filling in the
/// provider's colour round its mark, "Limit reset" and which window, and
/// what is left counting up to the new figure.
struct ResetBannerRow: View {
    static let height: CGFloat = 60
    let banner: ResetBanner
    var settled = false
    @State private var arrived: Bool

    init(banner: ResetBanner, settled: Bool = false) {
        self.banner = banner
        self.settled = settled
        _arrived = State(initialValue: settled)
    }

    var body: some View {
        HStack(spacing: Design.space3) {
            ZStack {
                RefillRing(color: banner.provider.accent, from: banner.leftBefore / 100, to: banner.leftNow / 100, lineWidth: 3, delay: 0.5, settled: settled)
                IslandGlyph(id: banner.provider, size: 17, tint: .white)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.t("Limit reset", "额度已重置"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(banner.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }
            Spacer(minLength: Design.space2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                CountUpNumber(from: banner.leftBefore, to: banner.leftNow, delay: 0.55, settled: settled)
                    .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    .foregroundStyle(banner.provider.accent)
                Text(L10n.t("% left", "% 可用"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.58))
            }
        }
        .padding(.horizontal, Design.space4 + 4)
        .frame(height: Self.height)
        .opacity(arrived ? 1 : 0)
        .offset(y: arrived ? 0 : -8)
        .onAppear {
            guard !settled else { return }
            withAnimation(Motion.animation(.easeOut(duration: 0.3).delay(0.22))) { arrived = true }
        }
    }
}


// MARK: - Notch strip

/// The collapsed island on a notched Mac: the figures sit in the dead space
/// either side of the notch instead of in a pill beside it.
///
/// The two sides are mirrored — the figure is always on the outer edge and the
/// mark always against the notch — so the pair reads outward from the middle
/// rather than left-to-right across a gap you cannot draw in. With one slot a
/// side, the slot also carries the reset countdown; with two or three, each
/// is a mark and a figure, nearest the notch first, in the order enabled.
struct NotchStrip: View {
    @ObservedObject var store: UsageStore
    let metrics: IslandCoordinator.NotchMetrics
    var slots: Int = 1
    /// Off, only the marks show, either side of the notch.
    var showsFigures = true

    private var left: [ProviderID] { IslandRoom.columns(store.islandProviders, slots: slots).left }
    private var right: [ProviderID] { IslandRoom.columns(store.islandProviders, slots: slots).right }

    var body: some View {
        let width = metrics.sideWidth(slots: slots, figures: showsFigures)
        HStack(spacing: 0) {
            side(left, mirrored: true)
                .frame(width: width)
                .clipped()
            // The notch itself. Painted black like the rest so the strip reads
            // as one shape continuous with the hardware, not two tabs.
            Color.black.frame(width: metrics.notchWidth)
            side(right, mirrored: false)
                .frame(width: width)
                .clipped()
        }
        .frame(height: metrics.height)
        // The sides ride the window's own curve as it grows and shrinks; the
        // figures come in once there is room for them and leave first.
        .animation(Motion.animation(IslandCoordinator.frameCurve(expanded: showsFigures)), value: showsFigures)
    }

    @ViewBuilder
    private func side(_ ids: [ProviderID], mirrored: Bool) -> some View {
        if slots <= 1 {
            NotchSlot(store: store, id: ids.first, mirrored: mirrored, showsFigure: showsFigures)
        } else {
            HStack(spacing: Design.space2 + 2) {
                // Nearest the notch first: the left side is laid out in
                // reverse so its first provider sits against the middle.
                ForEach(mirrored ? ids.reversed() : ids) { id in
                    NotchMiniSlot(store: store, id: id, showsFigure: showsFigures)
                }
            }
            .padding(.horizontal, Design.space2 + 2)
            .frame(maxWidth: .infinity, alignment: mirrored ? .trailing : .leading)
        }
    }
}

/// Mark and figure, and nothing else: what fits when a side holds two or
/// three providers.
struct NotchMiniSlot: View {
    @ObservedObject var store: UsageStore
    let id: ProviderID
    var showsFigure = true

    var body: some View {
        HStack(spacing: 4) {
            IslandGlyph(id: id, size: 13, tint: Color(hex: id.accentHex))
            if showsFigure {
                figure.transition(.figureReveal)
            }
        }
    }

    @ViewBuilder
    private var figure: some View {
        Group {
            if let used = store.headlinePercent(for: id, on: .island) {
                let shown = store.meterMode.shownPercent(fromUsed: used)
                Text(QuotaFormat.percent(shown))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: id.accentHex))
            } else if let balance = store.balanceFigure(for: id) {
                // A balance has no percentage; its amount is the reading.
                Text(balance)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: id.accentHex))
            } else {
                Text("—")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
    }
}

extension AnyTransition {
    /// The figures beside the notch: in a beat after the strip starts to
    /// widen, out at once before it narrows.
    @MainActor static var figureReveal: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(Motion.animation(.easeOut(duration: 0.18).delay(0.06))),
            removal: .opacity.animation(Motion.animation(.easeOut(duration: 0.08))))
    }
}

struct NotchSlot: View {
    @ObservedObject var store: UsageStore
    let id: ProviderID?
    let mirrored: Bool
    var showsFigure = true

    var body: some View {
        // The percentage over the time to reset, in one column — after
        // codex-island, whose strip is narrower for it — with the mark against
        // the notch and the column leaning outward.
        HStack(spacing: 6) {
            if mirrored {
                if showsFigure { column.transition(.figureReveal) }
                glyph
            } else {
                glyph
                if showsFigure { column.transition(.figureReveal) }
            }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: mirrored ? .trailing : .leading)
    }

    // MARK: Pieces

    @ViewBuilder
    private var glyph: some View {
        if let id {
            // The mark in the brand colour, the same one the figure wears, so
            // each side of the notch reads as one thing in one colour. `tint`
            // only reaches the monochrome marks: Claude stays terracotta and
            // Gemini four-colour either way; Codex is the OpenAI knot in blue.
            IslandGlyph(id: id, size: 14, tint: Color(hex: id.accentHex))
        }
    }

    @ViewBuilder
    private var column: some View {
        if id != nil {
            VStack(alignment: mirrored ? .trailing : .leading, spacing: 1) {
                figure.frame(height: 12)
                tick.frame(height: 11)
            }
            .lineLimit(1)
            .fixedSize()
        }
    }

    @ViewBuilder
    private var figure: some View {
        if let id, let percent = shownPercent {
            Text(QuotaFormat.percent(percent))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                // Raw brand colour: every accent is required to clear 4.5:1 on
                // black, asserted in ProviderRegistryTests.
                .foregroundStyle(Color(hex: id.accentHex))
        } else if let id, let balance = store.balanceFigure(for: id) {
            // A prepaid provider: its balance is the reading, as in the
            // two- and three-slot strip.
            Text(balance)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: id.accentHex))
        } else {
            Text("—")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.4))
        }
    }

    @ViewBuilder
    private var tick: some View {
        if let resetsAt {
            Text(QuotaFormat.tick(to: resetsAt))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    // MARK: Data

    private var snapshot: UsageSnapshot? {
        guard let id else { return nil }
        return store.displayPhase(for: id)?.snapshot
    }

    /// Follows the same remaining/used preference as the menu-bar glyph — both
    /// are the same glanceable role and disagreeing would be a bug report.
    private var shownPercent: Double? {
        id.flatMap { store.headlinePercent(for: $0, on: .island) }.map { store.meterMode.shownPercent(fromUsed: $0) }
    }

    private var resetsAt: Date? {
        id.flatMap { store.headlineWindow(for: $0, on: .island) }?.resetsAt
    }
}


// MARK: - Glow

/// codex-island's halo: a soft coloured shadow round the silhouette and a
/// light that orbits its outline. Cobalt at rest, amber or red past the
/// alert lines; the sweep pauses when nobody can see the island.
struct IslandGlow: View {
    let shape: UnevenRoundedRectangle
    let color: Color
    /// Halo on.
    let ambient: Bool
    /// Orbiting light on.
    let sweeping: Bool

    var body: some View {
        ZStack {
            if sweeping {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let rotation = (context.date.timeIntervalSinceReferenceDate * 100).truncatingRemainder(dividingBy: 360)
                    shape
                        .stroke(
                            AngularGradient(
                                gradient: Gradient(stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: color.opacity(0), location: 0.55),
                                    .init(color: color, location: 0.78),
                                    .init(color: .white.opacity(0.95), location: 0.92),
                                    .init(color: color.opacity(0), location: 1),
                                ]),
                                center: .center,
                                angle: .degrees(rotation)),
                            lineWidth: 4)
                        .blur(radius: 3)
                }
                .transition(.opacity)
            }
            shape
                .fill(Color.black)
                .shadow(color: color.opacity(ambient ? 0.35 : 0), radius: 14)
        }
        .animation(.easeInOut(duration: 0.45), value: color)
        .animation(.easeInOut(duration: 0.25), value: ambient)
        .animation(.easeInOut(duration: 0.25), value: sweeping)
        .allowsHitTesting(false)
    }
}

/// A quota nearly out: the outline brightens and dims about once a second,
/// amber for the last 15%, red for the last 5%. Drawn under the black like
/// the glow, so only the outer half of the line and its bloom show. Held
/// steady under Reduce Animations and when nobody can see it.
struct LowQuotaFlash<S: Shape>: View {
    let shape: S
    let color: Color
    var animating = true

    /// Seconds from bright to dim and back.
    static var period: Double { 1.2 }

    @State private var dim = false

    var body: some View {
        let live = animating && !Motion.reduced
        // One animation Core Animation runs on the layer, not a frame drawn
        // 30 times a second: the stroke and its bloom are rendered once and
        // only the opacity moves (issue #5).
        shape
            .stroke(color, lineWidth: 4)
            .shadow(color: color.opacity(0.9), radius: 7)
            .opacity(live && dim ? 0.25 : 1)
            .animation(
                live ? .easeInOut(duration: Self.period / 2).repeatForever(autoreverses: true) : .default,
                value: dim)
            .onAppear { dim = live }
            .onChange(of: live) { _, now in dim = now }
            .allowsHitTesting(false)
    }
}

/// Hosts the island: first click counts, and a two-finger horizontal swipe
/// (or shift-scroll) turns the open panel's pages.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    weak var coordinator: IslandCoordinator?
    private var swipeX: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        guard let coordinator, coordinator.expanded else { return super.scrollWheel(with: event) }
        // The glide after a swipe is not a swipe: counted, one flick turned
        // two pages.
        guard event.momentumPhase.isEmpty else { return }
        let horizontal = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : (event.modifierFlags.contains(.shift) ? event.scrollingDeltaY : 0)
        switch event.phase {
        case .began: swipeX = 0
        case .changed: swipeX += horizontal
        case .ended:
            if abs(swipeX) > 40 { coordinator.turnPage(swipeX < 0 ? 1 : -1) }
            swipeX = 0
        default:
            if event.phase.isEmpty, abs(horizontal) > 2 { coordinator.turnPage(horizontal < 0 ? 1 : -1) }
        }
    }
}

extension IslandCoordinator {
    func turnPage(_ step: Int) {
        bridge.turnPage(step, store: store)
    }
}


/// The island uses the same provider artwork as cards, settings and widgets.
struct IslandGlyph: View {
    let id: ProviderID
    var size: CGFloat
    var tint: Color

    var body: some View {
        ProviderGlyph(id: id, size: size, tint: tint)
    }
}
