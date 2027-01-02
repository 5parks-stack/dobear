import DoBearAI
import SwiftUI

/// Shapes shared by the two cards. Everything is flat colour on a 1080-unit wide canvas, in the setup art's palette.
enum ShareArt {
  typealias P = BearScene.P
  static let night = Color(hex: 0x14204A)
  static let nightGround = Color(hex: 0x0A1230)

  static func circle(_ p: CGPoint, _ r: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
  }

  static func polygon(_ points: [CGPoint]) -> Path {
    var p = Path()
    p.addLines(points)
    p.closeSubpath()
    return p
  }

  /// A rounded hill from `x0` to `x1`, filled down to `base`.
  static func hill(_ x0: CGFloat, _ x1: CGFloat, top: CGFloat, base: CGFloat) -> Path {
    var p = Path()
    let lift = top - (base - top) * 0.32
    p.move(to: CGPoint(x: x0, y: base))
    p.addCurve(to: CGPoint(x: x1, y: base), control1: CGPoint(x: x0 + (x1 - x0) * 0.2, y: lift),
               control2: CGPoint(x: x1 - (x1 - x0) * 0.2, y: lift))
    p.closeSubpath()
    return p
  }

  static func star(_ p: CGPoint, _ r: CGFloat) -> Path {
    var s = Path()
    for i in 0..<4 {
      let a = Double(i) * .pi / 2 - .pi / 2
      let tip = CGPoint(x: p.x + cos(a) * r, y: p.y + sin(a) * r)
      let next = CGPoint(x: p.x + cos(a + .pi / 2) * r, y: p.y + sin(a + .pi / 2) * r)
      if i == 0 { s.move(to: tip) }
      s.addQuadCurve(to: next, control: p)
    }
    s.closeSubpath()
    return s
  }

  // MARK: Words

  static func text(_ string: String, _ size: CGFloat, _ colour: Color) -> Text {
    Text(string).font(.system(size: size, weight: .black, design: .rounded)).foregroundColor(colour)
  }

  /// Draws one line, made smaller if it would be wider than `width`. Returns where it landed.
  @discardableResult
  static func line(_ c: inout GraphicsContext, _ string: String, at p: CGPoint, size: CGFloat, width: CGFloat, colour: Color,
                   anchor: UnitPoint = .center) -> CGRect {
    let huge = CGSize(width: 10_000, height: 10_000)
    let natural = c.resolve(text(string, size, colour)).measure(in: huge).width
    let words = c.resolve(text(string, natural > width ? size * width / natural : size, colour))
    let s = words.measure(in: huge)
    let rect = CGRect(x: p.x - s.width * anchor.x, y: p.y - s.height * anchor.y, width: s.width, height: s.height)
    c.draw(words, in: rect)
    return rect
  }

  /// The navy tiled logo and the name.
  static func mark(_ c: inout GraphicsContext, at p: CGPoint, colour: Color, anchor: UnitPoint = .center) {
    let tile: CGFloat = 62, gap: CGFloat = 16
    let name = c.resolve(text("DoBear", 42, colour))
    let words = name.measure(in: CGSize(width: 1000, height: 200))
    let x = p.x - (tile + gap + words.width) * anchor.x
    var logo = c
    logo.translateBy(x: x, y: p.y - tile / 2)
    // A hairline of the same colour keeps the navy tile visible on dark ground.
    logo.fill(Path(roundedRect: CGRect(x: -3, y: -3, width: tile + 6, height: tile + 6), cornerRadius: tile * 0.27, style: .continuous),
              with: .color(colour.opacity(0.9)))
    BearMark.draw(in: &logo, size: CGSize(width: tile, height: tile), mood: .alert, headphones: false, tile: true, onAccent: false)
    c.draw(name, in: CGRect(x: x + tile + gap, y: p.y - words.height / 2, width: words.width, height: words.height))
  }

  /// A coloured label for the transparent version, readable on any photo.
  static func label(_ c: inout GraphicsContext, _ string: String, at p: CGPoint, size: CGFloat, width: CGFloat, fill: Color, ink: Color) {
    let natural = c.resolve(text(string, size, ink)).measure(in: CGSize(width: 10_000, height: 1000)).width
    let w = min(natural, width) + size * 0.9, h = size * 1.42
    let box = CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
    c.fill(Path(roundedRect: box.insetBy(dx: -12, dy: -12), cornerRadius: h * 0.5 + 12, style: .continuous), with: .color(P.cream))
    c.fill(Path(roundedRect: box, cornerRadius: h * 0.5, style: .continuous), with: .color(fill))
    line(&c, string, at: p, size: size, width: width, colour: ink)
  }

  /// The mark on its own dark pill, for the transparent version.
  static func badge(_ c: inout GraphicsContext, at p: CGPoint) {
    let box = CGRect(x: p.x - 140, y: p.y - 42, width: 280, height: 84)
    c.fill(Path(roundedRect: box, cornerRadius: 42, style: .continuous), with: .color(night))
    mark(&c, at: p, colour: P.cream)
  }
}
