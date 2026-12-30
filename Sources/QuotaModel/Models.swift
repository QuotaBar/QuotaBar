import Foundation

// MARK: - Presentation

public enum Presentation: String, Codable, CaseIterable, Identifiable, Sendable {
    case menuBar
    case island
    case edgeDock

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .menuBar: L10n.t("Menu bar only", "仅菜单栏")
        case .island: L10n.t("Notch island", "刘海岛")
        case .edgeDock: L10n.t("Edge dock", "边缘停靠")
        }
    }
}

// MARK: - Menu bar icon styles

public enum MenuBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case ring
    /// One bar for each provider picked for the menu bar, up to three,
    /// stacked like the app's own mark.
    case bars
    /// One ring for each provider picked, up to three, one inside the next.
    case rings
    case percent

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ring: L10n.t("Ring", "圆环")
        case .bars: L10n.t("Bars", "数据条")
        case .rings: L10n.t("Rings", "同心圆环")
        case .percent: L10n.t("Percent", "数字")
        }
    }

    /// True when the glyph draws a meter for each provider picked, rather
    /// than one figure for all of them.
    public var showsSeveral: Bool { self == .bars || self == .rings }

    /// The most providers a several-meter glyph draws: past three, a 22pt
    /// menu bar has no room for a mark that can still be read.
    public static let maxProviders = 3
}

// MARK: - What the meter fills with

/// Whether the menu-bar meter fills with what is left or what is spent.
///
/// Defaults to `.remaining`: an almost-empty bar reads as "nothing left" to
/// anyone who has ever looked at a battery or a signal indicator, which is the
/// opposite of what a low *usage* figure means.
public enum MeterMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case remaining
    case used

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .remaining: L10n.t("Remaining", "剩余")
        case .used: L10n.t("Used", "已用")
        }
    }

    /// Converts a used-percentage into the value the icon should show.
    public func shownPercent(fromUsed used: Double) -> Double {
        let clamped = min(max(used, 0), 100)
        return self == .remaining ? 100 - clamped : clamped
    }

    /// "64% left" or "36% used", from what is used, the way this mode says it.
    public func figureText(fromUsed used: Double) -> String {
        let shown = QuotaFormat.percent(shownPercent(fromUsed: used))
        return self == .used ? L10n.t("\(shown) used", "已用 \(shown)") : L10n.t("\(shown) left", "剩余 \(shown)")
    }
}

/// Whether the desktop card shows every enabled provider or the pinned one.
public enum WidgetScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case all
    case pinned

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: L10n.t("All", "全部")
        case .pinned: L10n.t("Pinned one", "钉住的一个")
        }
    }
}

/// What the menu-bar item shows: a reading, the app's own mark, or nothing.
public enum MenuBarIconMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case meter
    /// openusage's text strip: each provider's mark and its figure.
    case text
    case logo
    case hidden

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .meter: L10n.t("Reading", "用量图标")
        case .text: L10n.t("Marks and figures", "logo 加数字")
        case .logo: L10n.t("Logo", "应用 Logo")
        case .hidden: L10n.t("Hidden", "隐藏")
        }
    }
}

/// What happens when a newer build is found.
public enum UpdatePolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Download and verify in the background as soon as a version is found,
    /// so Install and Relaunch on the update card is instant. Nothing is
    /// replaced until that click. (Raw value kept: stored configs say "automatic".)
    case automatic
    /// Show the card and download only once Install and Relaunch is clicked.
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: L10n.t("Download in background", "后台下载")
        case .manual: L10n.t("Download when I install", "安装时再下载")
        }
    }
}

/// How a quota bar is drawn: one filled capsule, or a row of segments that
/// light up in turn — codex-island's "阶梯", which the owner prefers.
public enum MeterStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case continuous
    case stepped

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .continuous: L10n.t("Continuous", "连续")
        case .stepped: L10n.t("Stepped", "阶梯")
        }
    }
}

// MARK: - Brand theme

/// Neutral accent, deliberately: the panel already carries eleven provider
/// brand colours, and a twelfth competing hue makes none of them legible.
///
/// The pair inverts between appearances — a graphite selection block would
/// disappear into a dark window, so dark mode gets a light block with dark
/// ink instead.
public enum QuotaTheme {
    public static let accentHex = "3F3F46"
    /// Text drawn on top of the accent. Kept in step with it, or the selected
    /// tile becomes unreadable.
    public static let inkHex = "FFFFFF"

    public static let accentDarkHex = "E4E4E7"
    public static let inkDarkHex = "18181B"

    private static func channels(_ hex: String) -> (Double, Double, Double) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        return (
            Double((value >> 16) & 0xFF) / 255,
            Double((value >> 8) & 0xFF) / 255,
            Double(value & 0xFF) / 255)
    }

    /// WCAG relative luminance, so the floor means the same thing for every hue
    /// — a plain average calls yellow and blue equally bright.
    public static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    public static func luminance(hex: String) -> Double {
        let (r, g, b) = channels(hex)
        return luminance(r, g, b)
    }

    /// WCAG contrast ratio of a colour against pure black — the ground the
    /// notch strip, the dock and the widget all draw on.
    ///
    /// Every `accentHex` is required to clear 4.5:1 here (`ProviderRegistryTests`).
    /// Enforcing it as an invariant beats lifting the colour at draw time: a
    /// brand colour that has to be altered to be readable is the wrong brand
    /// colour, and silently mutating it hides that from whoever picked it.
    public static func contrastOnBlack(hex: String) -> Double {
        contrast(hex, against: "000000")
    }

    /// WCAG contrast ratio between two colours.
    public static func contrast(_ a: String, against b: String) -> Double {
        let ya = luminance(hex: a)
        let yb = luminance(hex: b)
        return (max(ya, yb) + 0.05) / (min(ya, yb) + 0.05)
    }
}

/// How much the desktop widget shows.
public enum WidgetDensity: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Rings only — the smallest thing that still says which provider.
    case compact
    /// Rings with their figures.
    case standard
    /// Adds a row per quota window.
    case detailed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: L10n.t("Compact", "紧凑")
        case .standard: L10n.t("Standard", "标准")
        case .detailed: L10n.t("Detailed", "详细")
        }
    }
}

/// Which screen edge the dock attaches to.
public enum DockEdge: String, Codable, CaseIterable, Identifiable, Sendable {
    case right
    case left

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .right: L10n.t("Right", "右侧")
        case .left: L10n.t("Left", "左侧")
        }
    }
}

// MARK: - Provider identity

public enum ProviderID: String, CaseIterable, Codable, Sendable, Identifiable {
    // The raw values are what is stored, so the order here is only the order
    // lists show. `moonshot` (the Kimi open platform's API balance) was
    // dropped: Kimi Code is the Kimi that matters here, and a config that
    // still names it loses just that entry on decode. `gemini` (the Gemini
    // CLI's quota) was folded into `antigravity` in October 2026: Google moved
    // its Pro, Ultra and free users from the Gemini CLI to Antigravity on
    // 2026-06-18, so the two cards showed one account twice; the Gemini CLI's
    // sign-in is now the Antigravity card's last way in (`renamed`). The
    // Gemini app's own limits are another quota, hence `gemini-app`: the old
    // id must go on meaning Antigravity.
    case codex
    case claude
    case cursor
    case kimi
    case zai
    case opencodeGo = "opencode-go"
    case minimax
    case antigravity
    case geminiApp = "gemini-app"
    case manus
    case deepseek
    case grok
    case qwen
    case alibaba
    case volcengine
    case zhipu
    case copilot
    case openrouter
    case mimo
    case qoder
    case windsurf
    case kiro
    case claudePlatform = "claude-platform"
    case openai
    case trae
    case siliconflow
    case cline
    case kilo
    case zed
    case warp
    case jetbrains
    case augment
    case amp
    case factory
    case nous
    case commandCode = "commandcode"

    public var id: String { rawValue }

    /// Ids since folded into another provider, and the one that took them:
    /// a config, a pick or a synced reading that names the old id means the
    /// new one.
    public static let renamed = ["gemini": ProviderID.antigravity]

    /// The provider an id stored by this or an older version names.
    public init?(stored raw: String) {
        if let id = ProviderID(rawValue: raw) { self = id } else if let id = Self.renamed[raw] { self = id } else { return nil }
    }

    /// Written from public implementations and not yet confirmed against a
    /// live account; Settings says so beside the name.
    public var isExperimental: Bool {
        switch self {
        case .volcengine, .zhipu, .openrouter, .mimo, .qoder, .windsurf, .kiro: true
        case .claudePlatform, .openai, .trae, .siliconflow, .cline, .kilo, .zed, .warp, .jetbrains, .augment, .amp, .factory, .nous, .commandCode: true
        default: false
        }
    }

    /// Brand names stay untranslated in both languages.
    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .cursor: "Cursor"
        case .kimi: "Kimi Code"
        case .zai: "z.ai"
        case .opencodeGo: "OpenCode Go"
        case .minimax: "MiniMax"
        case .manus: "Manus"
        case .deepseek: "DeepSeek"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .geminiApp: L10n.t("Gemini app", "Gemini 应用")
        case .qwen: L10n.t("Qwen", "千问")
        case .alibaba: L10n.t("Alibaba Cloud Model Studio", "阿里云百炼")
        case .volcengine: L10n.t("Volcengine Ark", "火山方舟")
        case .zhipu: L10n.t("Zhipu GLM", "智谱 GLM")
        case .copilot: "GitHub Copilot"
        case .openrouter: "OpenRouter"
        case .mimo: L10n.t("Xiaomi MiMo", "小米 MiMo")
        case .qoder: "Qoder"
        case .windsurf: "Windsurf"
        case .kiro: "Kiro"
        case .claudePlatform: "Claude Platform"
        case .openai: "OpenAI API"
        case .trae: L10n.t("Trae CN", "Trae 国内版")
        case .siliconflow: L10n.t("SiliconFlow", "硅基流动")
        case .cline: "Cline"
        case .kilo: "Kilo Code"
        case .zed: "Zed"
        case .warp: "Warp"
        case .jetbrains: "JetBrains AI"
        case .augment: "Augment"
        case .amp: "Amp"
        case .factory: "Factory Droid"
        case .nous: "Nous Portal"
        case .commandCode: "Command Code"
        }
    }

    /// SF Symbol placeholder used as the provider glyph in the menu grid.
    public var symbolName: String {
        switch self {
        case .codex: "terminal"
        case .claude: "sparkles"
        case .cursor: "cursorarrow.rays"
        // Not `textformat`: SF Symbols localises that one, so the fallback
        // draws the literal word "格式" under a Chinese locale.
        case .kimi: "moon.stars"
        case .zai: "z.square"
        case .opencodeGo: "curlybraces"
        case .minimax: "square.stack.3d.up"
        case .manus: "hand.raised"
        case .deepseek: "magnifyingglass"
        case .grok: "bolt"
        case .antigravity: "arrow.up.circle"
        case .geminiApp: "star"
        case .qwen: "cloud"
        case .alibaba: "cloud.fill"
        case .volcengine: "mountain.2"
        case .zhipu: "circle.hexagongrid"
        case .copilot: "person.2.wave.2"
        case .openrouter: "arrow.triangle.branch"
        case .mimo: "m.square"
        case .qoder: "q.circle"
        case .windsurf: "wind"
        case .kiro: "k.circle"
        case .claudePlatform: "creditcard"
        case .openai: "dollarsign.circle"
        case .trae: "t.square"
        case .siliconflow: "s.circle"
        case .cline: "sparkles.rectangle.stack"
        case .kilo: "k.square"
        case .zed: "chevron.left.forwardslash.chevron.right"
        case .warp: "terminal.fill"
        case .jetbrains: "brain"
        case .augment: "a.circle"
        case .amp: "bolt.circle"
        case .factory: "gearshape.2"
        case .nous: "atom"
        case .commandCode: "command"
        }
    }

    /// Hex accent color used for progress bars / underlines (CodexBar-style per-provider tint).
    public var accentHex: String {
        switch self {
        case .codex: "0A84FF"
        case .claude: "D97757"
        case .cursor: "30B6A5"
        case .kimi: "FF7A45"
        case .zai: "8E8EF7"
        case .opencodeGo: "5B8DEF"
        case .minimax: "E5484D"
        case .manus: "B08968"
        case .deepseek: "4D9F7B"
        case .grok: "22C55E"
        case .antigravity: "8AB4F8"
        case .geminiApp: "4285F4"
        case .qwen: "C084FC"
        case .alibaba: "FF7A1A"
        case .volcengine: "5B9BFF"
        case .zhipu: "7C95FF"
        case .copilot: "B79CFF"
        case .openrouter: "8F9BFF"
        case .mimo: "FF7A00"
        case .qoder: "34D399"
        case .windsurf: "4FE3B8"
        case .kiro: "B08CFF"
        case .claudePlatform: "CC7C5E"
        case .openai: "10A37F"
        case .trae: "4D7CFE"
        case .siliconflow: "9B6BFF"
        case .cline: "5487C8"
        case .kilo: "F27027"
        case .zed: "409CFF"
        case .warp: "C7AEFF"
        case .jetbrains: "FF3399"
        case .augment: "1AA049"
        case .amp: "F34E3F"
        case .factory: "FF6B35"
        case .nous: "7C5CFF"
        case .commandCode: "A374F0"
        }
    }

    /// Web console where the user can manage the account / grab credentials.
    public var dashboardURL: URL? {
        switch self {
        case .codex: URL(string: "https://chatgpt.com/codex")
        case .claude: URL(string: "https://claude.ai")
        case .cursor: URL(string: "https://cursor.com/dashboard")
        case .kimi: URL(string: "https://www.kimi.com/code/console")
        case .zai: URL(string: "https://z.ai/manage-apikey/coding-plan/personal/my-plan")
        case .opencodeGo: URL(string: "https://opencode.ai")
        case .minimax: URL(string: "https://platform.minimax.io/user-center/payment/coding-plan")
        case .manus: URL(string: "https://manus.im")
        case .deepseek: URL(string: "https://platform.deepseek.com/usage")
        case .grok: URL(string: "https://grok.com")
        case .antigravity: URL(string: "https://antigravity.google")
        case .geminiApp: URL(string: "https://gemini.google.com/usage")
        case .qwen: URL(string: "https://home.qwencloud.com/billing/subscription/token-plan-individual")
        case .alibaba: URL(string: "https://bailian.console.aliyun.com/cn-beijing?tab=plan#/efm/subscription/overview")
        case .volcengine: URL(string: "https://console.volcengine.com/ark/region:ark+cn-beijing/openManagement")
        case .zhipu: URL(string: "https://bigmodel.cn/coding-plan/personal/usage")
        case .copilot: URL(string: "https://github.com/settings/copilot")
        case .openrouter: URL(string: "https://openrouter.ai/settings/credits")
        case .mimo: URL(string: "https://mimo.mi.com/platform/console/balance")
        case .qoder: URL(string: "https://qoder.com/account/usage")
        case .windsurf: URL(string: "https://windsurf.com/subscription/usage")
        case .kiro: URL(string: "https://app.kiro.dev/account/usage")
        case .claudePlatform: URL(string: "https://platform.claude.com/settings/billing")
        case .openai: URL(string: "https://platform.openai.com/usage")
        case .trae: URL(string: "https://www.trae.cn/dashboard#usage")
        case .siliconflow: URL(string: "https://cloud.siliconflow.cn/me/expensebill")
        case .cline: URL(string: "https://app.cline.bot/dashboard/subscription?personal=true")
        case .kilo: URL(string: "https://app.kilo.ai/usage")
        case .zed: URL(string: "https://zed.dev/account")
        case .warp: URL(string: "https://app.warp.dev/settings/billing")
        case .jetbrains: URL(string: "https://account.jetbrains.com/licenses")
        case .augment: URL(string: "https://app.augmentcode.com/account/subscription")
        case .amp: URL(string: "https://ampcode.com/settings")
        case .factory: URL(string: "https://app.factory.ai/settings/billing")
        case .nous: URL(string: "https://portal.nousresearch.com")
        case .commandCode: URL(string: "https://commandcode.ai/studio")
        }
    }

    /// nil = credentials are discovered locally (CLI login files / Keychain).
    public var credentialHint: String? {
        switch self {
        case .codex, .claude, .antigravity, .geminiApp:
            return nil
        case .qwen:
            return L10n.t(
                "Full Cookie header from home.qwencloud.com, signed in (DevTools → Network → any request → Cookie).",
                "home.qwencloud.com 登录后的完整 Cookie 头（开发者工具 → 网络 → 任一请求 → Cookie）。")
        case .grok:
            return L10n.t(
                "Optional override; otherwise read from ~/.grok/auth.json (grok CLI login). Grok Bot paid for with SuperGrok is read from the Grok Bot app.",
                "可选覆盖；留空则读取 ~/.grok/auth.json（grok CLI 登录后生成）。用 SuperGrok 开通的 Grok Bot 从 Grok Bot 应用读取。")
        case .cursor:
            return L10n.t(
                "Automatic if Cursor (now Grok Build) or a browser is signed in to cursor.com. Otherwise paste the WorkosCursorSessionToken cookie (DevTools → Application → Cookies → cursor.com).",
                "已登录 Cursor（现名 Grok Build）或在浏览器里登录 cursor.com 时自动读取；否则粘贴 WorkosCursorSessionToken cookie（开发者工具 → 应用 → Cookie → cursor.com）。")
        case .kimi:
            return L10n.t(
                "1. Automatic if the Kimi Code app or CLI (`kimi`) is signed in, China or Global edition; QuotaBar renews the sign-in Kimi Code uses while QuotaBar runs. The older Python CLI's sign-in in ~/.kimi is only read.\n2. Or paste a Kimi Code API key, from the Kimi Code console of your edition (kimi.com or kimi.ai).\n3. Or paste a kimi-auth cookie from kimi.com or kimi.ai (DevTools → Application → Cookies); the edition is found by itself.\nSomething pasted is used before the sign-in on this Mac.",
                "1. 已登录 Kimi Code 应用或 CLI（`kimi`）时自动读取，国内版、国际版均可；QuotaBar 运行时会续期 Kimi Code 正在使用的登录。旧版 Python CLI 在 ~/.kimi 的登录只读取。\n2. 或粘贴 Kimi Code API Key，在你所用版本的 Kimi Code 控制台（kimi.com 或 kimi.ai）获取。\n3. 或粘贴 kimi.com 或 kimi.ai 的 kimi-auth cookie（开发者工具 → 应用 → Cookie），版本自动识别。\n粘贴的凭据优先于本机登录使用。")
        case .zai:
            return L10n.t(
                "1. Automatic if ZCode is signed in to z.ai; ZCode need not be open.\n2. Or paste an API key (z.ai → API Keys).\nSomething pasted is used before the sign-in on this Mac.",
                "1. 已登录 ZCode（z.ai 账号）时自动读取，不需要打开 ZCode。\n2. 或粘贴 API Key（z.ai → API Keys）。\n粘贴的凭据优先于本机登录使用。")
        case .opencodeGo:
            return L10n.t(
                "Automatic if the opencode CLI is signed in. Otherwise paste a session token or Cookie header from opencode.ai.",
                "已登录 opencode CLI 时自动读取；否则粘贴 opencode.ai 的会话 token 或 Cookie 头。")
        case .minimax:
            return L10n.t(
                "1. Automatic if MiniMax Code is signed in, Global or China edition; QuotaBar renews the sign-in while it runs, so MiniMax Code need not be open.\n2. Or paste an API token or full Cookie header from platform.minimax.io.\nSomething pasted is used before the sign-in on this Mac.",
                "1. 已登录 MiniMax Code 时自动读取，国际版、国内版均可；QuotaBar 运行时会自动续期登录，不需要打开 MiniMax Code。\n2. 或粘贴 platform.minimax.io 的 API token 或完整 Cookie 头。\n粘贴的凭据优先于本机登录使用。")
        case .manus:
            return L10n.t("Session token (Bearer) from manus.im.", "manus.im 的会话 token（Bearer）。")
        case .deepseek:
            return L10n.t(
                "API key (platform.deepseek.com → API Keys). Shows the balance, and recent usage worked out from how it falls.",
                "API Key（platform.deepseek.com → API Keys）。显示余额，最近用量按余额的减少估算。")
        case .alibaba:
            return L10n.t(
                "Token Plan uses the Bailian CLI. Run `bl auth login --oauth` and leave the credential empty.\nFor the older Coding Plan, sign in below or paste the full console Cookie. A saved Cookie takes priority.",
                "Token Plan 使用百炼 CLI。请运行 `bl auth login --oauth` 登录，凭据留空。\n旧版 Coding Plan 可在下方用浏览器登录或粘贴控制台的完整 Cookie。已保存的 Cookie 优先。")
        case .zhipu:
            return L10n.t("API key (bigmodel.cn → API Keys).", "API Key（bigmodel.cn → API Keys）。")
        case .copilot:
            return L10n.t(
                "Optional; otherwise the GitHub CLI's sign-in is used (`gh auth login`).",
                "可选；留空则使用 GitHub CLI 的登录（`gh auth login`）。")
        case .openrouter:
            return L10n.t(
                "API key (openrouter.ai → Keys) for the credits and that key's spend, or a provisioning key (Settings → Provisioning Keys) for every key's spend.",
                "API Key（openrouter.ai → Keys）显示余额和这个 Key 的花费；填管理密钥（Settings → Provisioning Keys）可以看到所有 Key 的花费。")
        case .mimo:
            return L10n.t(
                "Full Cookie header from mimo.mi.com, signed in (needs mimo-mi-st_serviceToken and userId).",
                "mimo.mi.com 登录后的完整 Cookie 头（需含 mimo-mi-st_serviceToken 和 userId）。")
        case .qoder:
            return L10n.t(
                "Automatic if the Qoder app is signed in; Qoder need not be open. Or paste a full Cookie header from qoder.com, signed in.",
                "已登录 Qoder 应用时自动读取，不需要打开 Qoder。或粘贴 qoder.com 登录后的完整 Cookie 头。")
        case .claudePlatform:
            return L10n.t("Optional; otherwise the platform.claude.com sign-in in Chrome, Edge, Brave, Arc, Firefox or Safari is read. Or paste a Cookie header from platform.claude.com containing sessionKey (DevTools → Network → any request → Cookie).", "可选；留空则读取 Chrome、Edge、Brave、Arc、Firefox 或 Safari 里 platform.claude.com 的登录。也可以粘贴 platform.claude.com 含 sessionKey 的 Cookie 头（开发者工具 → 网络 → 任一请求 → Cookie）。")
        case .openai:
            return L10n.t("Optional; otherwise the Codex card's OpenAI API key, OPENAI_ADMIN_KEY or OPENAI_API_KEY found on this Mac is used. An organization Admin key (platform.openai.com → Settings → Admin keys, sk-admin-…) shows spend, requests and tokens; an ordinary key shows the credit balance at most.", "可选；留空则使用 Codex 卡片设置的 OpenAI API Key，或本机找到的 OPENAI_ADMIN_KEY / OPENAI_API_KEY。组织的 Admin Key（platform.openai.com → Settings → Admin keys，sk-admin-…）能看到花费、请求数和 token 数；普通 Key 最多只能看到额度余额。")
        case .trae:
            return L10n.t("Automatic if the Trae CN app is signed in; Trae CN need not be open. Or paste a full Cookie header from trae.cn, signed in.", "已登录 Trae 国内版应用时自动读取，不需要打开 Trae。或粘贴 trae.cn 登录后的完整 Cookie 头。")
        case .siliconflow:
            return L10n.t("Cookie header from cloud.siliconflow.cn, signed in, for a China account's balance; or an API key (sk-…) for an international account.", "国内版账号粘贴 cloud.siliconflow.cn 登录后的 Cookie 头读取余额；国际版账号填 API Key（sk-…）。")
        case .cline:
            return L10n.t("Automatic if Cline is signed in (`cline auth`, or the Cline extension). Otherwise paste a Cline API key (app.cline.bot → API keys).", "已登录 Cline（`cline auth` 或 Cline 扩展）时自动读取；否则粘贴 Cline API Key（app.cline.bot → API keys）。")
        case .kilo:
            return L10n.t("Automatic if the Kilo CLI is signed in (`kilo auth login`). Otherwise paste a Kilo API key (app.kilo.ai → Profile → API key).", "已登录 Kilo CLI（`kilo auth login`）时自动读取；否则粘贴 Kilo API Key（app.kilo.ai → Profile → API key）。")
        case .zed:
            return L10n.t("Automatic if the Zed editor is signed in (macOS asks once before QuotaBar may read Zed's keychain item). Otherwise paste the Cookie header from zed.dev, signed in; that also shows token spend.", "已登录 Zed 编辑器时自动读取（macOS 会询问一次是否允许读取 Zed 的钥匙串项）。否则粘贴 zed.dev 登录后的 Cookie 头，这样还能显示 Token 花费。")
        case .warp:
            return L10n.t("Warp API key (Warp → Settings → Platform → API Keys).", "Warp API Key（Warp → 设置 → Platform → API Keys）。")
        case .augment:
            return L10n.t("Automatic if the Auggie CLI is signed in (`auggie login`). Or paste a full Cookie header from app.augmentcode.com, signed in; something pasted is used first.", "已登录 Auggie CLI（`auggie login`）时自动读取。或粘贴 app.augmentcode.com 登录后的完整 Cookie 头；粘贴的凭据优先使用。")
        case .amp:
            return L10n.t("Automatic if the Amp CLI is signed in. Or paste an access token (ampcode.com → Settings), or a Cookie header from ampcode.com containing session; something pasted is used first.", "已登录 Amp CLI 时自动读取。或粘贴访问令牌（ampcode.com → Settings），或粘贴 ampcode.com 含 session 的 Cookie 头；粘贴的凭据优先使用。")
        case .factory:
            return L10n.t("Automatic if FACTORY_API_KEY is set in ~/.factory/.env. Or paste a Factory API key (app.factory.ai → Settings → API Keys), or a Cookie or Authorization header from app.factory.ai; something pasted is used first.", "~/.factory/.env 里设有 FACTORY_API_KEY 时自动读取。或粘贴 Factory API Key（app.factory.ai → Settings → API Keys），或 app.factory.ai 的 Cookie 头或 Authorization 头；粘贴的凭据优先使用。")
        case .nous:
            return L10n.t("Automatic if Hermes Agent is signed in to Nous Portal (`hermes auth add nous`). Or paste a Nous Portal access token; it lasts about an hour.", "已用 Hermes Agent 登录 Nous Portal（`hermes auth add nous`）时自动读取。或粘贴 Nous Portal 访问令牌，有效期约一小时。")
        case .commandCode:
            return L10n.t("Automatic if the Command Code CLI is signed in (`cmd login`), or commandcode.ai is signed in in a browser. Or paste an API key (Command Code Studio → API keys) or a commandcode.ai Cookie header; something pasted is used first.", "已登录 Command Code CLI（`cmd login`）或在浏览器里登录 commandcode.ai 时自动读取。或粘贴 API Key（Command Code Studio → API keys）或 commandcode.ai 的 Cookie 头；粘贴的凭据优先使用。")
        case .volcengine, .windsurf, .kiro, .jetbrains:
            return nil
        }
    }

    /// How to make an automatic provider discover its session.
    public var setupHint: String {
        switch self {
        case .codex: return L10n.t("Sign in with the Codex CLI (`codex`) first.", "请先用 Codex CLI（`codex`）登录。")
        case .claude: return L10n.t(
            "Run `claude` once and sign in to create the OAuth session.",
            "运行一次 `claude` 并登录以生成 OAuth 会话。")
        case .grok: return L10n.t(
            "Sign in with the grok CLI or paste a token in Settings. Grok Bot paid for with SuperGrok shows here once the Grok Bot app is signed in.",
            "用 grok CLI 登录，或在设置中粘贴 token。用 SuperGrok 开通的 Grok Bot，登录 Grok Bot 应用后显示在这里。")
        case .antigravity: return L10n.t(
            "Install the Antigravity CLI (`agy`, 1.5.22 or later), run it once and sign in. Without it, the quota is read from the Antigravity app while the app is open. A Gemini CLI sign-in (Code Assist Standard or Enterprise) is read too.",
            "安装 Antigravity CLI（`agy`，1.5.22 或更高版本），运行一次并登录。没装的话，只有打开 Antigravity 应用时才能读到额度。用 Gemini CLI 登录的企业版（Code Assist Standard / Enterprise）也会读取。")
        case .alibaba: return L10n.t(
            "For Token Plan, install the Bailian CLI (`npm install -g bailian-cli`) and run `bl auth login --oauth`.",
            "要读取 Token Plan，请安装百炼 CLI（`npm install -g bailian-cli`），再运行 `bl auth login --oauth`。")
        case .volcengine: return L10n.t(
            "Install arkcli and run `arkcli auth login`.",
            "安装 arkcli 并运行 `arkcli auth login` 登录。")
        case .windsurf: return L10n.t(
            "Open Windsurf and sign in once; the plan it caches on this Mac is read.",
            "打开 Windsurf 并登录一次，会读取它在本机缓存的套餐信息。")
        case .kiro: return L10n.t(
            "Install kiro-cli and sign in (`kiro-cli login`).",
            "安装 kiro-cli 并登录（`kiro-cli login`）。")
        case .copilot: return L10n.t(
            "Sign in with the GitHub CLI (`gh auth login`), or paste a token in Settings.",
            "用 GitHub CLI 登录（`gh auth login`），或在设置里粘贴 token。")
        case .kimi: return L10n.t(
            "Sign in to the Kimi Code app or CLI (`kimi`), China or Global edition, or paste a Kimi Code API key or a kimi-auth cookie in Settings.",
            "登录 Kimi Code 应用或 CLI（`kimi`，国内版、国际版均可），或在设置里粘贴 Kimi Code API Key 或 kimi-auth cookie。")
        case .qoder: return L10n.t(
            "Open the Qoder app and sign in once; its sign-in is read, so Qoder need not stay open. Or paste a qoder.com Cookie in Settings.",
            "打开 Qoder 应用并登录一次，会读取它保存的登录，不需要一直开着 Qoder。或在设置里粘贴 qoder.com 的 Cookie。")
        case .claudePlatform: return L10n.t("Sign in at platform.claude.com in a browser, or paste its Cookie header in Settings. Shows the Console's API credit balance, its grants and this month's spend; the Claude plan's limits stay on the Claude card.", "在浏览器里登录 platform.claude.com，或在设置里粘贴它的 Cookie 头。显示 Claude Console 的 API 额度余额、各项额度和本月花费；Claude 订阅的限额仍在 Claude 卡片上。")
        case .openai: return L10n.t("Paste an OpenAI organization Admin key in Settings, or set OPENAI_ADMIN_KEY. This is the API organization's balance and spend; ChatGPT and Codex limits stay on the Codex card.", "在设置里粘贴 OpenAI 组织的 Admin Key，或设置 OPENAI_ADMIN_KEY。这里显示 API 组织的余额和花费；ChatGPT 和 Codex 的限额仍在 Codex 卡片上。")
        case .trae: return L10n.t("Open the Trae CN app and sign in once; its sign-in is read, so Trae CN need not stay open. Or paste a trae.cn Cookie in Settings.", "打开 Trae 国内版应用并登录一次，会读取它保存的登录，不需要一直开着。或在设置里粘贴 trae.cn 的 Cookie。")
        case .cline: return L10n.t("Sign in to Cline (`cline auth`), or paste a Cline API key in Settings. Shows ClinePass limits.", "登录 Cline（`cline auth`），或在设置里粘贴 Cline API Key。显示 ClinePass 的额度。")
        case .kilo: return L10n.t("Sign in with the Kilo CLI (`kilo auth login`), or paste a Kilo API key in Settings.", "用 Kilo CLI 登录（`kilo auth login`），或在设置里粘贴 Kilo API Key。")
        case .zed: return L10n.t("Sign in to the Zed editor once, then allow keychain access in Settings. Or paste a zed.dev Cookie in Settings.", "先在 Zed 编辑器里登录一次，再在设置里授权钥匙串访问。或在设置里粘贴 zed.dev 的 Cookie。")
        case .jetbrains: return L10n.t("Open a JetBrains IDE with AI Assistant (or Junie) and sign in once; the quota it saves on this Mac is read, so the IDE need not be open.", "打开装有 AI Assistant（或 Junie）的 JetBrains IDE 并登录一次，会读取它在本机保存的额度，不需要一直开着 IDE。")
        case .augment: return L10n.t("Install the Auggie CLI and run `auggie login`, or paste an app.augmentcode.com Cookie in Settings.", "安装 Auggie CLI 并运行 `auggie login` 登录，或在设置里粘贴 app.augmentcode.com 的 Cookie。")
        case .amp: return L10n.t("Install the Amp CLI and sign in, or paste an Amp access token in Settings.", "安装 Amp CLI 并登录，或在设置里粘贴 Amp 访问令牌。")
        case .factory: return L10n.t("Paste a Factory API key in Settings, or put FACTORY_API_KEY=… in ~/.factory/.env.", "在设置里粘贴 Factory API Key，或在 ~/.factory/.env 里写入 FACTORY_API_KEY=…。")
        case .geminiApp: return L10n.t("Sign in at gemini.google.com in Chrome, Edge, Brave, Arc, Firefox or Safari.", "在 Chrome、Edge、Brave、Arc、Firefox 或 Safari 里登录 gemini.google.com。")
        case .nous: return L10n.t("Sign in with Hermes Agent (`hermes auth add nous`). Its token lasts an hour; any `hermes` run renews it.", "用 Hermes Agent 登录（`hermes auth add nous`）。令牌有效期一小时，运行任意 `hermes` 命令即可续期。")
        case .commandCode: return L10n.t("Run `cmd login` with the Command Code CLI, sign in at commandcode.ai in a browser, or paste an API key in Settings.", "用 Command Code CLI 运行 `cmd login`，或在浏览器里登录 commandcode.ai，或在设置里粘贴 API Key。")
        default: return credentialHint ?? ""
        }
    }
}

// MARK: - Window titles

/// Turns a provider-reported window length into a human title, so a rolling
/// window is never mislabeled by a hardcoded guess.
public enum WindowTitle {
    public static func forSeconds(_ seconds: Int) -> String {
        guard seconds > 0 else { return L10n.t("Quota", "额度") }
        switch seconds {
        case 604_800:
            return L10n.t("Weekly window", "周窗口")
        case 86_400:
            return L10n.t("Daily window", "日窗口")
        case 2_592_000, 2_678_400, 2_628_000:
            return L10n.t("Monthly window", "月窗口")
        default:
            break
        }
        if seconds % 86_400 == 0 {
            let days = seconds / 86_400
            return L10n.t("\(days)-day window", "\(days) 天窗口")
        }
        if seconds % 3600 == 0 {
            let hours = seconds / 3600
            return L10n.t("\(hours)-hour window", "\(hours) 小时窗口")
        }
        let minutes = max(1, seconds / 60)
        return L10n.t("\(minutes)-minute window", "\(minutes) 分钟窗口")
    }

    public static func forMinutes(_ minutes: Int) -> String {
        forSeconds(minutes * 60)
    }

    /// Compact badge form: "5h", "7d", "30d", "45m". Untranslated on purpose —
    /// these read the same in both languages and have to fit a small pill.
    public static func short(_ seconds: Int) -> String? {
        guard seconds > 0 else { return nil }
        if seconds % 86_400 == 0 { return "\(seconds / 86_400)d" }
        if seconds % 3_600 == 0 { return "\(seconds / 3_600)h" }
        if seconds >= 60 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }
}

// MARK: - Usage models

public struct UsageWindow: Sendable, Identifiable {
    public var id: String
    public var title: String
    /// 0...100, nil when the provider only reports absolute values.
    public var usedPercent: Double?
    /// Human-readable absolute numbers, e.g. "$12.30 / $20.00" or "820 / 1000 credits".
    public var detail: String?
    public var resetsAt: Date?
    /// True for the window the provider says is currently governing requests.
    public var isActive: Bool
    /// Window length as reported by the provider, when it reports one. Drives
    /// the compact "5h" / "7d" badge; nil for billing-cycle or balance rows
    /// that have no fixed length.
    public var windowSeconds: Int?
    /// What the window is scoped to — a model or a metered feature — when it
    /// applies to less than the whole account.
    public var scope: String?
    /// A name to show instead of the provider's own id, when that id means
    /// nothing to a reader: Codex's `gpt-reserve` is shown as "Reserve · Luna".
    /// Display only — `id` and `scope` stay the provider's, so saved picks,
    /// hidden windows and run records keep matching.
    public var label: String?
    /// What the window is, for a hover; nil for the plain ones.
    public var note: String?
    /// The provider says requests are being served from this window right now
    /// — Codex's reserve once the plan's own limit is reached.
    public var inUse: Bool
    /// An allowance beside the plan rather than a limit of it: Cursor's Grok
    /// Bot, Codex's reserve and its per-model extras. Shown like any other,
    /// but "how much of my plan is used" is not asking about it, so it is not
    /// what a figure follows on its own — Grok Bot at 69% stood for a Cursor
    /// plan at 0.2% — unless it is the one being drawn on.
    public var extra = false
    /// Set for a balance the account holds rather than a limit it runs into —
    /// Codex credits, a credit Anthropic gave. Shown as an amount under the
    /// card's arrow, never up front.
    public var credit: CreditAmount?

    public init(
        title: String,
        usedPercent: Double? = nil,
        detail: String? = nil,
        resetsAt: Date? = nil,
        isActive: Bool = false,
        windowSeconds: Int? = nil,
        scope: String? = nil,
        label: String? = nil,
        note: String? = nil,
        inUse: Bool = false)
    {
        self.id = title
        self.title = title
        self.usedPercent = usedPercent.map { min(max($0, 0), 100) }
        self.detail = detail
        self.resetsAt = resetsAt
        self.isActive = isActive
        self.windowSeconds = windowSeconds
        self.scope = scope
        self.label = label
        self.note = note
        self.inUse = inUse
    }

    /// The name shown for the window: its label, else the scope it applies
    /// to, else its title.
    public var displayName: String {
        label ?? scope ?? title
    }

    /// Badge text, when the provider reported a window length.
    public var shortLabel: String? {
        windowSeconds.flatMap(WindowTitle.short)
    }

    /// The name where no badge can sit beside it — a menu item, a pop-up. A
    /// scoped window's name is its scope alone, shared by the 5-hour and the
    /// weekly limit of one model, so the window's length goes with it.
    public var menuName: String {
        guard scope != nil, let shortLabel else { return displayName }
        return "\(displayName) · \(shortLabel)"
    }

    /// How consumption compares with the pace that would exactly exhaust the
    /// window as it resets.
    ///
    /// Derived from the window's own length, its reset time and the current
    /// figure — no usage history needed, so it works on the first refresh
    /// after launch.
    public func pace(now: Date = .now) -> WindowPace? {
        guard let usedPercent,
              let windowSeconds, windowSeconds > 0,
              let resetsAt
        else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        // Outside the window: either it has reset, or the provider reported a
        // reset further out than the window is long.
        guard remaining > 0, remaining <= Double(windowSeconds) else { return nil }

        let elapsed = Double(windowSeconds) - remaining
        guard elapsed > 60 else { return nil }  // too early to say anything

        let expected = elapsed / Double(windowSeconds) * 100
        let rate = usedPercent / elapsed  // percent per second
        let exhaustsIn = rate > 0 ? (100 - usedPercent) / rate : .infinity

        return WindowPace(
            expectedPercent: expected,
            actualPercent: usedPercent,
            secondsToExhaustion: exhaustsIn.isFinite ? exhaustsIn : nil,
            secondsToReset: remaining)
    }

    /// Which question this window answers.
    public var horizon: WindowHorizon {
        guard let seconds = windowSeconds else {
            // Billing cycles and balances have no fixed length; they are about
            // running out over a period, not about being throttled right now.
            return .long
        }
        return seconds < 86_400 ? .short : .long
    }
}

/// What a credit row says: the amount at its end, a line beneath, and when
/// what is left runs out.
public struct CreditAmount: Sendable, Equatable, Codable {
    /// "62,500 credits", "$225.00".
    public var amount: String
    /// "Used $25.00 of $250.00"; nil for nothing more to say.
    public var caption: String?
    /// Nil when the provider gives no deadline.
    public var expiresAt: Date?
    /// What runs out at `expiresAt` when that is only part of `amount` —
    /// "12,300 credits" of several grants; nil when it is all of it.
    public var expiring: String?

    public init(amount: String, caption: String? = nil, expiresAt: Date? = nil, expiring: String? = nil) {
        self.amount = amount
        self.caption = caption
        self.expiresAt = expiresAt
        self.expiring = expiring
    }
}

/// Whether usage is ahead of, behind, or on the pace that would exhaust a
/// window exactly as it resets.
public struct WindowPace: Sendable, Equatable {
    /// What the figure would be at this point if consumption were even.
    public var expectedPercent: Double
    public var actualPercent: Double
    /// Projected time to 100% at the current rate; nil when nothing has been
    /// used and the projection is meaningless.
    public var secondsToExhaustion: Double?
    public var secondsToReset: Double

    public init(
        expectedPercent: Double,
        actualPercent: Double,
        secondsToExhaustion: Double?,
        secondsToReset: Double)
    {
        self.expectedPercent = expectedPercent
        self.actualPercent = actualPercent
        self.secondsToExhaustion = secondsToExhaustion
        self.secondsToReset = secondsToReset
    }

}

/// Quota windows split into two questions a glance should answer separately:
/// "am I about to be throttled" and "will I run out this period".
public enum WindowHorizon: Sendable, CaseIterable {
    /// Under a day — 5-hour and rolling windows.
    case short
    /// A day or more, plus billing cycles with no fixed length.
    case long
}

/// What the menu-bar glyph draws. Kept separate from any one provider: the
/// icon answers for the account as a whole, so each horizon takes the highest
/// reading across everything enabled.
public struct MeterReading: Sendable, Equatable {
    public var short: Double?
    public var long: Double?

    public init(short: Double? = nil, long: Double? = nil) {
        self.short = short
        self.long = long
    }

    /// The owner's pick for the one provider on show, when there is one:
    /// what `headline` answers instead of the fuller horizon, while both
    /// horizons stay as they are for the two-arc styles.
    public var preferred: Double? = nil

    /// What a single-meter style shows — the pick, else whichever horizon is
    /// closest to its limit, since that is the one that will bite first.
    public var headline: Double? {
        if let preferred { return preferred }
        switch (short, long) {
        case let (s?, l?): return max(s, l)
        case let (s?, nil): return s
        case let (nil, l?): return l
        case (nil, nil): return nil
        }
    }

    public var hasBothHorizons: Bool { short != nil && long != nil }

    /// Highest reading per horizon across a set of snapshots, among the
    /// windows a figure may follow on its own (`UsageSnapshot.ownWindows`).
    public static func across(_ snapshots: [UsageSnapshot]) -> MeterReading {
        var reading = MeterReading()
        for window in snapshots.flatMap(\.ownWindows) {
            guard let percent = window.usedPercent else { continue }
            switch window.horizon {
            case .short: reading.short = max(reading.short ?? 0, percent)
            case .long: reading.long = max(reading.long ?? 0, percent)
            }
        }
        return reading
    }
}

/// Credits that let the user reset a rate-limit window early, when the plan
/// grants them.
public struct ResetCredits: Sendable, Equatable {
    /// How many the account holds.
    public var available: Int
    /// How many apply to the window that is currently limiting — often 0 while
    /// nothing is actually throttled.
    public var applicable: Int?
    /// Every reset the account has been given, spent and expired ones too.
    /// Known only once the credit list has been read.
    public var totalEarned: Int?
    /// The available credits the list names, soonest deadline first, ones
    /// that never expire last. The list may name fewer than `available`, and
    /// is empty when it could not be read.
    public var credits: [ResetCredit]

    public init(available: Int, applicable: Int? = nil, totalEarned: Int? = nil, credits: [ResetCredit] = []) {
        self.available = available
        self.applicable = applicable
        self.totalEarned = totalEarned
        self.credits = credits
    }

    /// Worth a row: something to spend, or a history of being given some.
    public var isShown: Bool { available > 0 || (totalEarned ?? 0) > 0 }

    /// The deadlines still ahead: a cached reading keeps ones that have passed.
    public func upcomingExpirations(now: Date = .now) -> [Date] {
        credits.compactMap(\.expiresAt).filter { $0 > now }.sorted()
    }
}

/// One reset the account was given: "Full reset (Weekly + 5 hr)", when it
/// came and when it runs out.
public struct ResetCredit: Sendable, Equatable, Codable {
    public var id: String?
    public var title: String?
    public var grantedAt: Date?
    /// Nil for a credit that does not expire.
    public var expiresAt: Date?

    public init(id: String? = nil, title: String? = nil, grantedAt: Date? = nil, expiresAt: Date? = nil) {
        self.id = id
        self.title = title
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
    }
}

public struct UsageSnapshot: Sendable {
    public var planName: String?
    public var account: String?
    public var windows: [UsageWindow]
    public var fetchedAt: Date
    /// Early-reset credits, when the provider reports them.
    public var resetCredits: ResetCredits?
    /// A prepaid account's balance, spend and keys; see `BalanceSheet`.
    public var balance: BalanceSheet?
    /// Which edition of a service with separate regional accounts answered,
    /// as a stable id — `KimiEdition.rawValue`, "china" or "global" — worded
    /// when shown (`editionLabel`), so a cached reading, the JSON other tools
    /// read and a comparison of two readings do not follow the language.
    /// Kept apart from `planName`, which Quota Run groups history by.
    public var edition: String?
    /// The credential the reading came from, as a stable id —
    /// `KimiSource.rawValue` — for providers that take more than one.
    public var source: String?
    /// Set only after the service explicitly identifies an X Subscription.
    /// Its verified workspace and seat identify one shared allowance across
    /// Cursor and Grok; an email or an old unified-billing flag does not.
    public var xSubscription: XSubscriptionInfo?

    public init(
        planName: String? = nil,
        account: String? = nil,
        windows: [UsageWindow] = [],
        fetchedAt: Date = .now,
        resetCredits: ResetCredits? = nil,
        balance: BalanceSheet? = nil,
        edition: String? = nil,
        source: String? = nil,
        xSubscription: XSubscriptionInfo? = nil)
    {
        self.planName = planName
        self.account = account
        self.windows = UsageSnapshot.uniquingIDs(windows)
        self.fetchedAt = fetchedAt
        self.resetCredits = resetCredits
        self.balance = balance
        self.edition = edition
        self.source = source
        self.xSubscription = xSubscription
    }

    public func displayName(for provider: ProviderID) -> String {
        xSubscription == nil ? provider.displayName : "X Subscription"
    }

    /// "Global", "国内版".
    public var editionLabel: String? {
        edition.map { KimiEdition(rawValue: $0)?.label ?? $0 }
    }

    /// "API key", "Kimi Code 本机登录", "Gemini CLI".
    public var sourceLabel: String? {
        source.map { source in
            switch source {
            case "gemini-cli": "Gemini CLI"
            case "agy": "Antigravity CLI"
            default: KimiSource(rawValue: source)?.label ?? source
            }
        }
    }

    /// The chip beside the provider's name: the plan and the edition, either
    /// one alone, or nothing. Not yet upper-cased; each surface styles it.
    public var chipLabel: String? {
        let parts = [xSubscription?.tierLabel ?? planName, editionLabel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The chip's wordings, longest first: plan and edition, then the plan
    /// alone for a header too narrow for both. Empty when there is no chip.
    public var chipLabels: [String] {
        guard let full = chipLabel else { return [] }
        guard let plan = (xSubscription?.tierLabel ?? planName)?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty, plan != full else {
            return [full]
        }
        return [full, plan]
    }

    /// `ForEach` needs stable unique ids; two providers legitimately report two
    /// windows with the same title (e.g. per-model weekly limits).
    private static func uniquingIDs(_ windows: [UsageWindow]) -> [UsageWindow] {
        var seen: [String: Int] = [:]
        return windows.map { window in
            var copy = window
            let count = (seen[window.title] ?? 0) + 1
            seen[window.title] = count
            if count > 1 { copy.id = "\(window.title)#\(count)" }
            return copy
        }
    }

    /// The windows "automatic" chooses among: the plan's own limits with a
    /// figure, and an extra only while it is the one in use. A provider that
    /// reports nothing but extras is read from those.
    public var ownWindows: [UsageWindow] {
        let figures = windows.filter { $0.usedPercent != nil }
        let own = figures.filter { !$0.extra || $0.inUse }
        return own.isEmpty ? figures : own
    }

    /// Highest used percent across the plan's own windows — drives the
    /// menu-bar meter and grid underline.
    public var headlinePercent: Double? {
        headlineWindow?.usedPercent
    }

    /// The window `headlinePercent` came from — what its reset time belongs to.
    public var headlineWindow: UsageWindow? {
        ownWindows.max { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }
    }

    /// The window a single figure stands for: the one the owner picked for
    /// this provider, while the provider still reports it with a figure,
    /// else the fullest — the one that bites first.
    public func headlineWindow(preferring windowID: String?) -> UsageWindow? {
        if let windowID, let picked = windows.first(where: { $0.id == windowID && $0.usedPercent != nil }) {
            return picked
        }
        return headlineWindow
    }

    public func headlinePercent(preferring windowID: String?) -> Double? {
        headlineWindow(preferring: windowID)?.usedPercent
    }
}

// MARK: - Errors

public enum ProviderError: LocalizedError, Sendable {
    case notConfigured(hint: String)
    /// The fetch succeeded in identifying where this allowance belongs.
    /// It is informational, not a failure to update an old quota reading.
    case usageOnOtherProvider(provider: ProviderID, hint: String)
    /// The credential exists but macOS wants the user's permission before
    /// this app may read it (Claude Code's keychain item).
    case needsAuthorization(hint: String)
    case unauthorized
    case rateLimited
    case http(Int)
    case badResponse
    case network(String)
    /// Signed in, and the account simply has no plan to read — said as it
    /// is, not as an expired session or a reply that would not parse.
    case noPlan(String)
    /// Logged in, but the response contains no verifiable quota figures.
    case usageUnavailable(String)
    /// The source explicitly says the account signed out. Unlike an expired
    /// token, there is no current account whose old numbers should remain.
    case signedOut(String)
    /// A sign-in another app owns and renews has run out, or a credential
    /// was turned down, said with what brings it back when that is not what
    /// `.unauthorized` tells people — using that app once rather than
    /// signing in again, or clearing a pasted credential that stands in the
    /// way of the sign-in on this Mac.
    case sessionExpired(String)
    /// Something that passes by itself — a renewal another app is in the
    /// middle of, a sign-in server that did not answer — said as it is. The
    /// last reading stays on screen until the next refresh.
    case unavailable(String)
    /// The provider holds the account back until its owner verifies it on
    /// the provider's own page, which `page` opens.
    case accountVerification(String, page: URL?)

    public var errorDescription: String? {
        switch self {
        case let .usageOnOtherProvider(_, hint):
            return hint
        case let .usageUnavailable(message):
            return message
        case let .noPlan(message):
            return message
        case let .signedOut(message):
            return message
        case let .sessionExpired(message):
            return message
        case let .unavailable(message):
            return message
        case let .accountVerification(message, _):
            return message
        case let .notConfigured(hint):
            return L10n.t("Not configured. \(hint)", "尚未配置。\(hint)")
        case let .needsAuthorization(hint):
            return L10n.t("Needs your permission. \(hint)", "需要授权。\(hint)")
        case .unauthorized:
            return L10n.t(
                "Session expired — sign in again with the provider CLI or update the credential in Settings.",
                "会话已过期 —— 请重新用服务商 CLI 登录，或在设置中更新凭据。")
        case .rateLimited:
            return L10n.t(
                "Rate limited by the provider. Try again in a few minutes.",
                "被服务商限流，请几分钟后重试。")
        case let .http(code):
            return L10n.t("Provider returned HTTP \(code).", "服务商返回 HTTP \(code)。")
        case .badResponse:
            return L10n.t("Provider response could not be parsed.", "无法解析服务商返回的数据。")
        case let .network(message):
            return L10n.t("Network error: \(message)", "网络错误：\(message)")
        }
    }
}

// MARK: - Formatting helpers

public enum QuotaFormat {
    /// "2h 14m", "3d 2h", "45m", "20s"
    public static func countdown(to date: Date, from now: Date = .now) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval > 0 else { return L10n.t("now", "已重置") }
        let total = Int(interval)
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return L10n.t("\(days)d \(hours)h", "\(days) 天 \(hours) 小时") }
        if hours > 0 { return L10n.t("\(hours)h \(minutes)m", "\(hours) 小时 \(minutes) 分") }
        if minutes > 0 { return L10n.t("\(minutes)m", "\(minutes) 分钟") }
        return L10n.t("\(total)s", "\(total) 秒")
    }

    /// "39m", "2h 14m", "5d 17h" — the compact form for the notch strip.
    ///
    /// Not `countdown`, which returns a localised phrase ("5 天 17 小时"). The
    /// strip has roughly 60pt per side between the notch and the menu bar's own
    /// items; the Chinese form does not fit and would truncate mid-number.
    public static func tick(to date: Date, from now: Date = .now) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval > 0 else { return "0m" }
        let total = Int(interval)
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(total)s"
    }

    /// Full phrase for a window's reset time, in both languages.
    ///
    /// Composing this at the call site produced "resets in now" / "已重置后重置"
    /// once the reset moment had passed, because `countdown` already returns a
    /// complete phrase in that case.
    public static func resetLabel(to date: Date, from now: Date = .now) -> String {
        guard date > now else { return L10n.t("reset due", "已到重置时间") }
        return L10n.t(
            "resets in \(countdown(to: date, from: now))",
            "\(countdown(to: date, from: now))后重置")
    }

    /// "3 minutes ago" — how old a snapshot is.
    public static func age(of date: Date, now: Date = .now) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(date)))
        if seconds < 60 { return L10n.t("just now", "刚刚") }
        let minutes = seconds / 60
        if minutes < 60 { return L10n.t("\(minutes)m ago", "\(minutes) 分钟前") }
        let hours = minutes / 60
        if hours < 24 { return L10n.t("\(hours)h ago", "\(hours) 小时前") }
        return L10n.t("\(hours / 24)d ago", "\(hours / 24) 天前")
    }

    public static func percent(_ value: Double) -> String {
        // Small real usage must never read as an exact zero (or as a full
        // remaining allowance) simply because the caption rounds to a tenth.
        if value > 0 && value < 0.05 { return "<0.1%" }
        if value >= 99.95 && value < 100 { return ">99.9%" }
        let rounded = (value * 10).rounded() / 10
        return rounded.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(rounded))%"
            : String(format: "%.1f%%", rounded)
    }

    public static func dollars(cents: Int) -> String {
        String(format: "$%.2f", Double(cents) / 100)
    }

    /// Grouped so a four-figure total stays readable ("$4,557.33").
    ///
    /// Built from a decimal formatter with the "$" prefixed by hand rather than
    /// `.currency`: the currency style inserts a space after the symbol in some
    /// locales ("$ 8.40"), and the amount is in dollars regardless of where the
    /// user is.
    public static func usd(_ value: Double) -> String {
        let magnitude = usdFormatter.string(from: NSNumber(value: abs(value)))
            ?? String(format: "%.2f", abs(value))
        return value < 0 ? "-$\(magnitude)" : "$\(magnitude)"
    }

    private static let usdFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.decimalSeparator = "."
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    /// "62,500", "12.4" — a count with its thousands grouped, up to two
    /// decimals, in the same separators as `usd`.
    public static func grouped(_ value: Double) -> String {
        groupedFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)
    }

    public static func grouped(_ value: Int) -> String {
        grouped(Double(value))
    }

    private static let groupedFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.decimalSeparator = "."
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    /// "$13.4K" — fits a figure into the middle of a ring, where the full
    /// grouped form would not.
    public static func usdCompact(_ value: Double) -> String {
        switch abs(value) {
        case 1_000_000...: String(format: "$%.1fM", value / 1_000_000)
        case 10_000...: String(format: "$%.1fK", value / 1_000)
        case 1_000...: String(format: "$%.2fK", value / 1_000)
        default: usd(value)
        }
    }

    /// "8/26" — compact axis label for the daily chart.
    public static func shortDay(_ date: Date) -> String {
        shortDayFormatter.string(from: date)
    }

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter
    }()

    /// 1_234_567 → "1.2M", 51_578_900_000 → "51.6B".
    /// Token counts reach the billions over a month, so stopping at M prints
    /// unreadable figures like "51578.9M".
    public static func compact(_ count: Int) -> String {
        switch Double(count) {
        case 1_000_000_000_000...: String(format: "%.1fT", Double(count) / 1_000_000_000_000)
        case 1_000_000_000...: String(format: "%.1fB", Double(count) / 1_000_000_000)
        case 1_000_000...: String(format: "%.1fM", Double(count) / 1_000_000)
        case 1_000...: String(format: "%.0fk", Double(count) / 1_000)
        default: "\(count)"
        }
    }
}
