import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// The Focus Clock poster: the bear's face in the middle of 24 petals, one an hour, midnight at the top.
struct FocusClockArt {
  let clock: BearClock
  let format: ShareFormat

  private typealias P = BearScene.P

  private struct Look {
    let sky, plate, ground, farGround, best, rest, hub, words: Color
    var mood: CoachMood = .warm
    var happy = false
    var headphones = false
  }

  private var kind: BearClock.Kind? { if case .typed(let kind, _) = clock.stage { kind } else { nil } }
  private var start: Int? { if case .typed(_, let start) = clock.stage { start } else { nil } }

  private var look: Look {
    switch kind {
    case .dawn:
      Look(sky: Color(hex: 0xFFC9A3), plate: Color(hex: 0xFFDCC0), ground: P.plum, farGround: Color(hex: 0xE88F6B), best: P.ember, rest: Color(hex: 0xF19C74), hub: P.cream,
           words: P.plum)
    case .day:
      Look(sky: P.mustard, plate: Color(hex: 0xFFDB80), ground: P.forest, farGround: Color(hex: 0x4E8A5B), best: P.ember, rest: Color(hex: 0xEE9A2A), hub: P.cream,
           words: P.forest, happy: true)
    case .dusk:
      Look(sky: P.coral, plate: Color(hex: 0xA93046), ground: Color(hex: 0x3B1A2C), farGround: Color(hex: 0x8A2C3C), best: P.mustard, rest: Color(hex: 0xE27766), hub: P.cream,
           words: Color(hex: 0x3B1A2C))
    case .night:
      Look(sky: ShareArt.night, plate: Color(hex: 0x1F2F68), ground: ShareArt.nightGround, farGround: Color(hex: 0x1A2756), best: P.mustard, rest: Color(hex: 0x5668AE), hub: P.cream,
           words: P.cream, mood: .focused, headphones: true)
    case nil:
      Look(sky: Color(hex: 0xD5E8C8), plate: Color(hex: 0xE8F3DF), ground: P.forest, farGround: Color(hex: 0x93BC86), best: P.coral, rest: P.coral, hub: P.cream, words: P.forest)
    }
  }

  func draw(_ c: inout GraphicsContext) {
    let l = look
    switch format {
    case .story:
      backdrop(&c, l, horizon: 1440)
      ShareArt.line(&c, small, at: CGPoint(x: 540, y: 300), size: 84, width: 900, colour: l.words)
      ShareArt.line(&c, big, at: CGPoint(x: 540, y: 426), size: 184, width: 930, colour: l.words)
      if let hours { ShareArt.line(&c, hours, at: CGPoint(x: 540, y: 570), size: 60, width: 900, colour: l.words) }
      dial(&c, l, centre: CGPoint(x: 540, y: 1094), radius: 438)
      ShareArt.mark(&c, at: CGPoint(x: 72, y: 1542), colour: P.cream, anchor: .leading)
    case .square:
      backdrop(&c, l, horizon: 930)
      ShareArt.line(&c, small, at: CGPoint(x: 540, y: 66), size: 56, width: 900, colour: l.words)
      ShareArt.line(&c, big, at: CGPoint(x: 540, y: 152), size: 128, width: 900, colour: l.words)
      if let hours { ShareArt.line(&c, hours, at: CGPoint(x: 540, y: 250), size: 46, width: 900, colour: l.words) }
      dial(&c, l, centre: CGPoint(x: 540, y: 676), radius: 362)
      ShareArt.mark(&c, at: CGPoint(x: 48, y: 1018), colour: P.cream, anchor: .leading)
    case .sticker:
      let centre = CGPoint(x: 540, y: 440), radius: CGFloat = 384
      let shape = petals(centre, radius).map(\.path) + [ShareArt.circle(centre, radius * 0.5)]
      for (grow, colour) in [(CGFloat(80), P.cream), (46, kind == .dusk ? l.plate : l.sky)] {
        for p in shape {
          c.fill(p, with: .color(colour))
          c.stroke(p, with: .color(colour), style: StrokeStyle(lineWidth: grow, lineJoin: .round))
        }
      }
      dial(&c, l, centre: centre, radius: radius)
      ShareArt.label(&c, kind == nil ? "My first-week clock" : small + " " + big, at: CGPoint(x: 540, y: 894), size: 88, width: 860, fill: l.ground, ink: P.cream)
      ShareArt.badge(&c, at: CGPoint(x: 540, y: 1030))
    }
  }

  private var small: String { kind == nil ? "My first-week" : "I’m a" }
  private var big: String { kind?.bear ?? "clock" }
  private var hours: String? { start.map(ShareCard.hours(from:)) }

  // MARK: Dial

  private struct Petal {
    let hour: Int
    let path: Path
    let isDot: Bool
  }

  /// Chunky tapered petals that grow out from behind the bear. An hour with no focus is a dot.
  private func petals(_ centre: CGPoint, _ radius: CGFloat) -> [Petal] {
    clock.petals.enumerated().map { hour, share in
      let turn = CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: (Double(hour) + 0.5) * .pi / 12)
      guard share > 0 else {
        return Petal(hour: hour, path: ShareArt.circle(CGPoint(x: 0, y: -radius * 0.505), radius * 0.027).applying(turn), isDot: true)
      }
      // A wedge a little narrower than its hour, closed by the circle that touches both sides.
      let half = atan(tan(Double.pi / 24) * 0.9), tip = radius * (0.55 + 0.45 * share)
      let middle = tip / (1 + sin(half)), foot = radius * 0.3
      var p = Path()
      p.move(to: CGPoint(x: -foot * sin(half), y: -foot * cos(half)))
      p.addArc(center: CGPoint(x: 0, y: -middle), radius: middle * sin(half), startAngle: .radians(.pi - half), endAngle: .radians(half), clockwise: false)
      p.addLine(to: CGPoint(x: foot * sin(half), y: -foot * cos(half)))
      p.closeSubpath()
      return Petal(hour: hour, path: p.applying(turn), isDot: false)
    }
  }

  private func dial(_ c: inout GraphicsContext, _ l: Look, centre: CGPoint, radius: CGFloat) {
    if format.hasBackground { c.fill(ShareArt.circle(centre, radius * 1.045), with: .color(l.plate)) }
    for petal in petals(centre, radius) {
      let best = start.map { (petal.hour - $0 + 24) % 24 < BearClock.stretchHours } ?? true
      c.fill(petal.path, with: .color(best && !petal.isDot ? l.best : l.rest))
    }
    c.fill(ShareArt.circle(centre, radius * 0.43), with: .color(l.hub))
    let size = radius * (l.headphones ? 0.77 : 0.71)
    var face = c
    face.translateBy(x: centre.x - size / 2, y: centre.y - size / 2)
    BearMark.draw(in: &face, size: CGSize(width: size, height: size), mood: l.mood, headphones: l.headphones, tile: false, onAccent: false,
                  happy: l.happy)
    // From here on, units of the head's radius from its middle, as in BearMark.
    let r = size / 2.2
    face.translateBy(x: size / 2, y: size / 2 + 0.055 * r)
    face.scaleBy(x: r, y: r)
    switch kind {
    case .dawn: mug(&face)
    case .dusk: sunglasses(&face)
    case nil: sprout(&face)
    default: break
    }
  }

  // MARK: What each bear wears

  private func mug(_ c: inout GraphicsContext) {
    let cup = CGRect(x: 0.42, y: 0.5, width: 0.62, height: 0.6)
    c.stroke(Path(ellipseIn: CGRect(x: cup.maxX - 0.14, y: cup.minY + 0.1, width: 0.38, height: 0.36)), with: .color(P.mustard), lineWidth: 0.1)
    c.fill(Path(roundedRect: cup, cornerRadius: 0.13), with: .color(P.mustard))
    c.fill(Path(roundedRect: CGRect(x: cup.minX, y: cup.minY + 0.22, width: cup.width, height: 0.13), cornerRadius: 0), with: .color(P.cream))
  }

  private func sunglasses(_ c: inout GraphicsContext) {
    for side: CGFloat in [-1, 1] {
      func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: side * x, y: y) }
      var lens = Path()
      lens.move(to: p(0.13, -0.26))
      lens.addQuadCurve(to: p(0.8, -0.3), control: p(0.46, -0.36))
      lens.addCurve(to: p(0.47, 0.22), control1: p(0.88, 0), control2: p(0.72, 0.22))
      lens.addCurve(to: p(0.13, -0.26), control1: p(0.22, 0.22), control2: p(0.1, 0.02))
      lens.closeSubpath()
      c.fill(lens, with: .color(BearMark.ink))
      var arm = Path()
      arm.move(to: p(0.78, -0.24))
      arm.addLine(to: p(1.03, -0.2))
      c.stroke(arm, with: .color(BearMark.ink), style: StrokeStyle(lineWidth: 0.07))
    }
    var bridge = Path()
    bridge.move(to: CGPoint(x: -0.16, y: -0.2))
    bridge.addQuadCurve(to: CGPoint(x: 0.16, y: -0.2), control: CGPoint(x: 0, y: -0.28))
    c.stroke(bridge, with: .color(BearMark.ink), style: StrokeStyle(lineWidth: 0.08))
    for x in [CGFloat(-0.6), 0.28] {
      c.fill(ShareArt.polygon([CGPoint(x: x, y: -0.2), CGPoint(x: x + 0.17, y: -0.21), CGPoint(x: x + 0.05, y: 0.06), CGPoint(x: x - 0.02, y: 0)]),
             with: .color(P.mustard))
    }
  }

  private func sprout(_ c: inout GraphicsContext) {
    let green = Color(hex: 0x3F8F55)
    var stem = Path()
    stem.move(to: CGPoint(x: 0, y: -0.94))
    stem.addLine(to: CGPoint(x: 0, y: -1.24))
    c.stroke(stem, with: .color(green), style: StrokeStyle(lineWidth: 0.09, lineCap: .round))
    for side: CGFloat in [-1, 1] {
      var leaf = Path()
      leaf.move(to: CGPoint(x: 0, y: -1.2))
      leaf.addQuadCurve(to: CGPoint(x: side * 0.42, y: -1.48), control: CGPoint(x: side * 0.06, y: -1.52))
      leaf.addQuadCurve(to: CGPoint(x: 0, y: -1.2), control: CGPoint(x: side * 0.38, y: -1.14))
      c.fill(leaf, with: .color(green))
    }
  }

  // MARK: Sky and ground

  private func backdrop(_ c: inout GraphicsContext, _ l: Look, horizon y: CGFloat) {
    let s = format.size
    c.fill(Path(CGRect(origin: .zero, size: s)), with: .color(l.sky))
    // Midnight is at the top of the dial, so dawn petals point right and dusk ones left: the sun sits on that side.
    switch kind {
    case .dawn:
      c.fill(ShareArt.circle(CGPoint(x: 900, y: y - 60), 270), with: .color(P.mustard))
    case .day:
      c.fill(ShareArt.circle(CGPoint(x: 1080, y: 0), s.height * 0.16), with: .color(P.cream))
    case .dusk:
      c.fill(ShareArt.circle(CGPoint(x: 180, y: y - 60), 270), with: .color(Color(hex: 0xFFAA5C)))
    case .night:
      let moon = format == .story ? CGPoint(x: 900, y: 202) : CGPoint(x: 968, y: 112), r: CGFloat = format == .story ? 92 : 70
      c.fill(ShareArt.circle(moon, r).subtracting(ShareArt.circle(CGPoint(x: moon.x - r * 0.48, y: moon.y - r * 0.28), r * 0.88)), with: .color(P.cream))
      for (x, dy, r) in [(110, 0.09, 20), (250, 0.05, 12), (70, 0.33, 14), (1010, 0.36, 20), (1035, 0.47, 11), (52, 0.45, 18), (60, 0.7, 12), (1015, 0.67, 15)] as [(CGFloat, CGFloat, CGFloat)] {
        c.fill(ShareArt.star(CGPoint(x: x, y: s.height * dy), r), with: .color(P.cream))
      }
    case nil: break
    }
    let bottom = s.height + 40
    c.fill(ShareArt.hill(-260, 640, top: y - 60, base: bottom), with: .color(l.farGround))
    c.fill(ShareArt.hill(520, 1400, top: y - 110, base: bottom), with: .color(l.farGround))
    c.fill(ShareArt.hill(-1700, 2780, top: y, base: bottom + 700), with: .color(l.ground))
  }
}
