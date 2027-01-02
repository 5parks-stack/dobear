import SwiftUI

/// DoBear's bear, drawn with the same shapes as the app's icon and setup art, plus legs that walk and a face that turns.
@MainActor struct DeskRig {
  static let body = Color(red: 0x4A / 255, green: 0x7B / 255, blue: 1)
  static let inner = Color(red: 0x8F / 255, green: 0xB0 / 255, blue: 1)
  static let shade = Color(red: 0x35 / 255, green: 0x60 / 255, blue: 0xD8 / 255)
  static let ink = Color(red: 0x14 / 255, green: 0x18 / 255, blue: 0x26 / 255)
  static let navy = Color(red: 0x0F / 255, green: 0x1B / 255, blue: 0x3D / 255)
  /// Light enough to see on a dark desktop.
  static let slate = Color(red: 0x38 / 255, green: 0x43 / 255, blue: 0x60 / 255)
  static let drop: CGFloat = 2.28

  let r: CGFloat
  let pose: DeskPose
  /// Headphones, light on a dark window.
  var gear = DeskRig.slate
  /// Drawn between the body and the arms; the function turns head units into points.
  var props: ((DeskPen, (CGFloat, CGFloat) -> CGPoint) -> Void)?

  /// `feet` is the middle of the soles.
  func draw(_ c: DeskPen, feet: CGPoint, height: CGFloat = 0, file: Bool, sleeping: Double?, confetti: Double?, steam: Double? = nil) {
    // A soft shadow, smaller while the bear is off the ground.
    var c = c
    c.translateBy(x: feet.x, y: feet.y)
    if let t = confetti { pieces(c, t) }
    let shadow = max(0, (1 - pose.lift * 0.6) * (1 - height / (4 * r)))
    if shadow > 0 {
    c.fill(Path(ellipseIn: CGRect(x: -0.95 * r * shadow, y: -0.07 * r, width: 1.9 * r * shadow, height: 0.17 * r).offsetBy(dx: 0, dy: height)),
           with: .color(.black.opacity(0.16 * shadow)))
    }
    let outer = c
    c.rotate(by: .degrees(pose.lean))
    c.scaleBy(x: 1 + 0.6 * pose.squash, y: 1 - pose.squash)

    // Up is negative. `p` is in head units from the centre of the head.
    let up = pose.lift - 0.42 * pose.sit
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * r, y: (y - Self.drop - up) * r) }
    func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
      let q = p(x, y)
      return Path(ellipseIn: CGRect(x: q.x - rx * r, y: q.y - ry * r, width: 2 * rx * r, height: 2 * ry * r))
    }
    func limb(_ a: CGPoint, _ b: CGPoint, side: CGFloat, width: CGFloat = 0.44) -> Path {
      var l = Path()
      l.move(to: a)
      let elbow = p(side * 1.12, 1.52), f = pose.fold
      let mid = CGPoint(x: (a.x + b.x) / 2 + side * r * 0.12, y: (a.y + b.y) / 2)
      l.addQuadCurve(to: b, control: CGPoint(x: mid.x + (elbow.x - mid.x) * f, y: mid.y + (elbow.y - mid.y) * f))
      return l.strokedPath(StrokeStyle(lineWidth: r * width, lineCap: .round, lineJoin: .round))
    }
    let turn = pose.turn, sit = pose.sit
    let torso = oval(0, 1.38 - 0.12 * sit, 0.79 + 0.04 * sit, 0.75 - 0.15 * sit)

    // Legs and feet, joined to the body so nothing floats. Sitting swings them out in front.
    func foot(_ f: CGPoint, _ side: CGFloat) -> CGPoint {
      CGPoint(x: (f.x + side * 0.24 * sit) * r, y: (-0.255 - f.y - 0.03 * sit) * r)
    }
    let fl = foot(pose.footL, -1), fr = foot(pose.footR, 1)
    // Filled one over another in one colour: looks joined, and costs far less than merging the outlines.
    var shape = [torso]
    for f in [fl, fr] {
      shape.append(Path(ellipseIn: CGRect(x: f.x - 0.31 * r, y: f.y - (0.255 + 0.05 * sit) * r, width: 0.62 * r, height: (0.51 + 0.08 * sit) * r)))
      var leg = Path()
      leg.move(to: CGPoint(x: f.x * 0.75, y: p(0, 1.55).y)); leg.addLine(to: f)
      shape.append(leg.strokedPath(StrokeStyle(lineWidth: 0.46 * r, lineCap: .round)))
    }
    let holding = file || pose.laptop > 0.05 || pose.fold > 0.05 || props != nil
    let shoulderL = p(-0.49, 0.94), shoulderR = p(0.49, 0.94)
    let handL = p(pose.handL.x, pose.handL.y), handR = p(pose.handR.x, pose.handR.y)
    if !holding {
      shape += [limb(shoulderL, handL, side: -1), limb(shoulderR, handR, side: 1)]
    }
    for part in shape { c.fill(part, with: .color(Self.body)) }
    var belly = c
    belly.clip(to: torso)
    belly.fill(oval(0.16 * turn, 1.51 - 0.2 * sit, 0.405, 0.39 - 0.06 * sit), with: .color(Self.inner))
    // Soles show when it sits.
    if sit > 0.3 {
      for f in [fl, fr] {
        c.fill(Path(ellipseIn: CGRect(x: f.x - 0.15 * r, y: f.y - 0.13 * r, width: 0.30 * r, height: 0.27 * r)), with: .color(Self.inner.opacity(sit)))
      }
    }
    // Palms on raised paws.
    if !holding {
      for (h, y) in [(handL, pose.handL.y), (handR, pose.handR.y)] where y < 0.5 {
        c.fill(Path(ellipseIn: CGRect(x: h.x - 0.12 * r, y: h.y - 0.12 * r, width: 0.24 * r, height: 0.24 * r)), with: .color(Self.inner))
      }
    }

    head(c, at: p(0, 0))

    if holding {
      if file { paper(c, at: p(0, 1.22)) }
      if pose.laptop > 0.05 { laptop(c, at: p(0, 1.62), pose.laptop) }
      props?(c, p)
      for (from, to, side) in [(p(-0.55, 1.05), handL, CGFloat(-1)), (p(0.55, 1.05), handR, CGFloat(1))] {
        // Blue on blue needs an edge to be seen.
        if pose.fold > 0.05 {
          var edge = c
          edge.opacity = Double(min(1, pose.fold))
          edge.fill(limb(from, to, side: side, width: 0.53), with: .color(Self.shade))
        }
        c.fill(limb(from, to, side: side), with: .color(Self.body))
      }
    }
    if let t = sleeping { zs(outer, t) }
    if let t = steam { puffs(outer, t) }
  }

  private func head(_ c: DeskPen, at centre: CGPoint) {
    var h = c
    h.translateBy(x: centre.x, y: centre.y + r)
    h.rotate(by: .degrees(pose.headTilt))
    h.translateBy(x: 0, y: -r)
    func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
      Path(ellipseIn: CGRect(x: (x - rx) * r, y: (y - ry) * r, width: 2 * rx * r, height: 2 * ry * r))
    }
    let turn = pose.turn, face = 0.26 * turn
    for s: CGFloat in [-1, 1] {
      h.fill(oval(0.55 * s - 0.06 * turn, -0.78, 0.33, 0.33), with: .color(Self.body))
      h.fill(oval(0.55 * s - 0.02 * turn, -0.78, 0.16, 0.16), with: .color(Self.inner))
    }
    h.fill(oval(0, 0, 1.07, 1), with: .color(Self.body))
    h.fill(oval(face * 1.25, 0.34, 0.30, 0.22), with: .color(Self.inner))
    h.fill(oval(face * 1.35, 0.25, 0.10, 0.065), with: .color(Self.ink))
    let line = StrokeStyle(lineWidth: max(1.2, 0.065 * r), lineCap: .round)
    for s: CGFloat in [-1, 1] {
      let ex = 0.36 * s * (1 - 0.12 * abs(turn)) + face
      if pose.eyes < 0.12 {
        var e = Path()
        e.move(to: CGPoint(x: (ex - 0.15) * r, y: -0.07 * r))
        e.addQuadCurve(to: CGPoint(x: (ex + 0.15) * r, y: -0.07 * r), control: CGPoint(x: ex * r, y: 0.04 * r))
        h.stroke(e, with: .color(Self.ink), style: line)
      } else {
        let ry = 0.16 * max(0.25, pose.eyes)
        h.fill(oval(ex, 0.10 - ry, 0.13, ry), with: .color(Self.ink))
        if pose.eyes > 0.7 { h.fill(oval(ex + 0.045, -0.12, 0.04, 0.04), with: .color(.white)) }
      }
    }
    if pose.cross > 0.05 {
      for s: CGFloat in [-1, 1] {
        let ex = 0.36 * s * (1 - 0.12 * abs(turn)) + face, k = pose.cross
        var b = Path()
        b.move(to: CGPoint(x: (ex + 0.20 * s) * r, y: (-0.30 - 0.12 * k) * r))
        b.addLine(to: CGPoint(x: (ex - 0.17 * s) * r, y: (-0.30 + 0.13 * k) * r))
        h.stroke(b, with: .color(Self.ink.opacity(Double(min(1, k * 1.5)))), style: StrokeStyle(lineWidth: max(1.4, 0.10 * r), lineCap: .round))
      }
    }
    if abs(pose.smile) > 0.15 {
      let w = 0.09 + 0.06 * abs(pose.smile), base = pose.smile < 0 ? 0.47 : 0.38, x = face * 1.25
      var m = Path()
      m.move(to: CGPoint(x: (x - w) * r, y: base * r))
      m.addQuadCurve(to: CGPoint(x: (x + w) * r, y: base * r), control: CGPoint(x: x * r, y: (base + (pose.smile < 0 ? -0.06 : 0.06) + 0.11 * pose.smile) * r))
      h.stroke(m, with: .color(Self.ink), style: StrokeStyle(lineWidth: max(1, 0.05 * r), lineCap: .round))
    }
    if pose.headphones > 0.05 {
      h.opacity = Double(pose.headphones)
      var band = Path()
      band.addArc(center: .zero, radius: 1.09 * r, startAngle: .degrees(188), endAngle: .degrees(352), clockwise: false)
      h.stroke(band, with: .color(gear), style: StrokeStyle(lineWidth: 0.12 * r, lineCap: .round))
      for x: CGFloat in [-1.2, 0.86] {
        h.fill(Path(roundedRect: CGRect(x: x * r, y: -0.3 * r, width: 0.34 * r, height: 0.6 * r), cornerRadius: 0.17 * r), with: .color(gear))
      }
    }
  }

  private func paper(_ c: DeskPen, at q: CGPoint) {
    let w = 0.92 * r, h = 1.12 * r, fold = 0.26 * r
    let b = CGRect(x: q.x - w / 2, y: q.y - h / 2, width: w, height: h)
    var s = Path()
    s.move(to: CGPoint(x: b.minX, y: b.minY)); s.addLine(to: CGPoint(x: b.maxX - fold, y: b.minY))
    s.addLine(to: CGPoint(x: b.maxX, y: b.minY + fold)); s.addLine(to: CGPoint(x: b.maxX, y: b.maxY)); s.addLine(to: CGPoint(x: b.minX, y: b.maxY))
    s.closeSubpath()
    c.fill(s, with: .color(.white))
    c.stroke(s, with: .color(.black.opacity(0.18)), lineWidth: 0.75)
    for i in 0..<3 {
      let y = b.minY + (0.36 + 0.17 * CGFloat(i)) * r
      c.fill(Path(roundedRect: CGRect(x: b.minX + 0.14 * r, y: y, width: (i == 2 ? 0.36 : 0.6) * r, height: 0.06 * r), cornerRadius: 1), with: .color(.gray.opacity(0.45)))
    }
  }

  private func laptop(_ c: DeskPen, at q: CGPoint, _ amount: CGFloat) {
    var c = c
    c.opacity = Double(amount)
    let lid = CGRect(x: q.x - 0.62 * r, y: q.y - 0.40 * r, width: 1.24 * r, height: 0.80 * r)
    c.fill(Path(roundedRect: lid, cornerRadius: 0.11 * r), with: .color(Color(white: 0.82)))
    c.stroke(Path(roundedRect: lid, cornerRadius: 0.11 * r), with: .color(.black.opacity(0.14)), lineWidth: 0.75)
    c.fill(Path(ellipseIn: CGRect(x: q.x - 0.10 * r, y: q.y - 0.10 * r, width: 0.2 * r, height: 0.2 * r)), with: .color(Self.navy.opacity(0.55)))
    c.fill(Path(roundedRect: CGRect(x: lid.minX - 0.1 * r, y: lid.maxY - 0.03 * r, width: lid.width + 0.2 * r, height: 0.11 * r), cornerRadius: 0.05 * r), with: .color(Color(white: 0.70)))
  }

  private func zs(_ c: DeskPen, _ t: Double) {
    for i in 0..<3 {
      let f = (t / 3 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
      var z = c
      z.opacity = min(1, f * 5) * (1 - f)
      let size = r * (0.38 + 0.34 * f)
      let x = r * (1.62 + 0.45 * f + 0.10 * sin(f * 9)), y = -r * (2.6 + 1.4 * f), h = size * 0.27
      var mark = Path()
      mark.move(to: CGPoint(x: x - h, y: y - h)); mark.addLine(to: CGPoint(x: x + h, y: y - h))
      mark.addLine(to: CGPoint(x: x - h, y: y + h)); mark.addLine(to: CGPoint(x: x + h, y: y + h))
      z.stroke(mark, with: .color(Self.body), style: StrokeStyle(lineWidth: size * 0.17, lineCap: .round, lineJoin: .round))
    }
  }

  /// Steam from both ears.
  private func puffs(_ c: DeskPen, _ t: Double) {
    for i in 0..<6 {
      let side: CGFloat = i % 2 == 0 ? -1 : 1, f = (t - 0.35 - Double(i / 2) * 0.3) / 0.7
      guard f > 0, f < 1 else { continue }
      var q = c
      q.opacity = 0.75 * (1 - f)
      let k = CGFloat(f), size = (0.13 + 0.17 * k) * r
      let x = side * (1.15 + 0.75 * k) * r, y = (-2.35 - 0.55 * k) * r
      q.fill(Path(ellipseIn: CGRect(x: x - size, y: y - size, width: 2 * size, height: 2 * size)), with: .color(Color(white: 0.72)))
    }
  }

  private func pieces(_ c: DeskPen, _ t: Double) {
    let colours: [Color] = [Self.body, Self.inner, .orange, .yellow, .pink, .mint]
    for i in 0..<26 {
      let a = Double(i) * 2.399, speed = 95 + Double((i * 37) % 70)
      let life = t - Double(i % 5) * 0.05
      guard life > 0, life < 2.4 else { continue }
      let vx = cos(a) * speed * 0.8, vy = -abs(sin(a)) * speed * 1.4 - 70
      let k = Double(r) / 26
      var q = c
      q.opacity = min(1, (2.4 - life) * 1.6)
      q.translateBy(x: vx * life * k, y: min(0, -Double(r) * 2.6 + (vy * life + 125 * life * life) * k))
      q.rotate(by: .degrees(life * 260 + Double(i) * 40))
      q.fill(Path(roundedRect: CGRect(x: -3.5 * k, y: -1.8 * k, width: 7 * k, height: 3.6 * k), cornerRadius: 1), with: .color(colours[i % colours.count]))
    }
  }
}
