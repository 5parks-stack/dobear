import CoreGraphics
import Foundation

/// One display as the focus widget sees it (AppKit screen coordinates, bottom-left origin).
public struct FocusLaunchScreen: Equatable, Sendable {
  public var frame: CGRect
  public var visibleFrame: CGRect
  public init(frame: CGRect, visibleFrame: CGRect) {
    self.frame = frame
    self.visibleFrame = visibleFrame
  }
}

/// Pure placement maths for the floating focus windows: where the timer sits, and the tile (calendar block, Today row,
/// Up Next card) it grows out of. No AppKit, so it is unit-tested.
public enum FocusLaunchGeometry {
  /// The display that holds the tile: the one with the largest overlap; if none overlaps, the one nearest the
  /// tile's centre. A tile straddling two displays belongs to the one showing most of it.
  public static func screen(for tile: CGRect, in screens: [FocusLaunchScreen]) -> FocusLaunchScreen? {
    guard !screens.isEmpty else { return nil }
    let overlaps = screens.map { s -> CGFloat in
      let i = s.frame.intersection(tile)
      return i.isNull ? 0 : i.width * i.height
    }
    if let best = overlaps.indices.max(by: { overlaps[$0] < overlaps[$1] }), overlaps[best] > 0 { return screens[best] }
    // Zero-size tiles (a point) or tiles just off-screen: nearest display to the centre.
    let c = CGPoint(x: tile.midX, y: tile.midY)
    return screens.min { distance(c, $0.frame) < distance(c, $1.frame) }
  }

  /// The display in use: the one with the pointer.
  public static func screen(under mouse: CGPoint, in screens: [FocusLaunchScreen]) -> FocusLaunchScreen? {
    screen(for: CGRect(origin: mouse, size: .zero), in: screens)
  }

  /// Where the timer sits: the place it was dragged to, else the top right corner. `chosen` is the panel's top-left, so
  /// the small and full timers share it. A place on a display that has gone, or with too little of the card showing to
  /// take hold of, doesn't count. `near` is where the timer just was: the corner stays on that display.
  public static func timer(
    size: CGSize, chosen: CGPoint?, near: CGRect?, mouse: CGPoint, in screens: [FocusLaunchScreen], margin: CGFloat = 12, inset: CGFloat = 0
  ) -> CGRect? {
    if let chosen {
      let r = CGRect(x: chosen.x, y: chosen.y - size.height, width: size.width, height: size.height)
      let card = r.insetBy(dx: inset, dy: inset)
      if let s = screen(for: card, in: screens) {
        let seen = s.frame.intersection(card)
        if !seen.isNull, seen.width >= min(44, card.width), seen.height >= min(44, card.height) {
          // All of the display except the menu bar: beside the Dock is a fair place too.
          let room = CGRect(x: s.frame.minX, y: s.frame.minY, width: s.frame.width, height: s.visibleFrame.maxY - s.frame.minY)
          return clamp(r, to: room, inset: inset)
        }
      }
    }
    guard let v = (near.flatMap { screen(for: $0, in: screens) } ?? screen(under: mouse, in: screens))?.visibleFrame else { return nil }
    return CGRect(x: v.maxX - margin - size.width + inset, y: v.maxY - margin - size.height + inset, width: size.width, height: size.height)
  }

  /// A window in the middle of the display, a little above centre, and whole while it fits.
  public static func centred(_ size: CGSize, visible v: CGRect, inset: CGFloat = 0) -> CGRect {
    clamp(CGRect(x: (v.midX - size.width / 2).rounded(), y: (v.minY + (v.height - size.height) * 0.6).rounded(), width: size.width, height: size.height),
          to: v, inset: inset)
  }
  /// The same window at a new size: its top stays put while the rest still fits below.
  public static func hung(_ size: CGSize, from r: CGRect, visible: CGRect, inset: CGFloat = 0) -> CGRect {
    clamp(CGRect(x: r.minX, y: r.maxY - size.height, width: size.width, height: size.height), to: visible, inset: inset)
  }

  /// Start frame for the grow animation: the widget's own size, centred on the tile, on the tile's display.
  public static func start(tile: CGRect, size: CGSize, visible screen: CGRect?, inset: CGFloat = 0) -> CGRect {
    let r = CGRect(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height)
    guard let screen else { return r }
    return clamp(r, to: screen, inset: inset)
  }

  /// A calendar tile's screen frame from a click: the mouse (screen, bottom-left origin) and the click point
  /// inside the tile (SwiftUI, top-left origin).
  public static func tileRect(mouse: CGPoint, local: CGPoint, size: CGSize) -> CGRect {
    CGRect(x: mouse.x - local.x, y: mouse.y + local.y - size.height, width: size.width, height: size.height)
  }

  /// When the same item shows in more than one place (Up Next hero and inspector card, or two calendar panes),
  /// prefer the one under the mouse, else the largest visible one.
  public static func pick(_ candidates: [CGRect], mouse: CGPoint?) -> CGRect? {
    let live = candidates.filter { !$0.isNull && !$0.isEmpty }
    if let mouse, let hit = live.first(where: { $0.insetBy(dx: -2, dy: -2).contains(mouse) }) { return hit }
    return live.max { $0.width * $0.height < $1.width * $1.height }
  }

  /// Keeps the visible card (frame minus `inset`) inside the display.
  static func clamp(_ rect: CGRect, to screen: CGRect, inset: CGFloat) -> CGRect {
    var r = rect
    r.origin.x = min(max(r.minX, screen.minX - inset), screen.maxX - r.width + inset)
    r.origin.y = min(max(r.minY, screen.minY - inset), screen.maxY - r.height + inset)
    return r
  }

  private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
    let dx = max(r.minX - p.x, 0, p.x - r.maxX)
    let dy = max(r.minY - p.y, 0, p.y - r.maxY)
    return hypot(dx, dy)
  }
}

/// Whether a recorded launch origin belongs to the session that is starting.
public enum FocusLaunchMatch {
  /// How long a recorded origin stays usable (the start sheet can stay open a while).
  public static let maxAge: TimeInterval = 900

  /// Blocks match by id. A task match counts only when one side has no block: a task split into parts has several
  /// blocks with the same task, and a session for part 2 must not grow out of part 1's tile.
  public static func matches(
    recordBlock: UUID?, recordTask: UUID?, recordedAt: Date,
    sessionBlock: UUID?, sessionTask: UUID?, now: Date, maxAge: TimeInterval = maxAge
  ) -> Bool {
    let age = now.timeIntervalSince(recordedAt)
    guard age >= -1, age < maxAge else { return false }
    if let r = recordBlock, let s = sessionBlock { return r == s }
    if let r = recordTask, let s = sessionTask { return r == s }
    return false
  }
}
