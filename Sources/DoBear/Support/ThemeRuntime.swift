import AppKit
import Combine
import DoBearCore
import SwiftUI
import os

/// Applies Settings › General › Theme and Accent. `Theme` tokens ask `look` for their colour whenever they are drawn.
@MainActor final class ThemeRuntime: ObservableObject {
  private struct Resolved {
    var look = AppLook()
    var shades: [LookToken: (light: NSColor, dark: NSColor)] = [:]
    var goals: [UInt32: (solid: Color, surface: Color, text: Color)] = [:]
  }
  // SwiftUI may resolve colours off the main thread.
  nonisolated private static let state = OSAllocatedUnfairLock(uncheckedState: Resolved())
  nonisolated static var look: AppLook { state.withLockUnchecked { $0.look } }

  nonisolated static func color(_ token: LookToken, dark: Bool) -> NSColor {
    state.withLockUnchecked { s in
      if let hit = s.shades[token] { return dark ? hit.dark : hit.light }
      let pair = (light: NSColor(s.look.shade(token, dark: false)), dark: NSColor(s.look.shade(token, dark: true)))
      s.shades[token] = pair
      return dark ? pair.dark : pair.light
    }
  }

  /// A custom goal colour in the same three parts as a palette colour.
  nonisolated static func goal(_ hex: UInt32) -> (solid: Color, surface: Color, text: Color) {
    state.withLockUnchecked { s in
      if let hit = s.goals[hex] { return hit }
      let l = GoalShades(hex, dark: false), d = GoalShades(hex, dark: true)
      let made = (solid: Color(light: l.solid, dark: d.solid),
                  surface: Color(light: l.solid, lightOpacity: GoalShades.wash(dark: false), dark: d.solid, darkOpacity: GoalShades.wash(dark: true)),
                  text: Color(light: l.text, dark: d.text))
      if s.goals.count > 64 { s.goals = [:] }  // dragging in the colour picker
      s.goals[hex] = made
      return made
    }
  }

  private var follower: AnyCancellable?
  init(store: DataStore) {
    Self.set(store.settings.look)
    follower = store.$data.map(\.settings.look).removeDuplicates().dropFirst()
      // The picker sends a colour per mouse move; a few repaints a second are enough.
      .throttle(for: .milliseconds(60), scheduler: DispatchQueue.main, latest: true)
      .sink { look in
        ThemeRuntime.set(look)
        ThemeRuntime.repaint()
      }
  }

  nonisolated static func set(_ look: AppLook) {
    state.withLockUnchecked { s in
      guard s.look != look else { return }
      s.look = look
      s.shades = [:]
    }
  }

  static func repaint() {
    LookRefresh.shared.pulse()
    for window in NSApp.windows { window.contentView?.redrawAll() }
  }
}

/// SwiftUI keeps a resolved colour until the environment it was resolved in changes. A new look moves the contrast
/// level of every DoBear view for a moment, which resolves each colour again and never touches light or dark.
@MainActor final class LookRefresh: ObservableObject {
  static let shared = LookRefresh()
  @Published private(set) var flipped = false
  private var settle: Task<Void, Never>?

  func pulse() {
    settle?.cancel()
    flipped.toggle()
    guard flipped else { return }
    settle = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(40))
      guard !Task.isCancelled else { return }
      self?.flipped = false
    }
  }
}

struct FollowsLook: ViewModifier {
  @ObservedObject private var refresh = LookRefresh.shared
  func body(content: Content) -> some View {
    // Left alone when settled. Views nest this modifier, so the flipped value never depends on the one outside it.
    content.transformEnvironment(\._colorSchemeContrast) { contrast in
      guard refresh.flipped else { return }
      contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .standard : .increased
    }
  }
}

private extension NSView {
  /// AppKit text and drawing read the colour each time they draw.
  func redrawAll() {
    needsDisplay = true
    subviews.forEach { $0.redrawAll() }
  }
}

extension NSColor {
  convenience init(_ shade: Shade) {
    self.init(srgbRed: CGFloat((shade.hex >> 16) & 0xFF) / 255, green: CGFloat((shade.hex >> 8) & 0xFF) / 255,
              blue: CGFloat(shade.hex & 0xFF) / 255, alpha: shade.opacity)
  }
}

extension Color {
  /// A token that follows the chosen theme and accent.
  init(look token: LookToken) {
    self.init(nsColor: NSColor(name: nil) { a in
      ThemeRuntime.color(token, dark: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    })
  }

  /// 0xRRGGBB in sRGB, for saving a picked colour.
  var hexValue: UInt32 {
    guard let c = NSColor(self).usingColorSpace(.sRGB) else { return 0 }
    return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | UInt32((min(1, max(0, $1)) * 255).rounded()) }
  }
}
