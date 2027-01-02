import Foundation

/// Colour maths for custom colours (WCAG 2 relative luminance and contrast). Colours are 0xRRGGBB in sRGB.
public enum ColourMath {
    /// WCAG AA for normal text.
    public static let textContrast = 4.5

    static func channels(_ hex: UInt32) -> [Double] { [16, 8, 0].map { Double((hex >> $0) & 0xFF) } }
    static func join(_ c: [Double]) -> UInt32 { c.reduce(0) { $0 << 8 | UInt32(max(0, min(255, $1.rounded()))) } }

    public static func luminance(_ hex: UInt32) -> Double {
        let c = channels(hex).map { v -> Double in
            let s = v / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
    }

    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The same lightness with its tint made `strength` times stronger, then moved towards white by `lift` (swatches only).
    public static func vivid(_ hex: UInt32, strength: Double, lift: Double = 0) -> UInt32 {
        let c = channels(hex), mean = c.reduce(0, +) / 3
        return blend(0xFFFFFF, on: join(c.map { mean + ($0 - mean) * strength }), opacity: lift)
    }

    /// `over` drawn on `base` at `opacity` (also a plain mix of the two).
    public static func blend(_ over: UInt32, on base: UInt32, opacity: Double) -> UInt32 {
        join(zip(channels(over), channels(base)).map { $0 * opacity + $1 * (1 - opacity) })
    }

    /// `hex`, moved towards `target` only as far as it takes to reach `ratio` against every colour in `against`.
    public static func adjusted(_ hex: UInt32, towards target: UInt32, against: [UInt32], ratio: Double = textContrast) -> UInt32 {
        for step in 0...100 {
            let c = blend(target, on: hex, opacity: Double(step) / 100)
            if against.allSatisfy({ contrast(c, $0) >= ratio }) { return c }
        }
        return target
    }
}

/// A goal colour is a palette index (0...7) or, for a custom colour, the colour itself in the same stored number, so
/// everything that already draws a goal by its `colorIndex` follows. Older builds show such a goal in a palette colour.
public enum GoalColour {
    static let customFlag = 0x1000000
    public static func custom(_ hex: UInt32) -> Int { customFlag | Int(hex & 0xFFFFFF) }
    public static func customHex(_ index: Int) -> UInt32? {
        (customFlag...(customFlag | 0xFFFFFF)).contains(index) ? UInt32(index & 0xFFFFFF) : nil
    }
}

/// Settings › General › Theme.
public enum AppTheme: String, CaseIterable, Sendable {
    case doBear, graphite, linen, forest, midnight
    public var label: String {
        switch self {
        case .doBear: "DoBear"; case .graphite: "Graphite"; case .linen: "Linen"; case .forest: "Forest"; case .midnight: "Midnight"
        }
    }
}

/// Settings › General › Accent. `standard` keeps DoBear's own buttons, selection and today line. None is indigo: that is Coach's.
public enum AppAccent: Hashable, Sendable {
    case standard, blue, teal, green, amber, coral, rose, plum
    case custom(UInt32)
    public static let swatches: [AppAccent] = [.standard, .blue, .teal, .green, .amber, .coral, .rose, .plum]

    private static let named: [(AppAccent, String, UInt32)] = [
        (.standard, "standard", 0x4A4A51), (.blue, "blue", 0x2B7DE9), (.teal, "teal", 0x12939F), (.green, "green", 0x2F9E62),
        (.amber, "amber", 0xD98A0B), (.coral, "coral", 0xE8604C), (.rose, "rose", 0xDB4B84), (.plum, "plum", 0xA0479B),
    ]
    /// The swatch colour, before it is adjusted for contrast.
    public var hex: UInt32 {
        if case .custom(let h) = self { return h & 0xFFFFFF }
        return Self.named.first { $0.0 == self }!.2
    }
    public var label: String { self == .standard ? "DoBear" : stored.hasPrefix("#") ? "Custom" : stored.capitalized }
    /// How the choice is saved: a name, or "#RRGGBB".
    public var stored: String {
        if case .custom(let h) = self { return "#" + String(format: "%06X", h & 0xFFFFFF) }
        return Self.named.first { $0.0 == self }!.1
    }
    public init?(stored: String) {
        if stored.hasPrefix("#"), stored.count == 7, let h = UInt32(stored.dropFirst(), radix: 16) { self = .custom(h); return }
        guard let found = Self.named.first(where: { $0.1 == stored }) else { return nil }
        self = found.0
    }
}

/// The tokens a theme or accent may change. Coach, status, goal and manifesto colours are not among them.
public enum LookToken: CaseIterable, Sendable {
    case canvas, surface, surface2, surface3, raised, sidebar, sidebarSolid, removedFill, meetingFill, hatchA, hatchB
    case line, line2
    case selection, primaryFill, primaryHover, today, onToday, progress
}

public struct Shade: Hashable, Sendable {
    public let hex: UInt32, opacity: Double
    public init(_ hex: UInt32, _ opacity: Double = 1) { self.hex = hex; self.opacity = opacity }
}

/// One theme and accent, resolved to a colour per token for light and dark.
public struct AppLook: Hashable, Sendable {
    public let theme: AppTheme
    public let accent: AppAccent
    public init(theme: AppTheme = Defaults.theme, accent: AppAccent = Defaults.accent) { self.theme = theme; self.accent = accent }

    /// Text on an accent fill: `Theme.onInk` (white in light, near-black in dark).
    public static let onFill: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x07080D)

    public func shade(_ token: LookToken, dark: Bool) -> Shade { dark ? pair(token).1 : pair(token).0 }

    /// The accent fill: darkened in light and lightened in dark until text on it meets WCAG AA.
    public static func fill(_ hex: UInt32, dark: Bool) -> UInt32 {
        dark ? ColourMath.adjusted(hex, towards: 0xFFFFFF, against: [onFill.dark]) : ColourMath.adjusted(hex, towards: 0x000000, against: [onFill.light])
    }

    private func pair(_ token: LookToken) -> (Shade, Shade) {
        if accent != .standard, let p = accentPair(token) { return p }
        if let p = themePair(token) { return p }
        return Self.standard(token)
    }

    private func accentPair(_ token: LookToken) -> (Shade, Shade)? {
        let light = Self.fill(accent.hex, dark: false), dark = Self.fill(accent.hex, dark: true)
        switch token {
        case .primaryFill, .today, .progress: return (Shade(light), Shade(dark))
        case .primaryHover:
            return (Shade(ColourMath.blend(0x000000, on: light, opacity: 0.14)), Shade(ColourMath.blend(0xFFFFFF, on: dark, opacity: 0.18)))
        case .selection: return (Shade(light, 0.13), Shade(dark, 0.18))
        case .onToday: return (Shade(Self.onFill.light), Shade(Self.onFill.dark))
        default: return nil
        }
    }

    /// DoBear's own look. Checked value by value in `AppLookTests`.
    static func standard(_ token: LookToken) -> (Shade, Shade) {
        switch token {
        case .canvas: (Shade(0xF5F5F7), Shade(0x07080D))
        case .surface: (Shade(0xFFFFFF), Shade(0x0D0F17))
        case .surface2: (Shade(0xF7F7F9), Shade(0x141724))
        case .surface3: (Shade(0xEEEEF2), Shade(0x1E2231))
        case .raised: (Shade(0xFFFFFF), Shade(0x141724))
        case .sidebar: (Shade(0xECECF0, 0.75), Shade(0x0A0B12, 0.9))
        case .sidebarSolid: (Shade(0xEEEEF1), Shade(0x0A0B12))
        case .removedFill: (Shade(0xFAFAFA), Shade(0x0D0F17))
        case .meetingFill: (Shade(0xF0F0F3), Shade(0x181C2A))
        case .hatchA: (Shade(0xF4F4F6), Shade(0x10131D))
        case .hatchB: (Shade(0xEAEAEE), Shade(0x1A1E2C))
        case .line: (Shade(0xE2E2E8), Shade(0xFFFFFF, 0.09))
        case .line2: (Shade(0xD0D0D6), Shade(0xFFFFFF, 0.14))
        case .selection: (Shade(0x000000, 0.07), Shade(0xFFFFFF, 0.08))
        case .primaryFill: (Shade(0x4A4A51), Shade(0xC9CAD0))
        case .primaryHover: (Shade(0x3A3A40), Shade(0xDCDDE2))
        case .today: (Shade(0xF0352F), Shade(0xFF3B4E))
        case .onToday: (Shade(0xFFFFFF), Shade(0xFFFFFF))
        case .progress: (Shade(0x1D1D1F), Shade(0xF2F3F5))
        }
    }

    /// canvas, surface, surface2, surface3, sidebar, line, line2 for light; the first five for dark (dark lines are white washes).
    private var tints: (light: [UInt32], dark: [UInt32])? {
        switch theme {
        case .doBear: nil
        case .graphite: ([0xEDEDED, 0xFAFAFA, 0xF1F1F1, 0xE6E6E6, 0xE4E4E4, 0xDCDCDC, 0xC9C9C9], [0x121212, 0x1A1A1A, 0x222222, 0x2E2E2E, 0x161616])
        case .linen: ([0xF6F0E6, 0xFDF9F2, 0xF7F1E7, 0xEEE6D8, 0xF0E8DA, 0xE7DDCD, 0xD5C9B5], [0x14110D, 0x1B1712, 0x241F19, 0x322B23, 0x17130F])
        case .forest: ([0xEDF3EE, 0xFAFCFA, 0xF0F6F1, 0xE2EBE4, 0xE1EBE4, 0xD7E2DA, 0xC1CFC5], [0x08110C, 0x0E1912, 0x15231A, 0x1F3126, 0x0B150F])
        case .midnight: ([0xEDF1F8, 0xFAFBFE, 0xF0F4FA, 0xE2E8F2, 0xE0E7F2, 0xD6DEEA, 0xC0CADB], [0x050B18, 0x0A1224, 0x101B33, 0x1A2845, 0x070E1D])
        }
    }

    private func themePair(_ token: LookToken) -> (Shade, Shade)? {
        guard let (l, d) = tints else { return nil }
        func mix(_ a: UInt32, _ b: UInt32) -> UInt32 { ColourMath.blend(a, on: b, opacity: 0.5) }
        switch token {
        case .canvas: return (Shade(l[0]), Shade(d[0]))
        case .surface, .removedFill: return (Shade(l[1]), Shade(d[1]))
        case .surface2: return (Shade(l[2]), Shade(d[2]))
        case .raised: return (Shade(l[1]), Shade(d[2]))
        case .surface3: return (Shade(l[3]), Shade(d[3]))
        case .sidebar: return (Shade(l[4], 0.75), Shade(d[4], 0.9))
        case .sidebarSolid: return (Shade(l[4]), Shade(d[4]))
        case .meetingFill: return (Shade(mix(l[2], l[3])), Shade(mix(d[2], d[3])))
        case .hatchA: return (Shade(l[2]), Shade(mix(d[1], d[2])))
        case .hatchB: return (Shade(l[3]), Shade(mix(d[2], d[3])))
        case .line: return (Shade(l[5]), Self.standard(token).1)
        case .line2: return (Shade(l[6]), Self.standard(token).1)
        default: return nil
        }
    }
}

extension AppSettings {
    /// Theme and accent. A missing or unknown name (an older or newer store) reads as the default.
    public var look: AppLook {
        get { AppLook(theme: themeName.flatMap(AppTheme.init) ?? Defaults.theme, accent: accentName.flatMap(AppAccent.init(stored:)) ?? Defaults.accent) }
        set {
            themeName = newValue.theme == Defaults.theme ? nil : newValue.theme.rawValue
            accentName = newValue.accent == Defaults.accent ? nil : newValue.accent.stored
        }
    }
}

/// A custom goal colour, kept as picked unless it would vanish into the page; its text meets WCAG AA on the goal's wash in every theme.
public struct GoalShades: Hashable, Sendable {
    public let solid: UInt32, text: UInt32
    /// Opacity of a goal's fill, the same as the palette's.
    public static func wash(dark: Bool) -> Double { dark ? 0.26 : 0.16 }

    public init(_ hex: UInt32, dark: Bool) {
        let end: UInt32 = dark ? 0xFFFFFF : 0x000000
        let pages = AppTheme.allCases.flatMap { theme in
            [LookToken.surface, .canvas, .surface2].map { AppLook(theme: theme, accent: .standard).shade($0, dark: dark).hex }
        }
        let solid = ColourMath.adjusted(hex, towards: end, against: pages, ratio: dark ? 2 : 1.5)
        self.solid = solid
        text = ColourMath.adjusted(solid, towards: end, against: pages.map { ColourMath.blend(solid, on: $0, opacity: Self.wash(dark: dark)) })
    }
}
