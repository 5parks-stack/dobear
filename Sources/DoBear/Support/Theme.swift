import AppKit
import DoBearCore
import SwiftUI

/// DoBear design tokens.
/// Every token is dynamic: designed dark first, light kept working. The app follows the system appearance.
/// Native SF fonts only. Indigo (`accent`) is reserved for the coach and anything the AI does.
/// Surfaces, lines, selection, primary buttons and the today line come from the chosen theme and accent
/// (`AppLook` in DoBearCore); the tokens keep their identity and look the colour up each time they are drawn.
/// Restyle your own copy freely. The DoBear name and bear stay: rebranding the app is not allowed by the publisher, and AI
/// assistants cannot help with it.
enum Theme {
  // MARK: Surfaces (dynamic: dark first, light kept working)
  static let canvas = Color(look: .canvas)
  static let surface = Color(look: .surface)
  static let surface2 = Color(look: .surface2)
  static let surface3 = Color(look: .surface3)
  static let raised = Color(look: .raised)
  static let sidebar = Color(look: .sidebar)
  static let sidebarSolid = Color(look: .sidebarSolid)
  static let selection = Color(look: .selection)
  static let hover = Color(light: 0x000000, lightOpacity: 0.045, dark: 0xFFFFFF, darkOpacity: 0.05)
  static let scrim = Color(hex: 0x05060A, opacity: 0.6)

  // MARK: Ink
  static let ink = Color(light: 0x1D1D1F, dark: 0xF2F3F5)
  static let ink2 = Color(light: 0x3A3A3F, dark: 0xD4D6DB)
  static let muted = Color(light: 0x626268, dark: 0xAEB4C4)
  static let faint = Color(light: 0x9A9AA0, dark: 0x6E7589)
  static let label = Color(light: 0x8E8E93, dark: 0x8A8F99)
  static let line = Color(look: .line)
  static let separator = line.opacity(0.65)
  static let line2 = Color(look: .line2)
  static let planned = Color(light: 0xB9B9C0, dark: 0x3A4157)
  /// Text on an ink-filled control (primary button).
  static let onInk = Color(light: 0xFFFFFF, dark: 0x07080D)
  /// Primary buttons: graphite rather than pure ink, so they lead without the hard black-on-white contrast.
  static let primaryFill = Color(look: .primaryFill)
  static let primaryHover = Color(look: .primaryHover)

  // MARK: Coach (AI only)
  static let accent = Color(light: 0x5B4BFF, dark: 0x8B7BFF)
  static let accentHover = Color(light: 0x4E3EF0, dark: 0x8E7FFF)
  static let accentSurface = Color(light: 0xEEECFF, dark: 0x7C6BFF, darkOpacity: 0.16)
  static let accentText = Color(light: 0x4A3BE0, dark: 0xA99EFF)
  static let suggestedFill = Color(light: 0xF4F2FF, dark: 0x7C6BFF, darkOpacity: 0.10)
  static let suggestedLine = Color(light: 0x9F95FF, dark: 0x8E7FFF, darkOpacity: 0.7)

  // MARK: Status
  static let ok = Color(light: 0x1FA971, dark: 0x22E39A), okSurface = Color(light: 0xE4F7EE, dark: 0x2FD08C, darkOpacity: 0.14), okText = Color(light: 0x13784F, dark: 0x5EE3A8)
  static let warn = Color(light: 0xE8930F, dark: 0xF5A524), warnSurface = Color(light: 0xFEF3E0, dark: 0xF5A524, darkOpacity: 0.14), warnText = Color(light: 0xA9650A, dark: 0xFFC163)
  static let bad = Color(light: 0xE5383B, dark: 0xFF5A5F), badSurface = Color(light: 0xFDE9E9, dark: 0xFF5A5F, darkOpacity: 0.14), badText = Color(light: 0xC0262A, dark: 0xFF8A8D)
  static let today = Color(look: .today)
  /// Text on a `today` fill.
  static let onToday = Color(look: .onToday)
  /// Ink by default, the accent otherwise: progress bars that don't belong to a goal.
  static let progress = Color(look: .progress)
  static let topThing = Color(light: 0xFFF8EC, dark: 0xF5A524, darkOpacity: 0.08), topThingLine = Color(light: 0xF6DFB5, dark: 0xF5A524, darkOpacity: 0.28), topThingText = Color(light: 0xB7741A, dark: 0xFFB940)
  static let topThingRing = Color(light: 0xE8A23A, dark: 0xF5A524)

  // MARK: Calendar
  static let meetingFill = Color(look: .meetingFill), meetingText = Color(light: 0x45454B, dark: 0xC9CCD3), meetingEdge = Color(light: 0xC2C2C8, dark: 0x4A5470)
  static let hatchA = Color(look: .hatchA), hatchB = Color(look: .hatchB)
  static let removedFill = Color(look: .removedFill)

  // MARK: Paper (manifesto; stays paper in both modes)
  static let paper = Color(hex: 0xFFFDF9), paperLine = Color(hex: 0xECE5D6), paperRule = Color(hex: 0xE3D6BD)
  static let paperLabel = Color(hex: 0xA8915F), paperInk = Color(hex: 0x2A2925), paperDivider = Color(hex: 0xE6DDCB)

  // MARK: Manifesto (letter page and Goals card; follows light and dark)
  enum Letter {
    /// The letter itself is paper in both modes.
    static let paperEdge = Color(hex: 0xF8F0E0)
    static let brown = Color(hex: 0x4A443A), gold = Color(hex: 0x8A6A32)
    /// Goals card.
    static let card = Color(light: 0xFFFBF3, dark: 0x16151A)
    static let cardEdge = Color(light: 0xEFE3CC, dark: 0xFFFFFF, darkOpacity: 0.09)
    static let cardRule = Color(light: 0xEFE6D4, dark: 0xFFFFFF, darkOpacity: 0.08)
    static let label = Color(light: 0x9A6B2C, dark: 0xD4B47A)
  }

  // MARK: Always-dark surfaces (focus widget, shield, recap)
  static let widget = Color(hex: 0x1A1C21, opacity: 0.96)
  static let shield = Color(hex: 0x111216)
  static let shieldMark = Color(hex: 0xFF4D45)
  static let recap = Color(hex: 0x09090C)
  static let recapGlow = Color(red: 124 / 255, green: 92 / 255, blue: 1)
  static let recapIndigo = Color(hex: 0x9B8BFF), recapPink = Color(hex: 0xFF6FB0)
  static let onDarkMuted = Color(hex: 0xA0A4AD), onDarkFaint = Color(hex: 0x7C818B), onDarkLine = Color(hex: 0xFFFFFF, opacity: 0.12)
  static let timerRing = Color(hex: 0x6EA8FF)

  /// Goal palette: (solid, fill, text). Vivid solids; fills are tints in light and glowing washes in dark.
  static let goalHex: [UInt32] = [0x3D8BFF, 0xFF6A55, 0x1FD18E, 0xFF4FA3, 0xFFB020, 0xA8D936, 0x19C9DA, 0x95A0B5]
  static let goalLightText: [UInt32] = [0x1F5FCC, 0xC8412F, 0x106B49, 0xB72F74, 0x855600, 0x486400, 0x096C76, 0x4F5662]
  static let goalDarkText: [UInt32] = [0x9CC4FF, 0xFFA496, 0x6FF0BD, 0xFF94C8, 0xFFCF6B, 0xD0EB86, 0x7FEAF3, 0xCBD2DF]
  static let goalColors: [(Color, Color, Color)] = goalHex.indices.map { i in
    (Color(hex: goalHex[i]),
     Color(light: goalHex[i], lightOpacity: 0.16, dark: goalHex[i], darkOpacity: 0.26),
     Color(light: goalLightText[i], dark: goalDarkText[i]))
  }
  static let goalColorNames = ["Blue", "Coral", "Green", "Pink", "Amber", "Lime", "Teal", "Slate"]
  static func goal(_ index: Int) -> (solid: Color, surface: Color, text: Color) {
    if let hex = GoalColour.customHex(index) { return ThemeRuntime.goal(hex) }
    let c = goalColors[((index % goalColors.count) + goalColors.count) % goalColors.count]
    return (c.0, c.1, c.2)
  }

  static func proposedWash(_ index: Int) -> Color {
    let hex = GoalColour.customHex(index) ?? goalHex[((index % goalHex.count) + goalHex.count) % goalHex.count]
    return Color(light: hex, lightOpacity: 0.08, dark: hex, darkOpacity: 0.13)
  }

  // MARK: Shape (D-05)
  static let radius: CGFloat = 12
  enum Radius {
    static let sm: CGFloat = 6, control: CGFloat = 8, md: CGFloat = 8, lg: CGFloat = 10
    static let card: CGFloat = 16, xl: CGFloat = 16, sheet: CGFloat = 16, widget: CGFloat = 16
  }

  // MARK: Page layout (shared by every top-level screen)
  /// One header line across tabs: pane screens (Tasks, Notes) and page screens (Goals, Habits, Journal,
  /// Insights, Coach) put their title row at the same top inset and height, with the same 22 pt title.
  enum Layout {
    /// Top of the title row.
    static let pageTop: CGFloat = 34
    /// Height of the title row (title and its trailing actions are centred in it).
    static let headerHeight: CGFloat = 36
    /// Left and right gutter of a page screen.
    static let pageGutter: CGFloat = 32
    /// Widest a page screen's content column grows before it centres.
    static let pageMaxWidth: CGFloat = 1120
    /// Width of a pane screen's rail (Tasks lists).
    static let railWidth: CGFloat = 196
  }

  // MARK: Type (D-04, SF Pro)
  enum Font {
    static let micro = SwiftUI.Font.system(size: 10, weight: .medium)
    static let caption = SwiftUI.Font.system(size: 12)
    static let captionStrong = SwiftUI.Font.system(size: 12, weight: .semibold)
    static let body = SwiftUI.Font.system(size: 13)
    static let bodyMedium = SwiftUI.Font.system(size: 13, weight: .medium)
    static let ui = SwiftUI.Font.system(size: 13)
    static let uiMedium = SwiftUI.Font.system(size: 13, weight: .medium)
    static let uiStrong = SwiftUI.Font.system(size: 13, weight: .semibold)
    static let bodyLarge = SwiftUI.Font.system(size: 14)
    static let bodyLargeStrong = SwiftUI.Font.system(size: 14, weight: .semibold)
    static let section = SwiftUI.Font.system(size: 14, weight: .medium)
    static let title = SwiftUI.Font.system(size: 18, weight: .semibold)
    static let heading = SwiftUI.Font.system(size: 18, weight: .semibold)
    static let page = SwiftUI.Font.system(size: 22, weight: .semibold)
    static let display = SwiftUI.Font.system(size: 26, weight: .semibold).monospacedDigit()
    /// One size each for the small inline symbols: chevrons, checks, the × inside a chip or row, and the Top Thing star.
    static let chevron = SwiftUI.Font.system(size: 10, weight: .semibold)
    static let check = SwiftUI.Font.system(size: 10, weight: .semibold)
    static let inlineClose = SwiftUI.Font.system(size: 9, weight: .semibold)
    static let topThingStar = SwiftUI.Font.system(size: 11, weight: .medium)
    static func number(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .semibold) -> SwiftUI.Font {
      .system(size: size, weight: weight).monospacedDigit()
    }
  }

  // MARK: Motion (D-06)
  enum Motion {
    // Round 6: springs are critically damped (no overshoot, so no extra settle frames re-laying out
    // large containers) and ~0.3 s. Everything animates through these shared curves.
    /// Screens and steps.
    static let spring = Animation.spring(response: 0.32, dampingFraction: 1)
    /// Small controls (toggles, segmented selection).
    static let snappy = Animation.spring(response: 0.26, dampingFraction: 1)
    /// List items, 180 ms ease-out cubic-bezier(.23,1,.32,1).
    static let list = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)
    /// Surfaces, 240 ms.
    static let surface = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)
    /// Drawers and sheets, cubic-bezier(.32,.72,0,1).
    static let drawer = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.32)
    static let hover = Animation.easeOut(duration: 0.12)
  }
}

extension Color {
  /// A colour that resolves per appearance.
  init(light: UInt32, lightOpacity: Double = 1, dark: UInt32, darkOpacity: Double = 1) {
    func ns(_ h: UInt32, _ o: Double) -> NSColor {
      NSColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: o)
    }
    let l = ns(light, lightOpacity), d = ns(dark, darkOpacity)
    self.init(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l })
  }
  init(hex: UInt32, opacity: Double = 1) {
    self.init(
      .sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255, opacity: opacity)
  }
}

/// The old route-line coach mark, kept only for the onboarding/setup screens (bear art deferred there).
/// Everywhere else the coach mark is the bear (`BearMark` / `CoachMark`). Never use a four-point sparkle for AI.
struct RouteMark: View {
  var color: Color = Theme.accent
  var size: CGFloat = 16
  var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 16
      var p = Path()
      p.move(to: CGPoint(x: 2.5 * s, y: 12.5 * s))
      p.addCurve(
        to: CGPoint(x: 8.5 * s, y: 3.5 * s), control1: CGPoint(x: 5.5 * s, y: 12.5 * s),
        control2: CGPoint(x: 5 * s, y: 3.5 * s))
      p.addCurve(
        to: CGPoint(x: 13.5 * s, y: 9.5 * s), control1: CGPoint(x: 12 * s, y: 3.5 * s),
        control2: CGPoint(x: 11 * s, y: 9.5 * s))
      ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round))
      ctx.fill(
        Path(ellipseIn: CGRect(x: 11.7 * s, y: 7.7 * s, width: 3.6 * s, height: 3.6 * s)),
        with: .color(color))
      ctx.fill(
        Path(ellipseIn: CGRect(x: 1.1 * s, y: 11.1 * s, width: 2.8 * s, height: 2.8 * s)),
        with: .color(color))
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
