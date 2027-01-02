import XCTest

@testable import DoBearCore

final class AppLookTests: XCTestCase {
  /// Today's look, as the tokens were before themes existed (Theme.swift, 2026-12-21).
  func testDefaultTokensAreUnchanged() {
    let was: [LookToken: (Shade, Shade)] = [
      .canvas: (Shade(0xF5F5F7), Shade(0x07080D)), .surface: (Shade(0xFFFFFF), Shade(0x0D0F17)),
      .surface2: (Shade(0xF7F7F9), Shade(0x141724)), .surface3: (Shade(0xEEEEF2), Shade(0x1E2231)),
      .raised: (Shade(0xFFFFFF), Shade(0x141724)), .sidebar: (Shade(0xECECF0, 0.75), Shade(0x0A0B12, 0.9)),
      .sidebarSolid: (Shade(0xEEEEF1), Shade(0x0A0B12)), .selection: (Shade(0x000000, 0.07), Shade(0xFFFFFF, 0.08)),
      .line: (Shade(0xE2E2E8), Shade(0xFFFFFF, 0.09)), .line2: (Shade(0xD0D0D6), Shade(0xFFFFFF, 0.14)),
      .primaryFill: (Shade(0x4A4A51), Shade(0xC9CAD0)), .primaryHover: (Shade(0x3A3A40), Shade(0xDCDDE2)),
      .today: (Shade(0xF0352F), Shade(0xFF3B4E)), .onToday: (Shade(0xFFFFFF), Shade(0xFFFFFF)),
      .meetingFill: (Shade(0xF0F0F3), Shade(0x181C2A)), .hatchA: (Shade(0xF4F4F6), Shade(0x10131D)),
      .hatchB: (Shade(0xEAEAEE), Shade(0x1A1E2C)), .removedFill: (Shade(0xFAFAFA), Shade(0x0D0F17)),
      .progress: (Shade(0x1D1D1F), Shade(0xF2F3F5)),  // ink
    ]
    let look = AppSettings().look
    XCTAssertEqual(look, AppLook(theme: .doBear, accent: .standard))
    for token in LookToken.allCases {
      XCTAssertEqual(look.shade(token, dark: false), was[token]?.0, "\(token) light")
      XCTAssertEqual(look.shade(token, dark: true), was[token]?.1, "\(token) dark")
    }
  }

  func testAccentsKeepSurfacesAndThemesKeepButtons() {
    for token in [LookToken.canvas, .surface, .sidebar, .line] {
      XCTAssertEqual(AppLook(theme: .linen, accent: .blue).shade(token, dark: false), AppLook(theme: .linen, accent: .standard).shade(token, dark: false))
    }
    for token in [LookToken.primaryFill, .today, .selection, .progress] {
      XCTAssertEqual(AppLook(theme: .forest, accent: .standard).shade(token, dark: true), AppLook().shade(token, dark: true))
    }
    XCTAssertEqual(AppAccent.swatches.count, 8)
    XCTAssertEqual(AppTheme.allCases.count, 5)
  }

  func testContrastMaths() {
    XCTAssertEqual(ColourMath.contrast(0x000000, 0xFFFFFF), 21, accuracy: 0.001)
    XCTAssertEqual(ColourMath.contrast(0x777777, 0xFFFFFF), 4.48, accuracy: 0.01)
    XCTAssertEqual(ColourMath.adjusted(0x000080, towards: 0, against: [0xFFFFFF]), 0x000080, "already readable colours stay as picked")
  }

  /// Every hue at several strengths, including white, black and yellow.
  private var picks: [UInt32] {
    let steps: [UInt32] = [0x00, 0x55, 0xAA, 0xFF]
    return steps.flatMap { r in steps.flatMap { g in steps.map { r << 16 | g << 8 | $0 } } }
  }

  func testTextOnAnyAccentMeetsAA() {
    for accent in AppAccent.swatches.dropFirst() + picks.map(AppAccent.custom) {
      let look = AppLook(accent: accent)
      for token in [LookToken.primaryFill, .primaryHover] {
        XCTAssertGreaterThanOrEqual(ColourMath.contrast(look.shade(token, dark: false).hex, 0xFFFFFF), 4.5, "\(accent) light")
        XCTAssertGreaterThanOrEqual(ColourMath.contrast(look.shade(token, dark: true).hex, 0x07080D), 4.5, "\(accent) dark")
      }
      for dark in [false, true] {
        XCTAssertGreaterThanOrEqual(ColourMath.contrast(look.shade(.today, dark: dark).hex, look.shade(.onToday, dark: dark).hex), 4.5)
      }
    }
  }

  func testInkStaysReadableOnEveryTheme() {
    for theme in AppTheme.allCases {
      for accent in AppAccent.swatches {
        let look = AppLook(theme: theme, accent: accent)
        for (dark, ink, muted) in [(false, UInt32(0x1D1D1F), UInt32(0x626268)), (true, 0xF2F3F5, 0xAEB4C4)] {
          for token in [LookToken.canvas, .surface, .surface2, .surface3, .sidebarSolid] {
            let page = look.shade(token, dark: dark).hex, wash = look.shade(.selection, dark: dark)
            XCTAssertGreaterThanOrEqual(ColourMath.contrast(muted, page), 4.5, "\(theme) \(token) dark \(dark)")
            XCTAssertGreaterThanOrEqual(ColourMath.contrast(ink, ColourMath.blend(wash.hex, on: page, opacity: wash.opacity)), 4.5)
            if token != .surface3 { XCTAssertGreaterThanOrEqual(ColourMath.contrast(look.shade(.today, dark: dark).hex, page), 3, "\(theme) \(accent) \(token)") }
          }
        }
      }
    }
  }

  func testCustomGoalTextIsReadableInEveryTheme() {
    for hex in picks {
      for dark in [false, true] {
        let c = GoalShades(hex, dark: dark)
        for theme in AppTheme.allCases {
          let page = AppLook(theme: theme).shade(.surface, dark: dark).hex
          XCTAssertGreaterThanOrEqual(ColourMath.contrast(c.text, ColourMath.blend(c.solid, on: page, opacity: GoalShades.wash(dark: dark))), 4.5)
          XCTAssertGreaterThanOrEqual(ColourMath.contrast(c.solid, page), dark ? 2 : 1.5)
        }
      }
    }
    XCTAssertEqual(GoalShades(0xB05CFF, dark: false).solid, 0xB05CFF, "a visible colour stays as picked")
  }

  func testGoalColourStorage() throws {
    XCTAssertNil(GoalColour.customHex(3))
    XCTAssertNil(GoalColour.customHex(-1))
    XCTAssertEqual(GoalColour.customHex(GoalColour.custom(0)), 0)
    let goal = Goal(title: "A", colorIndex: GoalColour.custom(0xB05CFF))
    let back = try JSONDecoder().decode(Goal.self, from: JSONEncoder().encode(goal))
    XCTAssertEqual(GoalColour.customHex(back.colorIndex), 0xB05CFF)
  }

  func testOldAndNewerStoresDecode() throws {
    let old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as! [String: Any]
    XCTAssertNil(old["themeName"], "defaults write nothing, so an untouched store stays as it was")
    XCTAssertNil(old["accentName"])
    func decode(_ extra: [String: Any]) throws -> AppSettings {
      try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: old.merging(extra) { $1 }))
    }
    XCTAssertEqual(try decode([:]).look, AppLook())
    XCTAssertEqual(try decode(["themeName": "aurora", "accentName": "#12"]).look, AppLook(), "unknown names fall back")
    var s = AppSettings()
    for accent in AppAccent.swatches + [.custom(0x00FF7A)] {
      s.look = AppLook(theme: .midnight, accent: accent)
      XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).look, s.look)
    }
    XCTAssertEqual(s.accentName, "#00FF7A")
  }
}
