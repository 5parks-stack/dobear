import AppKit
import SwiftUI

/// Draws straight into a layer's bitmap. It copies like SwiftUI's canvas context (a copy keeps its own position,
/// opacity and clip) but skips SwiftUI's work on every frame.
struct DeskPen {
  enum Ink { case color(Color) }
  let cg: CGContext
  var opacity = 1.0
  private var t: CGAffineTransform
  private var clips: [CGPath] = []
  @MainActor private static var inks: [Color: CGColor] = [:]

  /// `height` flips the bitmap so y runs down, as in the drawing code.
  init(_ cg: CGContext, height: CGFloat) {
    self.cg = cg
    t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
  }
  mutating func translateBy(x: CGFloat, y: CGFloat) { t = t.translatedBy(x: x, y: y) }
  mutating func rotate(by a: Angle) { t = t.rotated(by: a.radians) }
  mutating func scaleBy(x: CGFloat, y: CGFloat) { t = t.scaledBy(x: x, y: y) }
  mutating func clip(to p: Path) { clips.append(p.applying(t).cgPath) }

  @MainActor func fill(_ p: Path, with ink: Ink) { paint(p, ink) { $0.fillPath() } }
  @MainActor func stroke(_ p: Path, with ink: Ink, style: StrokeStyle) {
    paint(p, ink) { $0.setLineWidth(style.lineWidth); $0.setLineCap(style.lineCap); $0.setLineJoin(style.lineJoin); $0.strokePath() }
  }
  @MainActor func stroke(_ p: Path, with ink: Ink, lineWidth: CGFloat) { stroke(p, with: ink, style: StrokeStyle(lineWidth: lineWidth)) }

  @MainActor private func paint(_ p: Path, _ ink: Ink, _ go: (CGContext) -> Void) {
    guard case .color(let colour) = ink, opacity > 0 else { return }
    let c = Self.inks[colour] ?? NSColor(colour).cgColor
    // Fading pieces make their own colours; keep the set small.
    if Self.inks.count > 200 { Self.inks = [:] }
    Self.inks[colour] = c
    cg.saveGState()
    for clip in clips { cg.addPath(clip); cg.clip() }
    cg.concatenate(t)
    cg.setAlpha(opacity)
    cg.setFillColor(c); cg.setStrokeColor(c)
    cg.addPath(p.cgPath)
    go(cg)
    cg.restoreGState()
  }
}
