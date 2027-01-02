import SwiftUI

/// Short scenes inside a window. Each is a pure function of time, so it can't drift, stick or hold anything up.
private func ease(_ t: Double, _ a: Double, _ b: Double) -> CGFloat {
  let f = max(0, min(1, (t - a) / (b - a)))
  return CGFloat(f * f * (3 - 2 * f))
}
private func mix(_ a: CGPoint, _ b: CGPoint, _ k: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k) }

/// Up over the edge, one shove, dust off, gone. With nothing to move it shrugs.
@MainActor enum ReplanScene {
  /// When the blocks start to move.
  nonisolated static let shove = 0.26
  nonisolated static func length(_ shrug: Bool) -> Double { shrug ? 1.35 : 1.55 }

  /// How far up it is (0 hidden … 1), how far along (head units), and the pose.
  nonisolated static func frame(_ t: Double, shrug: Bool) -> (rise: CGFloat, x: CGFloat, pose: DeskPose) {
    let end = length(shrug)
    let rise = ease(t, 0, 0.2) * (1 - ease(t, end - 0.26, end))
    var p = DeskPose()
    if shrug {
      var s = DeskPose()
      s.handL = CGPoint(x: -1.32, y: 0.78); s.handR = CGPoint(x: 1.32, y: 0.78)
      s.headTilt = 11; s.lift = 0.10; s.smile = 0.3
      p.blend(to: s, ease(t, 0.2, 0.45) * (1 - ease(t, 0.9, 1.15)))
      return (rise, 0, p)
    }
    var wind = DeskPose()
    wind.turn = -1; wind.lean = 7; wind.handL = CGPoint(x: -0.75, y: 1.0); wind.handR = CGPoint(x: -0.35, y: 1.15)
    var push = DeskPose()
    push.turn = -1; push.lean = -13; push.eyes = 0.6
    push.handL = CGPoint(x: -1.75, y: 0.95); push.handR = CGPoint(x: -1.45, y: 1.25)
    var dust = DeskPose()
    let clap = CGFloat(sin((t - 0.62) * 21))
    dust.fold = 1; dust.smile = 1; dust.headTilt = -3
    dust.handL = CGPoint(x: -0.13, y: 1.18 + 0.16 * clap); dust.handR = CGPoint(x: 0.13, y: 1.18 - 0.16 * clap)
    p.blend(to: wind, ease(t, 0.04, 0.2))
    p.blend(to: push, ease(t, 0.2, 0.36))
    p.blend(to: dust, ease(t, 0.5, 0.72))
    return (rise, -0.45 * ease(t, 0.2, 0.36) * (1 - ease(t, 0.5, 0.75)), p)
  }

  static func draw(_ c: DeskPen, _ size: CGSize, _ t: Double, r: CGFloat, shrug: Bool) {
    let f = frame(t, shrug: shrug)
    let feet = CGPoint(x: size.width / 2 + f.x * r, y: size.height + (0.42 + 3.3 * (1 - f.rise)) * r)
    DeskRig(r: r, pose: f.pose).draw(c, feet: feet, height: 99 * r, file: false, sleeping: nil, confetti: nil)
    guard !shrug else { return }
    for i in 0..<6 {
      let k = (t - 0.7 - Double(i) * 0.07) / 0.45
      guard k > 0, k < 1 else { continue }
      var q = c
      q.opacity = 0.6 * (1 - k)
      let side: CGFloat = i % 2 == 0 ? -1 : 1, s = (0.06 + 0.08 * CGFloat(k)) * r
      let x = feet.x + side * (0.25 + 0.6 * CGFloat(k)) * r, y = feet.y - (1.05 + 0.15 * CGFloat(i % 3) + 0.2 * CGFloat(k)) * r
      q.fill(Path(ellipseIn: CGRect(x: x - s, y: y - s, width: 2 * s, height: 2 * s)), with: .color(Color(white: 0.75)))
    }
  }
}

/// The Coach shuffles three cards while it waits, stops to think, and holds one up when the answer is in.
@MainActor enum ThinkScene {
  nonisolated static let beat = 1.15, finale = 1.1
  struct Card: Equatable { var at: CGPoint, tilt: CGFloat, hue: Int, opacity: CGFloat = 1, moving = false }

  nonisolated static func waiting(_ t: Double) -> (pose: DeskPose, cards: [Card]) {
    let n = Int(t / beat), u = t / beat - Double(n)
    // Three shuffles, then a moment's thought.
    let thinking = n % 4 == 3, moves = n - n / 4
    let slots = [CGPoint(x: -0.80, y: 1.52), CGPoint(x: 0, y: 1.56), CGPoint(x: 0.80, y: 1.52)]
    let top = CGPoint(x: 0, y: 1.02), restL = CGPoint(x: -0.98, y: 1.42), restR = CGPoint(x: 0.98, y: 1.42)
    var p = DeskPose()
    p.sit = 1; p.headphones = 1; p.fold = 0.55; p.smile = 0.3
    p.handL = restL; p.handR = restR
    p.lift = 0.012 * CGFloat(sin(t * 2 * .pi / beat))
    var cards: [Card] = []
    if thinking {
      let k = ease(u, 0.05, 0.32) * (1 - ease(u, 0.72, 0.98))
      p.handR = mix(restR, CGPoint(x: 0.42, y: 0.74), k)
      p.headTilt = 9 * k; p.turn = -0.45 * k; p.smile = 0.3 * (1 - k)
      for i in 0..<3 { cards.append(Card(at: slots[i], tilt: CGFloat(i - 1) * 5, hue: (i + moves) % 3)) }
    } else {
      // One paw lifts the left card, the other takes it over the middle and lays it down on the right.
      let there = ease(u, 0.06, 0.46), back = ease(u, 0.46, 0.88)
      p.handL = u < 0.46 ? mix(restL, top, there) : mix(top, restL, back)
      p.handR = u < 0.46 ? mix(restR, top, there) : mix(top, restR, back)
      p.turn = 0.7 * (-ease(u, 0, 0.12) + 2 * ease(u, 0.2, 0.75) - ease(u, 0.8, 1))
      let slide = ease(u, 0.25, 0.75)
      cards.append(Card(at: mix(slots[1], slots[0], slide), tilt: -5 * slide, hue: (1 + moves) % 3))
      cards.append(Card(at: mix(slots[2], slots[1], slide), tilt: 5 * (1 - slide), hue: (2 + moves) % 3))
      let at = u < 0.46 ? mix(slots[0], CGPoint(x: 0, y: 0.98), there) : mix(CGPoint(x: 0, y: 0.98), slots[2], back)
      cards.append(Card(at: at, tilt: -5 + 5 * there + 5 * back, hue: moves % 3, moving: true))
    }
    return (p, cards)
  }

  /// `answered` is when the answer arrived, on the same clock.
  nonisolated static func frame(_ t: Double, answered: Double?) -> (pose: DeskPose, cards: [Card]) {
    guard let answered, t > answered else { return waiting(t) }
    var (p, cards) = waiting(answered)
    let k = ease(t - answered, 0, 0.3)
    var up = DeskPose()
    up.sit = 1; up.smile = 1; up.headTilt = -4; up.headphones = 0; up.fold = 0
    up.handL = CGPoint(x: -0.98, y: 1.42); up.handR = CGPoint(x: 1.22, y: 0.30)
    p.blend(to: up, k)
    for i in cards.indices {
      if i == cards.count - 1 {
        cards[i].at = mix(cards[i].at, CGPoint(x: 1.30, y: -0.22), k)
        cards[i].tilt += (8 - cards[i].tilt) * k; cards[i].moving = true
      } else { cards[i].opacity = 1 - k }
    }
    return (p, cards)
  }

  static func draw(_ c: DeskPen, _ size: CGSize, _ t: Double, r: CGFloat, answered: Double?, dark: Bool) {
    let f = frame(t, answered: answered)
    // Fades as one picture, not shape by shape.
    let fade = answered.map { 1 - ease(t - $0, finale - 0.25, finale) } ?? 1
    if fade < 1 { c.cg.saveGState(); c.cg.setAlpha(fade); c.cg.beginTransparencyLayer(auxiliaryInfo: nil) }
    defer { if fade < 1 { c.cg.endTransparencyLayer(); c.cg.restoreGState() } }
    var rig = DeskRig(r: r, pose: f.pose, gear: dark ? Color(red: 0.79, green: 0.82, blue: 0.93) : DeskRig.ink)
    rig.props = { pen, p in
      for card in f.cards.sorted(by: { !$0.moving && $1.moving }) { Self.card(pen, card, at: p(card.at.x, card.at.y), r: r) }
    }
    rig.draw(c, feet: CGPoint(x: size.width / 2, y: size.height - 0.45 * r), file: false, sleeping: nil, confetti: nil)
  }

  private static func card(_ c: DeskPen, _ card: Card, at q: CGPoint, r: CGFloat) {
    var c = c
    c.opacity *= Double(card.opacity)
    c.translateBy(x: q.x, y: q.y)
    c.rotate(by: .degrees(card.tilt))
    let b = CGRect(x: -0.36 * r, y: -0.42 * r, width: 0.72 * r, height: 0.84 * r)
    let shape = Path(roundedRect: b, cornerRadius: 0.11 * r)
    c.fill(shape, with: .color(.white))
    c.stroke(shape, with: .color(.black.opacity(0.22)), lineWidth: 0.75)
    let hue = [Color.orange, Color.green, Color.purple][card.hue]
    c.fill(Path(roundedRect: CGRect(x: b.minX + 0.12 * r, y: b.minY + 0.13 * r, width: 0.48 * r, height: 0.17 * r), cornerRadius: 0.05 * r), with: .color(hue))
    for i in 0..<2 {
      c.fill(Path(roundedRect: CGRect(x: b.minX + 0.12 * r, y: b.minY + (0.42 + 0.16 * CGFloat(i)) * r, width: (i == 0 ? 0.48 : 0.3) * r, height: 0.07 * r), cornerRadius: 1), with: .color(.gray.opacity(0.45)))
    }
  }
}

/// Plays a scene in a layer. Nothing runs before it starts or after it ends.
struct SceneView: NSViewRepresentable {
  /// A new number starts the scene again; nil shows nothing.
  var run: Int?
  var fps: Float = 60
  var length: Double = .infinity
  /// One still picture, for Reduce Motion.
  var still = false
  var paint: @MainActor (DeskPen, CGSize, Double) -> Void
  /// Keeps the scene's time, for whoever needs to know it.
  var clock: SceneClock? = nil

  func makeNSView(context: Context) -> SceneHost { SceneHost() }
  func updateNSView(_ v: SceneHost, context: Context) { v.update(self) }
  static func dismantleNSView(_ v: SceneHost, coordinator: ()) { v.stop() }
}

final class SceneClock { var now = 0.0, run: Int? }

final class SceneHost: NSView {
  private let sprite = DeskSprite()
  private var link: CADisplayLink?, last = 0.0, time = 0.0
  private var scene: SceneView?, running: Int?, over = false
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(sprite)
    sprite.paint = { [weak self] c, s in
      guard let self, self.running != nil, !self.over else { return }
      self.scene?.paint(c, s, self.time)
    }
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func layout() { super.layout(); show() }

  func update(_ s: SceneView) {
    scene = s
    guard s.run != running else { return }
    running = s.run; over = false
    // The same run in a rebuilt view carries on where it was.
    last = 0; time = s.clock?.run == s.run ? s.clock?.now ?? 0 : 0
    s.clock?.run = s.run; s.clock?.now = time
    stop()
    if s.run != nil && !s.still {
      let l = displayLink(target: self, selector: #selector(tick(_:)))
      l.preferredFrameRateRange = CAFrameRateRange(minimum: s.fps, maximum: s.fps, preferred: s.fps)
      l.add(to: .main, forMode: .common)
      link = l
    }
    show()
  }
  func stop() { link?.invalidate(); link = nil }
  @objc private func tick(_ l: CADisplayLink) {
    guard let scene else { return }
    // A busy moment pauses the scene; it never skips part of it.
    if last > 0 { time += min(0.05, max(0, l.targetTimestamp - last)) }
    last = l.targetTimestamp
    scene.clock?.now = time
    if time >= scene.length { stop(); over = true }
    show()
  }
  private func show() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    sprite.place(size: bounds.size, x: bounds.midX, y: 0, scale: window?.backingScaleFactor ?? 2, sharp: true)
    CATransaction.commit()
  }
}
