import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// The Season Climb poster. The trail is the mountain's own ridge, so every season has its own shape.
struct SeasonClimbArt {
  let climb: SeasonClimb
  let format: ShareFormat
  var showNames = false

  private typealias P = BearScene.P

  /// Where the mountain sits in each format.
  private struct Frame {
    let base, top, floor: CGFloat
    let left: CGFloat = 70
    let right, bear: CGFloat
  }
  private var frame: Frame {
    let right: CGFloat = celebrates ? 850 : 790
    return switch format {
    case .story: Frame(base: showNames ? 1290 : 1350, top: 820, floor: 1960, right: right, bear: 78)
    case .square: Frame(base: 860, top: 486, floor: 1120, right: right, bear: 62)
    case .sticker: Frame(base: 800, top: 466, floor: 960, right: right - 40, bear: 66)
    }
  }
  private var celebrates: Bool { !climb.isBaseCamp && (climb.isFinished || climb.isAtTop) }

  private struct Look {
    let sky, far, near, rock, rockLow, rockDeep, ahead: Color
    var words: Color { rockDeep }
    init(_ sky: UInt32, _ far: UInt32, _ near: UInt32, _ rock: UInt32, _ low: UInt32, _ deep: UInt32, _ ahead: UInt32) {
      self.sky = Color(hex: sky)
      self.far = Color(hex: far)
      self.near = Color(hex: near)
      self.rock = Color(hex: rock)
      rockLow = Color(hex: low)
      rockDeep = Color(hex: deep)
      self.ahead = Color(hex: ahead)
    }
  }
  /// Four mountains, one per season. A finished climb keeps its mountain and gets the sunrise.
  private var look: Look {
    let sunrise = celebrates
    return switch climb.palette {
    case 0: Look(sunrise ? 0xFFB992 : 0xDDEBD0, sunrise ? 0xF79E78 : 0xBCD6AF, sunrise ? 0xE57F61 : 0x94BC8D, 0x2C5A48, 0x22483B, 0x1A372F, 0x6B9F78)
    case 1: Look(sunrise ? 0xFFB992 : 0xE8DFF2, sunrise ? 0xF79E78 : 0xCDBEE0, sunrise ? 0xE57F61 : 0xAF9ACB, 0x56386F, 0x452B5B, 0x331F45, 0x8F74B0)
    case 2: Look(sunrise ? 0xFFB992 : 0xD8EEEA, sunrise ? 0xF79E78 : 0xAFDAD3, sunrise ? 0xE57F61 : 0x82BFB8, 0x1F5A63, 0x18474F, 0x11353C, 0x5A9DA0)
    default: Look(sunrise ? 0xFFB992 : 0xFFE4CC, sunrise ? 0xF79E78 : 0xF6C6A4, sunrise ? 0xE57F61 : 0xEFAA85, 0x7A2F3E, 0x5E2433, 0x431A29, 0xCB7762)
    }
  }

  // MARK: Route

  private struct Route {
    /// The ridge from the left edge to the bear.
    var ridge: [CGPoint]
    var flags: [(point: CGPoint, colour: Color)] = []
    var tents: [CGPoint] = []
    var bear: CGPoint
    var flagScale: CGFloat = 1
  }

  private func y(_ height: Double) -> CGFloat { frame.base - (frame.base - frame.top) * height }

  /// Lays the finishes out left to right. Each day's flags share one climb, wide enough to hold them; between days the
  /// trail is level. Crowded days push their neighbours along rather than covering them.
  private func route() -> Route {
    let f = frame, r = f.bear
    let days = Dictionary(grouping: climb.flags, by: \.time).sorted { $0.key < $1.key }.map(\.value)
    func x(_ time: Double) -> CGFloat { f.left + (f.right - f.left) * time }
    var need = days.map { 46 + CGFloat($0.count - 1) * 34 }
    let wanted = need.reduce(0, +)
    let bearX = max(x(climb.time), f.left + r * 1.6 + min(wanted, 220))
    let limit = bearX - r * 1.45, room = limit - f.left - 10
    let squeeze = wanted > room ? room / wanted : 1
    need = need.map { $0 * squeeze }

    var ends = days.map { x($0[0].time) }
    for i in ends.indices { ends[i] = max(ends[i], (i == 0 ? f.left + 10 : ends[i - 1]) + need[i]) }
    for i in ends.indices.reversed() { ends[i] = min(ends[i], i == ends.count - 1 ? limit : ends[i + 1] - need[i + 1]) }

    var out = Route(ridge: [CGPoint(x: -40, y: f.base), CGPoint(x: f.left, y: f.base)], bear: CGPoint(x: bearX, y: y(climb.height)))
    out.flagScale = max(0.55, min(1, squeeze * 1.1))
    var level = 0.0, levels: [(from: CGFloat, to: CGFloat, height: Double)] = [], last = f.left
    for (i, day) in days.enumerated() {
      let from = ends[i] - need[i]
      if from > last { levels.append((last, from, level)) }
      out.ridge.append(CGPoint(x: from, y: y(level)))
      for (n, flag) in day.enumerated() {
        let step = need[i] / CGFloat(day.count)
        let p = CGPoint(x: from + step * CGFloat(n + 1), y: y(flag.height))
        // A small ledge for each flag, unless they are too close together to read as steps.
        if step >= 30 { out.ridge.append(CGPoint(x: p.x - step * 0.42, y: p.y)) }
        out.ridge.append(p)
        out.flags.append((CGPoint(x: p.x - step * (step >= 30 ? 0.2 : 0), y: p.y), Theme.goal(flag.colorIndex).solid))
      }
      level = day.last!.height
      last = ends[i]
    }
    levels.append((last, bearX - r * 1.2, level))
    // A tent for each quiet week, where the level stretch has room for one.
    var pitched: CGFloat = -200
    for week in climb.quietWeeks {
      let at = x(week)
      guard let flat = levels.first(where: { at >= $0.from - 30 && at <= $0.to + 30 }), flat.to - flat.from > 76 else { continue }
      let tent = min(max(at, flat.from + 38), flat.to - 38)
      guard tent - pitched >= 84 else { continue }
      out.tents.append(CGPoint(x: tent, y: y(flat.height)))
      pitched = tent
    }
    out.ridge.append(out.bear)
    return out
  }

  func draw(_ c: inout GraphicsContext) {
    let l = look, f = frame, s = format.size, way = route()
    let bear = way.bear, edge = s.width + 60
    if format.hasBackground { backdrop(&c, l, way) }

    // Ahead of the bear: the part still to climb, or level camp ground at the end.
    var ridge = way.ridge, ahead = [CGPoint](), foot = edge
    let peak = CGPoint(x: format == .sticker ? 940 : 985, y: f.top)
    if celebrates || climb.isFinished {
      ridge.append(CGPoint(x: edge, y: bear.y))
    } else {
      let shelf = CGPoint(x: bear.x + f.bear * 1.5, y: bear.y)
      func on(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: shelf.x + (peak.x - shelf.x) * a, y: shelf.y + (peak.y - shelf.y) * b) }
      ridge.append(shelf)
      ahead = [shelf, on(0.3, 0.38), on(0.46, 0.44), on(0.76, 0.86), peak]
      foot = shelf.x + (f.floor - bear.y) * 0.72
    }
    var mass = ShareArt.polygon(ridge + [CGPoint(x: foot, y: f.floor), CGPoint(x: -40, y: f.floor)])
    var rest = ahead.isEmpty ? Path() : ShareArt.polygon(ahead + [CGPoint(x: edge, y: f.top + 80), CGPoint(x: edge, y: f.floor), CGPoint(x: bear.x, y: f.floor)])
    var ground = c
    if format == .sticker {
      // Cut out like a sticker: a rounded block of mountain with a cream edge round everything.
      let block = Path(roundedRect: CGRect(x: 56, y: 0, width: 968, height: f.floor - 24), cornerRadius: 64, style: .continuous)
      mass = mass.intersection(block)
      if !ahead.isEmpty { rest = rest.intersection(block) }
      ground.clip(to: block)
      var flags = way.flags.map { Self.flagShape(at: $0.point, scale: way.flagScale) }
      if !ahead.isEmpty { flags.append(Self.flagShape(at: peak, scale: 1.1)) }
      for (shapes, width) in [(ahead.isEmpty ? [mass, rig(bear).silhouette] : [mass, rest, rig(bear).silhouette], CGFloat(40)), (flags, 64)] {
        for p in shapes { c.stroke(p, with: .color(P.cream), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)) }
      }
    }

    if !ahead.isEmpty {
      c.fill(rest, with: .color(l.ahead))
      var dots = Path()
      dots.addLines(ahead.map { CGPoint(x: $0.x, y: $0.y + 34) })
      c.stroke(dots, with: .color(P.cream), style: StrokeStyle(lineWidth: 15, lineCap: .round, lineJoin: .round, dash: [1, 36], dashPhase: -30))
      flag(&c, at: peak, colour: P.cream, pole: l.words, scale: 1.1)
    }
    // The mountain climbed so far, in flat bands that echo the ridge.
    c.fill(mass, with: .color(l.rock))
    var inside = c
    inside.clip(to: mass)
    for (drop, colour) in [(CGFloat(130), l.rockLow), (290, l.rockDeep)] {
      inside.fill(ShareArt.polygon([CGPoint(x: -40, y: f.base + drop)] + ridge.map { CGPoint(x: $0.x + drop * 0.25, y: f.base + ($0.y - f.base) * 0.8 + drop) }
        + [CGPoint(x: foot + 200, y: f.floor), CGPoint(x: -40, y: f.floor)]), with: .color(colour))
    }
    for t in way.tents { tent(&c, at: t, scale: 0.66, colour: P.mustard) }
    var trail = Path()
    trail.addLines(ridge)
    ground.stroke(trail, with: .color(P.cream), style: StrokeStyle(lineWidth: 22, lineCap: .round, lineJoin: .round))
    for item in way.flags { flag(&c, at: item.point, colour: item.colour, pole: l.words, scale: way.flagScale) }
    camp(&c, at: bear)
    rig(bear).draw(&c, mood: celebrates || climb.isBaseCamp ? .warm : .alert, eyes: .open, headphones: false)
    words(&c, l)
  }

  // MARK: Pieces

  private func rig(_ p: CGPoint) -> BearRig {
    let pose: BearRig.Pose = celebrates ? .init(left: .raised(-1.45, -0.2), right: .raised(1.45, -0.2))
      : climb.isBaseCamp ? .init(left: .down, right: .raised(1.5, 0.08)) : .init(left: .down, right: .raised(1.45, -0.15))
    return BearRig(feet: CGPoint(x: p.x, y: p.y - 5), r: frame.bear, pose: pose)
  }

  private func camp(_ c: inout GraphicsContext, at p: CGPoint) {
    let r = frame.bear
    if climb.isBaseCamp {
      tent(&c, at: CGPoint(x: p.x + r * 2.35, y: p.y - 6), scale: r / 56, colour: P.mustard)
    } else if celebrates {
      tent(&c, at: CGPoint(x: p.x + r * 2, y: p.y - 6), scale: r / 70, colour: P.coral)
    }
  }

  /// A pennant that flies back down the hill, so the slope never hides it.
  private func flag(_ c: inout GraphicsContext, at p: CGPoint, colour: Color, pole: Color, scale: CGFloat) {
    let h = 126 * scale
    var stick = Path()
    stick.move(to: p)
    stick.addLine(to: CGPoint(x: p.x, y: p.y - h))
    c.stroke(stick, with: .color(pole), style: StrokeStyle(lineWidth: 10 * scale, lineCap: .round))
    c.fill(Self.cloth(at: p, scale: scale), with: .color(colour))
  }

  private static func cloth(at p: CGPoint, scale: CGFloat) -> Path {
    let top = p.y - 126 * scale
    return ShareArt.polygon([CGPoint(x: p.x, y: top - 2), CGPoint(x: p.x - 80 * scale, y: top + 27 * scale), CGPoint(x: p.x, y: top + 58 * scale)])
  }

  private static func flagShape(at p: CGPoint, scale: CGFloat) -> Path {
    var shape = cloth(at: p, scale: scale)
    shape.addRect(CGRect(x: p.x - 5 * scale, y: p.y - 126 * scale, width: 10 * scale, height: 126 * scale))
    return shape
  }

  private func tent(_ c: inout GraphicsContext, at p: CGPoint, scale: CGFloat, colour: Color) {
    let w = 56 * scale, h = 82 * scale
    c.fill(ShareArt.polygon([CGPoint(x: p.x - w, y: p.y), CGPoint(x: p.x, y: p.y - h), CGPoint(x: p.x + w, y: p.y)]), with: .color(colour))
    c.fill(ShareArt.polygon([CGPoint(x: p.x - w * 0.34, y: p.y), CGPoint(x: p.x, y: p.y - h * 0.72), CGPoint(x: p.x + w * 0.34, y: p.y)]),
           with: .color(P.plum))
  }

  private func backdrop(_ c: inout GraphicsContext, _ l: Look, _ way: Route) {
    let s = format.size, f = frame
    c.fill(Path(CGRect(origin: .zero, size: s)), with: .color(l.sky))
    if celebrates {
      let sun = CGPoint(x: way.bear.x, y: way.bear.y - f.bear * 0.9)
      for i in 0..<12 {
        let a = Double(i) / 12 * 2 * .pi, b = a + .pi / 12, far: CGFloat = 2400
        c.fill(ShareArt.polygon([sun, CGPoint(x: sun.x + cos(a) * far, y: sun.y + sin(a) * far), CGPoint(x: sun.x + cos(b) * far, y: sun.y + sin(b) * far)]),
               with: .color(Color(hex: 0xFFC7A2)))
      }
      c.fill(ShareArt.circle(sun, f.bear * 2.85), with: .color(Color(hex: 0xFFE08A)))
    } else {
      c.fill(ShareArt.circle(CGPoint(x: 250, y: f.top + (f.base - f.top) * 0.42), f.bear * 1.6), with: .color(Color(hex: 0xFFE08A)))
    }
    let h = f.base - f.top
    func far(_ peak: CGPoint, _ half: CGFloat, _ colour: Color) {
      c.fill(ShareArt.polygon([CGPoint(x: peak.x - half, y: f.floor), CGPoint(x: peak.x - half * 0.36, y: peak.y + h * 0.42), peak,
                               CGPoint(x: peak.x + half * 0.3, y: peak.y + h * 0.36), CGPoint(x: peak.x + half, y: f.floor)]), with: .color(colour))
    }
    far(CGPoint(x: 640, y: f.top + h * 0.26), 900, l.far)
    far(CGPoint(x: 60, y: f.top + h * 0.6), 720, l.near)
  }

  // MARK: Words

  private var big: String { climb.isBaseCamp ? "Base camp" : climb.isFinished ? "My climb" : climb.isAtTop ? "At the top" : "Still climbing" }
  private var small: String {
    if climb.isBaseCamp { return climb.isFinished ? "Ready for the next one" : "Here we go" }
    let flags = ShareCard.count(climb.flags.count, "flag"), weeks = ShareCard.count(climb.weeks, "week")
    return climb.isFinished ? "\(weeks), \(flags)" : "\(flags) in \(weeks)"
  }

  private func words(_ c: inout GraphicsContext, _ l: Look) {
    switch format {
    case .story:
      ShareArt.line(&c, big, at: CGPoint(x: 76, y: 340), size: 172, width: 928, colour: l.words, anchor: .leading)
      ShareArt.line(&c, small, at: CGPoint(x: 80, y: 480), size: 72, width: 900, colour: l.words, anchor: .leading)
      names(&c, bottom: 1550, step: 60, size: 44, most: 4)
      ShareArt.mark(&c, at: CGPoint(x: showNames ? 1004 : 80, y: 1540), colour: P.cream, anchor: showNames ? .trailing : .leading)
    case .square:
      ShareArt.line(&c, big, at: CGPoint(x: 62, y: 118), size: 136, width: 900, colour: l.words, anchor: .leading)
      ShareArt.line(&c, small, at: CGPoint(x: 66, y: 226), size: 56, width: 900, colour: l.words, anchor: .leading)
      names(&c, bottom: 1024, step: 48, size: 34, most: 3)
      ShareArt.mark(&c, at: CGPoint(x: showNames ? 1016 : 64, y: 1012), colour: P.cream, anchor: showNames ? .trailing : .leading)
    case .sticker:
      ShareArt.label(&c, climb.isBaseCamp ? big : small, at: CGPoint(x: 540, y: 110), size: 84, width: 860, fill: l.rock, ink: P.cream)
      ShareArt.badge(&c, at: CGPoint(x: 540, y: 1022))
    }
  }

  private func names(_ c: inout GraphicsContext, bottom: CGFloat, step: CGFloat, size: CGFloat, most: Int) {
    guard showNames else { return }
    let shown = climb.goals.prefix(climb.goals.count > most ? most - 1 : most)
    var rows = shown.map { ($0.title, Optional(Theme.goal($0.colorIndex).solid)) }
    if climb.goals.count > most { rows.append(("and \(climb.goals.count - shown.count) more", nil)) }
    for (i, row) in rows.enumerated() {
      let y = bottom - step * CGFloat(rows.count - 1 - i)
      if let colour = row.1 { c.fill(ShareArt.circle(CGPoint(x: 94, y: y), size * 0.32), with: .color(colour)) }
      ShareArt.line(&c, Self.short(row.0), at: CGPoint(x: 130, y: y), size: size, width: 600, colour: P.cream, anchor: .leading)
    }
  }

  private static func short(_ title: String) -> String {
    title.count > 30 ? title.prefix(28).trimmingCharacters(in: .whitespaces) + "…" : title
  }
}
