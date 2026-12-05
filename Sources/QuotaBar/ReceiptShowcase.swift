import AppKit
import AVFoundation
import SwiftUI
import QuotaCore

// MARK: - The sound of tearing

/// Paper ripping along the printer's cutter, from `Resources/sounds`.
@MainActor
enum TearSound {
    private static var player: AVAudioPlayer?

    private static let url: URL? = {
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("sounds/tear.wav"))
        }
        // The bare dev binary reads SwiftPM's resource bundle beside it.
        let bundle = Bundle.main.bundleURL.appendingPathComponent("QuotaBar_QuotaBar.bundle")
        candidates.append(bundle.appendingPathComponent("sounds/tear.wav"))
        candidates.append(bundle.appendingPathComponent("Contents/Resources/sounds/tear.wav"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }()

    static func play() {
        guard let url else { return }
        player?.stop()
        player = try? AVAudioPlayer(contentsOf: url)
        player?.volume = 0.7
        player?.play()
    }
}

// MARK: - Shown off

/// Where a torn receipt can go.
enum ReceiptShareTarget: String, CaseIterable, Identifiable {
    case x
    case weibo
    case wechat
    case telegram
    case airdrop
    case save
    case more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .x: "X"
        case .weibo: L10n.t("Weibo", "微博")
        case .wechat: L10n.t("WeChat", "微信")
        case .telegram: "Telegram"
        case .airdrop: "AirDrop"
        case .save: L10n.t("Save", "保存")
        case .more: L10n.t("More", "更多")
        }
    }

    /// Web share pages take text and a link, not a picture: the picture
    /// goes on the clipboard to paste in.
    func page(text: String, site: String) -> URL? {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#?"))
        let text = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let site = site.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        switch self {
        case .x: return URL(string: "https://twitter.com/intent/tweet?text=\(text)&url=\(site)")
        case .weibo: return URL(string: "https://service.weibo.com/share/share.php?title=\(text)&url=\(site)")
        case .telegram: return URL(string: "https://t.me/share/url?url=\(site)&text=\(text)")
        default: return nil
        }
    }
}

/// The torn receipt held up to the light: it flies up out of the printer,
/// tilts after the pointer with a foil sheen running over it, and the ways
/// to send it sit underneath.
struct ReceiptShowcase: View {
    let image: NSImage
    let file: URL
    let onSave: () -> Void
    let onClose: () -> Void

    @State private var shown = false
    @State private var tilt = CGSize.zero
    @State private var sweep = false
    @State private var glow = false
    @State private var toast: String?
    @State private var moreAnchor = ControlAnchor.Handle()

    private static let titlebar: CGFloat = 38

    var body: some View {
        GeometryReader { proxy in
            let room = CGSize(width: proxy.size.width - 72, height: proxy.size.height - Self.titlebar - 140)
            let scale = min(1, room.width / max(1, image.size.width), room.height / max(1, image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            VStack(spacing: 0) {
                Spacer(minLength: Self.titlebar)
                card(size)
                Spacer(minLength: 18)
                targets
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 24)
                    .animation(Motion.animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.18)), value: shown)
                Spacer(minLength: 0).frame(height: 26)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(backdrop)
        .overlay(alignment: .topTrailing) { closeButton }
        .overlay(alignment: .bottom) { toastView }
        .onAppear {
            withAnimation(Motion.animation(.spring(response: 0.55, dampingFraction: 0.72))) { shown = true }
            guard !Motion.reduced else { return }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: false).delay(0.5)) { sweep = true }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { glow = true }
        }
    }

    // MARK: Pieces

    private var backdrop: some View {
        ZStack {
            Color.black.opacity(shown ? 0.82 : 0)
            RadialGradient(colors: [Color(hex: "FFD9A0").opacity(glow ? 0.22 : 0.12), .clear],
                           center: .center, startRadius: 10, endRadius: 320)
                .opacity(shown ? 1 : 0)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { close() }
    }

    private func card(_ size: CGSize) -> some View {
        let paper = Image(nsImage: image).resizable().interpolation(.high)
        return paper
            .frame(width: size.width, height: size.height)
            // Foil: a rainbow that shifts as the receipt turns.
            .overlay {
                LinearGradient(colors: [
                    Color(hex: "FF9AD5").opacity(0.35), Color(hex: "8FE3FF").opacity(0.35),
                    Color(hex: "FFF59A").opacity(0.3), Color(hex: "B59CFF").opacity(0.35),
                ], startPoint: UnitPoint(x: 0.5 + tilt.width * 1.6 - 0.5, y: 0 + tilt.height),
                   endPoint: UnitPoint(x: 0.5 + tilt.width * 1.6 + 0.5, y: 1 + tilt.height))
                    .blendMode(.multiply)
                    .opacity(0.16 + Double(abs(tilt.width) + abs(tilt.height)) * 0.7)
                    .mask(paper)
                    .allowsHitTesting(false)
            }
            // A band of light running across now and then.
            .overlay {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.35),
                    .init(color: Color(hex: "8FE3FF").opacity(0.55), location: 0.46),
                    .init(color: Color(hex: "FF9AD5").opacity(0.55), location: 0.54),
                    .init(color: .clear, location: 0.65),
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .frame(width: size.width * 3, height: size.height)
                    .offset(x: sweep ? size.width * 1.6 : -size.width * 1.6)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .blendMode(.multiply)
                    .mask(paper)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.6), radius: 26, y: 16)
            .shadow(color: Color(hex: "FFD9A0").opacity(glow ? 0.28 : 0.12), radius: 34)
            .rotation3DEffect(.degrees(Double(-tilt.height) * 14), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .rotation3DEffect(.degrees(Double(tilt.width) * 18), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    withAnimation(.interactiveSpring(response: 0.3, dampingFraction: 0.7)) {
                        tilt = CGSize(width: point.x / size.width - 0.5, height: point.y / size.height - 0.5)
                    }
                case .ended:
                    withAnimation(.spring(response: 0.6, dampingFraction: 0.55)) { tilt = .zero }
                }
            }
            .scaleEffect(shown ? 1 : 0.5)
            .rotationEffect(.degrees(shown ? 0 : -10))
            .offset(y: shown ? 0 : 280)
            .opacity(shown ? 1 : 0)
    }

    private var targets: some View {
        HStack(spacing: 8) {
            ForEach(ReceiptShareTarget.allCases) { target in
                Button { send(target) } label: {
                    VStack(spacing: 6) {
                        icon(target)
                            .frame(width: 42, height: 42)
                            .background(Circle().fill(.white.opacity(0.1)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                        Text(target.title)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .frame(width: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ShowcaseKeyStyle())
                .background(target == .more ? ControlAnchor(handle: moreAnchor) : nil)
            }
        }
    }

    @ViewBuilder
    private func icon(_ target: ReceiptShareTarget) -> some View {
        Group {
            switch target {
            case .x: Text("𝕏").font(.system(size: 18, weight: .bold))
            case .weibo: Text(L10n.t("Wb", "微博")).font(.system(size: 11, weight: .heavy))
            case .wechat: Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 14))
            case .telegram: Image(systemName: "paperplane.fill").font(.system(size: 15))
            case .airdrop: Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 15, weight: .semibold))
            case .save: Image(systemName: "square.and.arrow.down").font(.system(size: 15, weight: .medium))
            case .more: Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
            }
        }
        .foregroundStyle(.white.opacity(0.92))
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .padding(.top, 8)
        .padding(.trailing, 12)
        .opacity(shown ? 1 : 0)
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(.white.opacity(0.16)))
                .padding(.bottom, 4)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    // MARK: Actions

    private func close() {
        withAnimation(Motion.animation(.easeIn(duration: 0.2))) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Motion.reduced ? 0 : 0.2)) { onClose() }
    }

    private func send(_ target: ReceiptShareTarget) {
        let text = L10n.t("My AI receipt #QuotaBar", "我的 AI 小票 #QuotaBar")
        switch target {
        case .x, .weibo, .telegram:
            copyImage()
            if let url = target.page(text: text, site: ReceiptStyle.site) { NSWorkspace.shared.open(url) }
            flash(L10n.t("Image copied — paste it in", "图片已复制，粘贴即可"))
        case .wechat:
            copyImage()
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tencent.xinWeChat") {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
            flash(L10n.t("Image copied — paste it in", "图片已复制，粘贴即可"))
        case .airdrop:
            NSSharingService(named: .sendViaAirDrop)?.perform(withItems: [file])
        case .save:
            onSave()
        case .more:
            guard let view = moreAnchor.nsView else { return }
            NSSharingServicePicker(items: [file]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        }
    }

    private func copyImage() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    private func flash(_ message: String) {
        withAnimation(.easeOut(duration: 0.2)) { toast = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation(.easeIn(duration: 0.25)) { if toast == message { toast = nil } }
        }
    }
}

private struct ShowcaseKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
