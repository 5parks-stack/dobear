import DoBearAI
import DoBearCore
import SwiftUI

/// The right-hand panel in setup: one flat illustration of the bear per chapter, with no text or cards on top.
/// Three layers (background, ground and props, bear) slide at different speeds when the chapter changes.
/// The bear breathes, and each scene has one small action. All motion stops with Reduce Motion and in snapshots.
///
/// Art rules (owner feedback 2026-12-19):
/// - The bear is one connected silhouette: head, body, arms and feet are united into a single path.
/// - Nothing behind the bear is blue or mid-tone. Backgrounds are light and warm, the ground is near-black.
/// - Props obey their shapes: snow is clipped to its mountain, and everything stands on one ground line.
struct SplashPanel: View {
  let step: OnboardingStep
  let journey: SeasonJourney
  let plan: ChangeSet?
  /// When "Sign and continue" was pressed: the bear writes the user's signature on its page.
  var signingSince: Date?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.onboardingStatic) private var isStatic

  private var still: Bool { reduceMotion || isStatic || !DS.motionEnabled }
  private var kind: BearScene.Kind { BearScene.Kind(step) }
  private var colours: [Color] { journey.focusGoals.map { Theme.goal($0.colour).solid } }

  var body: some View {
    ZStack {
      layer(.back, shift: 24)
      if still {
        layer(.mid, shift: 48, time: BearScene.stillTime)
        layer(.front, shift: 80, time: BearScene.stillTime)
      } else {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
          let t = ctx.date.timeIntervalSinceReferenceDate
          ZStack {
            layer(.mid, shift: 48, time: t)
            layer(.front, shift: 80, time: t)
          }
        }
      }
    }
    .background(BearScene.background(kind))
    .clipped()
    .animation(still ? nil : .easeInOut(duration: 0.6), value: step)
    .accessibilityHidden(true)
  }

  private func layer(_ l: BearScene.Layer, shift: CGFloat, time: Double = 0) -> some View {
    BearScene(scene: kind, layer: l, time: time, goalColours: colours,
              strokes: journey.drawSignature ? journey.strokes : [],
              written: signingSince.map { min(1, max(0, (time - $0.timeIntervalSinceReferenceDate) / OnboardingFlow.signingTime)) } ?? (still || journey.signedAt != nil ? 1 : 0))
      .id(step)
      .transition(.asymmetric(
        insertion: .offset(x: shift).combined(with: .opacity),
        removal: .offset(x: -shift).combined(with: .opacity)))
  }
}

/// A flat vector illustration per chapter, drawn on a Canvas. Deterministic for a given time.
struct BearScene: View {
  enum Kind {
    case sunrise, dream, curious, focus, climb, promise, liftoff
    init(_ step: OnboardingStep) {
      switch step {
      case .start: self = .sunrise
      case .dream: self = .dream
      case .questions: self = .curious
      case .week: self = .focus
      case .goals: self = .climb
      case .promise: self = .promise
      case .launch: self = .liftoff
      }
    }
  }
  enum Layer { case back, mid, front }

  let scene: Kind
  let layer: Layer
  var time: Double = 0
  var goalColours: [Color] = []
  /// The drawn signature for the bear's page (empty = a typed one), and how much of it is written, 0 to 1.
  var strokes: [SignatureStroke] = []
  var written: Double = 1

  /// The frame used for snapshots and Reduce Motion: arms mid-wave, the signature fully written.
  static let stillTime: Double = 0.4

  // Palette: warm lights behind the bear, near-black grounds, a few accents kept away from the bear.
  enum P {
    static let cream = Color(hex: 0xFFF4E2)
    static let peach = Color(hex: 0xFFD9BC)
    static let butter = Color(hex: 0xFBE3B0)
    static let sage = Color(hex: 0xE4EED8)
    static let sand = Color(hex: 0xF6DDBD)
    static let sky = Color(hex: 0xFFE4CC)
    static let mustard = Color(hex: 0xFFC94D)
    static let coral = Color(hex: 0xEC6A4C)
    static let ember = Color(hex: 0xD9533A)
    static let gold = Color(hex: 0xF2B33D)
    static let plum = Color(hex: 0x2B1E2E)
    static let forest = Color(hex: 0x24392F)
    static let pine = Color(hex: 0x1E3832)
    static let wood = Color(hex: 0x3A2A24)
    static let woodTop = Color(hex: 0x5A4034)
    static let rock = Color(hex: 0x4E2530)
    static let rockFar = Color(hex: 0xF0B08F)
    static let ink = Color(hex: 0x1E2340)
    static let paper = Color(hex: 0xFFFDF7)
    static let shade = Color(hex: 0x3563E9)
  }

  static func background(_ k: Kind) -> Color {
    switch k {
    case .sunrise: P.peach
    case .dream: P.butter
    case .curious: P.sage
    case .focus: P.sand
    case .climb: P.sky
    case .promise: Color(hex: 0xFBEFDC)
    case .liftoff: P.mustard
    }
  }

  private var colours: [Color] {
    goalColours.isEmpty ? [Color(hex: 0x4A7BFF), P.coral, Color(hex: 0x3CB179), P.gold] : goalColours
  }

  var body: some View {
    Canvas { c, size in
      draw(&c, size)
      if layer == .back { Self.grain(&c, size, seed: 7) }
    }
  }

  // MARK: Scenes

  private func draw(_ c: inout GraphicsContext, _ s: CGSize) {
    let w = s.width, h = s.height
    let ground = h * 0.8
    let r = min(w * 0.155, h * 0.092)
    let t = time
    switch scene {
    case .sunrise:
      switch layer {
      case .back:
        let sun = CGPoint(x: w * 0.5, y: ground - r * 1.9)
        let R = w * 0.38
        c.fill(circle(sun, R), with: .color(P.cream))
        for i in 0..<4 {
          let y = sun.y + R * (0.36 + CGFloat(i) * 0.16)
          c.fill(Path(CGRect(x: sun.x - R, y: y, width: 2 * R, height: R * (0.025 + CGFloat(i) * 0.02))), with: .color(P.peach))
        }
        mound(&c, from: -0.12 * w, to: 0.36 * w, top: ground - h * 0.12, base: ground + 4, colour: P.coral)
        mound(&c, from: 0.66 * w, to: 1.14 * w, top: ground - h * 0.17, base: ground + 4, colour: P.ember)
      case .mid:
        groundFill(&c, s, y: ground, bump: 0.012, colour: P.plum)
        flag(&c, base: CGPoint(x: w * 0.8, y: ground + 3), height: h * 0.15, cloth: P.gold, pole: P.cream, t: t)
      case .front:
        let feet = CGPoint(x: w * 0.47, y: ground + 2)
        let swing = CGFloat(sin(t * 2 * .pi / 2.6)) * 0.3
        bear(&c, feet: feet, r: r, t: t, pose: .init(left: .down, right: .raised(1.5 + swing * 0.25, 0.08 - abs(swing) * 0.2)), mood: .warm)
      }

    case .dream:
      let cloud = CGPoint(x: w * 0.6, y: h * 0.24)
      switch layer {
      case .back:
        mound(&c, from: -0.2 * w, to: 1.2 * w, top: ground - h * 0.05, base: ground + 4, colour: Color(hex: 0xF0C27A))
      case .mid:
        groundFill(&c, s, y: ground, bump: 0.01, colour: P.forest)
        for (i, x) in [0.12, 0.2, 0.78, 0.9].enumerated() {
          flower(&c, at: CGPoint(x: w * x, y: ground + h * (0.03 + 0.02 * CGFloat(i % 2))), size: r * 0.28, colour: colours[i % colours.count])
        }
      case .front:
        let drift = CGFloat(sin(t * 2 * .pi / 6)) * r * 0.08
        let cl = CGPoint(x: cloud.x + drift, y: cloud.y)
        for (dx, dy, rad) in [(-1.25, 0.15, 0.95), (0.0, -0.25, 1.25), (1.25, 0.1, 0.95), (0.55, 0.55, 0.9), (-0.6, 0.6, 0.85)] as [(CGFloat, CGFloat, CGFloat)] {
          c.fill(circle(CGPoint(x: cl.x + dx * r, y: cl.y + dy * r), rad * r), with: .color(P.paper))
        }
        let n = CGFloat(min(colours.count, 4))
        for (i, col) in colours.prefix(4).enumerated() {
          c.fill(circle(CGPoint(x: cl.x + (CGFloat(i) - (n - 1) / 2) * r * 0.62, y: cl.y + r * 0.15), r * 0.2), with: .color(col))
        }
        let feet = CGPoint(x: w * 0.36, y: ground + 2)
        let head = CGPoint(x: feet.x, y: feet.y - BearRig.feetDrop * r)
        let pulse = 1 + 0.08 * CGFloat(sin(t * 2 * .pi / 2))
        c.fill(circle(CGPoint(x: head.x + r * 1.45, y: head.y - r * 1.25), r * 0.16 * pulse), with: .color(P.paper))
        c.fill(circle(CGPoint(x: head.x + r * 1.95, y: head.y - r * 1.85), r * 0.24 * pulse), with: .color(P.paper))
        bear(&c, feet: feet, r: r, t: t, pose: .init(left: .down, right: .down), mood: .warm, eyes: .half)
      }

    case .curious:
      switch layer {
      case .back:
        card(&c, CGRect(x: w * 0.07, y: h * 0.1, width: w * 0.28, height: w * 0.2), angle: -8, colour: P.mustard, mark: "?")
        card(&c, CGRect(x: w * 0.66, y: h * 0.17, width: w * 0.24, height: w * 0.18), angle: 7, colour: P.coral, mark: "!")
      case .mid:
        groundFill(&c, s, y: ground, bump: 0.01, colour: P.pine)
      case .front:
        let feet = CGPoint(x: w * 0.42, y: ground + 2)
        let bob = CGFloat(sin(t * 2 * .pi / 2.4)) * 0.08
        let hand = CGPoint(x: 1.18, y: 0.5 + bob)
        bear(&c, feet: feet, r: r, t: t, pose: .init(left: .down, right: .raised(hand.x, hand.y)), mood: .alert) { c, rig in
          let grip = rig.p(hand.x, hand.y)
          let lens = rig.p(hand.x + 0.55, hand.y - 0.95)
          var handle = Path()
          handle.move(to: grip)
          handle.addLine(to: CGPoint(x: lens.x - (lens.x - grip.x) * 0.38, y: lens.y - (lens.y - grip.y) * 0.38))
          c.stroke(handle, with: .color(P.wood), style: StrokeStyle(lineWidth: r * 0.16, lineCap: .round))
          c.fill(circle(lens, r * 0.46), with: .color(Color.white.opacity(0.55)))
          c.stroke(circle(lens, r * 0.46), with: .color(P.gold), lineWidth: r * 0.11)
          var shine = Path()
          shine.addArc(center: lens, radius: r * 0.3, startAngle: .degrees(200), endAngle: .degrees(250), clockwise: false)
          c.stroke(shine, with: .color(.white), style: StrokeStyle(lineWidth: r * 0.06, lineCap: .round))
          // The paw closes over the handle.
          c.fill(circle(grip, r * 0.22), with: .color(BearMark.body))
        }
      }

    case .focus:
      let desk = h * 0.7
      switch layer {
      case .back:
        // Wall planner, upper left: seven days with a few blocks in the goal colours.
        let board = CGRect(x: w * 0.08, y: h * 0.1, width: w * 0.44, height: h * 0.24)
        c.fill(Path(roundedRect: board.offsetBy(dx: 0, dy: 5), cornerRadius: 10), with: .color(.black.opacity(0.06)))
        c.fill(Path(roundedRect: board, cornerRadius: 10), with: .color(P.paper))
        let col = board.width / 7
        let slots: [[CGFloat]] = [[0.18, 0.55], [0.3], [0.2, 0.62], [0.4], [0.16, 0.5], [], [0.35]]
        for d in 0..<7 {
          let x = board.minX + CGFloat(d) * col
          if d > 0 {
            var line = Path()
            line.move(to: CGPoint(x: x, y: board.minY + 12))
            line.addLine(to: CGPoint(x: x, y: board.maxY - 12))
            c.stroke(line, with: .color(P.ink.opacity(0.08)), lineWidth: 1)
          }
          for (i, y) in slots[d].enumerated() {
            let rect = CGRect(x: x + col * 0.16, y: board.minY + board.height * y, width: col * 0.68, height: board.height * 0.2)
            c.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(colours[(d + i) % colours.count]))
          }
        }
        clock(&c, center: CGPoint(x: w * 0.77, y: h * 0.2), r: w * 0.1)
      case .mid:
        break
      case .front:
        let nod = CGFloat(max(0, sin(t * 2 * .pi / 1.1))) * r * 0.03
        let feet = CGPoint(x: w * 0.5, y: desk + r * 1.0 + nod)
        bear(&c, feet: feet, r: r, t: t,
             pose: .init(left: .front(-0.72, 1.32 - nod / r), right: .front(0.72, 1.32 - nod / r)), mood: .focused, headphones: true) { c, rig in
          // Desk in front of the bear, then the paws resting on its edge.
          let floor = h * 0.93
          c.fill(Path(CGRect(x: -20, y: floor, width: w + 40, height: h - floor + 20)), with: .color(Color(hex: 0xE3C29A)))
          for x in [w * 0.1, w * 0.86] {
            c.fill(Path(CGRect(x: x, y: desk, width: w * 0.04, height: floor - desk)), with: .color(P.wood))
          }
          c.fill(Path(CGRect(x: -20, y: desk, width: w + 40, height: r * 0.3)), with: .color(P.woodTop))
          c.fill(Path(CGRect(x: -20, y: desk + r * 0.3, width: w + 40, height: h * 0.09)), with: .color(P.wood))
          // Notebook and mug on the desk.
          let book = CGRect(x: w * 0.5 - r * 0.7, y: desk - r * 0.1, width: r * 1.4, height: r * 0.16)
          c.fill(Path(roundedRect: book, cornerRadius: 2), with: .color(P.paper))
          let mug = CGRect(x: w * 0.78, y: desk - r * 0.62, width: r * 0.48, height: r * 0.6)
          c.fill(Path(roundedRect: mug, cornerRadius: r * 0.08), with: .color(P.coral))
          c.stroke(Path(ellipseIn: CGRect(x: mug.maxX - r * 0.08, y: mug.minY + r * 0.12, width: r * 0.26, height: r * 0.3)),
                   with: .color(P.coral), lineWidth: r * 0.08)
          for i in 0..<2 {
            var steam = Path()
            let x0 = mug.minX + mug.width * (0.32 + CGFloat(i) * 0.36)
            let sway = CGFloat(sin(t * 2 * .pi / 2.2 + Double(i))) * r * 0.08
            steam.move(to: CGPoint(x: x0, y: mug.minY - r * 0.08))
            steam.addCurve(to: CGPoint(x: x0 + sway, y: mug.minY - r * 0.6),
                           control1: CGPoint(x: x0 + r * 0.14, y: mug.minY - r * 0.25),
                           control2: CGPoint(x: x0 - r * 0.14 + sway, y: mug.minY - r * 0.42))
            c.stroke(steam, with: .color(P.wood.opacity(0.35)), style: StrokeStyle(lineWidth: r * 0.05, lineCap: .round))
          }
          rig.frontArms(&c)
        }
      }

    case .climb:
      let peak = CGPoint(x: w * 0.64, y: h * 0.2)
      switch layer {
      case .back:
        c.fill(circle(CGPoint(x: w * 0.84, y: h * 0.12), w * 0.075), with: .color(P.cream))
        let far = mountainPath(peak: CGPoint(x: w * 0.2, y: h * 0.4), left: -w * 0.35, right: w * 0.75, base: ground + 10)
        c.fill(far, with: .color(P.rockFar))
        let near = mountainPath(peak: peak, left: w * 0.05, right: w * 1.3, base: ground + 10)
        c.fill(near, with: .color(P.rock))
        // Snow, clipped to each mountain so it can never stick out past the slopes.
        var farSnow = c
        farSnow.clip(to: far)
        var farCap = Path()
        farCap.move(to: CGPoint(x: 0, y: 0))
        farCap.addLine(to: CGPoint(x: w, y: 0))
        farCap.addLine(to: CGPoint(x: w, y: h * 0.45))
        farCap.addLine(to: CGPoint(x: w * 0.24, y: h * 0.445))
        farCap.addLine(to: CGPoint(x: w * 0.2, y: h * 0.465))
        farCap.addLine(to: CGPoint(x: w * 0.15, y: h * 0.45))
        farCap.addLine(to: CGPoint(x: 0, y: h * 0.47))
        farCap.closeSubpath()
        farSnow.fill(farCap, with: .color(P.cream))
        var snow = c
        snow.clip(to: near)
        var cap = Path()
        cap.move(to: CGPoint(x: peak.x - w * 0.3, y: peak.y - 10))
        cap.addLine(to: CGPoint(x: peak.x + w * 0.3, y: peak.y - 10))
        cap.addLine(to: CGPoint(x: peak.x + w * 0.3, y: peak.y + h * 0.085))
        cap.addLine(to: CGPoint(x: peak.x + w * 0.06, y: peak.y + h * 0.06))
        cap.addLine(to: CGPoint(x: peak.x + w * 0.01, y: peak.y + h * 0.09))
        cap.addLine(to: CGPoint(x: peak.x - w * 0.05, y: peak.y + h * 0.065))
        cap.addLine(to: CGPoint(x: peak.x - w * 0.3, y: peak.y + h * 0.1))
        cap.closeSubpath()
        snow.fill(cap, with: .color(P.cream))
        // The trail up the mountain, with milestone stops in the goal colours.
        let pts = [CGPoint(x: w * 0.42, y: ground), CGPoint(x: w * 0.78, y: h * 0.66), CGPoint(x: w * 0.6, y: h * 0.52),
                   CGPoint(x: w * 0.76, y: h * 0.4), CGPoint(x: w * 0.62, y: h * 0.3), CGPoint(x: peak.x, y: peak.y + 4)]
        var trail = Path()
        trail.move(to: pts[0])
        for i in 1..<pts.count {
          trail.addQuadCurve(to: pts[i], control: CGPoint(x: (pts[i - 1].x + pts[i].x) / 2 + w * 0.05, y: (pts[i - 1].y + pts[i].y) / 2))
        }
        var onRock = c
        onRock.clip(to: near)
        onRock.stroke(trail, with: .color(P.cream.opacity(0.8)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [2, 8]))
        for (i, p) in pts.dropFirst().dropLast().enumerated() {
          c.fill(circle(p, r * 0.17), with: .color(P.cream))
          c.fill(circle(p, r * 0.11), with: .color(colours[i % colours.count]))
        }
      case .mid:
        flag(&c, base: CGPoint(x: peak.x, y: peak.y + 4), height: h * 0.085, cloth: P.gold, pole: P.cream, t: t)
        groundFill(&c, s, y: ground, bump: 0.015, colour: Color(hex: 0x24151B))
      case .front:
        let feet = CGPoint(x: w * 0.25, y: ground + 2)
        let point = CGFloat(sin(t * 2 * .pi / 3)) * 0.05
        bear(&c, feet: feet, r: r, t: t, pose: .init(left: .down, right: .raised(1.45 + point, -0.15 - point)), mood: .alert)
      }

    case .promise:
      switch layer {
      case .back:
        c.fill(circle(CGPoint(x: w * 0.1, y: h * 0.1), w * 0.2), with: .color(P.coral))
        c.fill(circle(CGPoint(x: w * 1.0, y: h * 0.98), w * 0.28), with: .color(P.forest))
        var rng = SeededRandom(11)
        for i in 0..<36 {
          let p = CGPoint(x: w * (0.6 + CGFloat(i % 6) * 0.06), y: h * (0.12 + CGFloat(i / 6) * 0.045))
          c.fill(circle(p, 1.6 + rng.next() * 0.4), with: .color(P.forest.opacity(0.35)))
        }
      case .mid:
        groundFill(&c, s, y: ground, bump: 0, colour: Color(hex: 0xE9D0AE))
      case .front:
        let feet = CGPoint(x: w * 0.5, y: ground + 2)
        bear(&c, feet: feet, r: r, t: t, pose: .init(left: .front(-0.92, 1.22), right: .front(0.92, 1.22)), mood: .warm) { c, rig in
          // The promise, held up in both paws, for the user to sign.
          let centre = rig.p(0, 1.28)
          var t2 = c
          t2.translateBy(x: centre.x, y: centre.y)
          t2.rotate(by: .degrees(-3))
          let sheet = CGRect(x: -r * 1.0, y: -r * 0.62, width: r * 2.0, height: r * 1.24)
          t2.fill(Path(roundedRect: sheet.offsetBy(dx: 3, dy: 4), cornerRadius: 4), with: .color(.black.opacity(0.12)))
          t2.fill(Path(roundedRect: sheet, cornerRadius: 4), with: .color(P.paper))
          for i in 0..<3 {
            var line = Path()
            let y = sheet.minY + sheet.height * (0.2 + CGFloat(i) * 0.15)
            line.move(to: CGPoint(x: sheet.minX + sheet.width * 0.14, y: y))
            line.addLine(to: CGPoint(x: sheet.maxX - sheet.width * (i == 2 ? 0.4 : 0.14), y: y))
            t2.stroke(line, with: .color(P.ink.opacity(0.18)), style: StrokeStyle(lineWidth: r * 0.05, lineCap: .round))
          }
          // The line to sign on, then the person's own signature as they sign.
          let area = CGRect(x: sheet.minX + sheet.width * 0.14, y: sheet.maxY - sheet.height * 0.42, width: sheet.width * 0.54, height: sheet.height * 0.27)
          var rule = Path()
          rule.move(to: CGPoint(x: area.minX, y: area.maxY)); rule.addLine(to: CGPoint(x: area.maxX, y: area.maxY))
          t2.stroke(rule, with: .color(P.ink.opacity(0.25)), lineWidth: max(1, r * 0.02))
          if written > 0 {
            t2.stroke(signature(in: area).trimmedPath(from: 0, to: written), with: .color(P.ink),
                      style: StrokeStyle(lineWidth: r * 0.055, lineCap: .round, lineJoin: .round))
          }
          t2.fill(circle(CGPoint(x: sheet.maxX - sheet.width * 0.16, y: sheet.maxY - sheet.height * 0.22), r * 0.15), with: .color(P.coral))
          rig.frontArms(&c)
        }
      }

    case .liftoff:
      let centre = CGPoint(x: w * 0.5, y: ground - r * 2.0)
      switch layer {
      case .back:
        let n = 20
        for i in stride(from: 0, to: n, by: 2) {
          let a0 = Double(i) / Double(n) * 2 * .pi, a1 = Double(i + 1) / Double(n) * 2 * .pi
          var p = Path()
          p.move(to: centre)
          p.addLine(to: CGPoint(x: centre.x + cos(a0) * h, y: centre.y + sin(a0) * h))
          p.addLine(to: CGPoint(x: centre.x + cos(a1) * h, y: centre.y + sin(a1) * h))
          p.closeSubpath()
          c.fill(p, with: .color(Color(hex: 0xFFDA7A)))
        }
        c.fill(circle(centre, w * 0.34), with: .color(P.cream))
      case .mid:
        confetti(&c, s, keepClear: centre, radius: w * 0.36, t: t)
        groundFill(&c, s, y: ground, bump: 0.012, colour: P.plum)
      case .front:
        let hop = CGFloat(abs(sin(t * .pi / 0.8))) * r * 0.12
        let sway = CGFloat(sin(t * 2 * .pi / 1.6)) * 0.12
        bear(&c, feet: CGPoint(x: w * 0.5, y: ground + 2 - hop), r: r, t: t,
             pose: .init(left: .raised(-1.45 - sway, -0.2), right: .raised(1.45 - sway, -0.2)), mood: .warm, shadowLift: hop)
      }
    }
  }

  // MARK: The bear

  /// Draws the bear standing with its feet at `feet`. `props` runs after the body, with the rig, for things the bear holds.
  private func bear(
    _ c: inout GraphicsContext, feet: CGPoint, r: CGFloat, t: Double, pose: BearRig.Pose, mood: CoachMood,
    eyes: BearEyes = .open, headphones: Bool = false, shadowLift: CGFloat = 0,
    props: ((inout GraphicsContext, BearRig) -> Void)? = nil
  ) {
    let breath = time != Self.stillTime ? CGFloat(sin(t * 2 * .pi / 4)) * 0.012 : 0
    let rig = BearRig(feet: feet, r: r, pose: pose, breath: breath)
    // Ground shadow, smaller while the bear is in the air.
    let k = max(0.6, 1 - shadowLift / (r * 0.4))
    c.fill(Path(ellipseIn: CGRect(x: feet.x - r * 1.15 * k, y: feet.y + shadowLift - r * 0.1, width: r * 2.3 * k, height: r * 0.22)),
           with: .color(.black.opacity(0.18)))
    // A blink about every 4.5 s (never in the still frame).
    let phase = t.truncatingRemainder(dividingBy: 4.5)
    let blink: CGFloat = time != Self.stillTime && phase < 0.16 ? max(0.05, CGFloat(abs(phase - 0.08) / 0.08)) : 1
    rig.draw(&c, mood: mood, eyes: eyes, headphones: headphones, blink: blink)
    props?(&c, rig)
  }

  // MARK: Pieces

  /// The user's own strokes scaled into `area`, or a plain flourish for a typed name.
  private func signature(in area: CGRect) -> Path {
    let drawn = SignatureShape(strokes: strokes).path(in: CGRect(origin: .zero, size: DrawnSignature.box))
    let ink = drawn.boundingRect
    if !strokes.isEmpty, ink.width > 1 || ink.height > 1 {
      let scale = min(area.width / max(1, ink.width), area.height / max(1, ink.height))
      return drawn.applying(CGAffineTransform(translationX: -ink.minX, y: -ink.maxY)
        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        .concatenating(CGAffineTransform(translationX: area.minX, y: area.maxY - area.height * 0.06)))
    }
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: area.minX + area.width * x, y: area.minY + area.height * y) }
    var p = Path()
    p.move(to: at(0.04, 0.8))
    p.addCurve(to: at(0.62, 0.72), control1: at(0.2, -0.3), control2: at(0.34, 1.5))
    p.addCurve(to: at(0.98, 0.5), control1: at(0.8, 0.2), control2: at(0.86, 0.95))
    return p
  }

  private func circle(_ p: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }

  /// The ground: a band from `y` to the bottom, with an optional gentle rise.
  private func groundFill(_ c: inout GraphicsContext, _ s: CGSize, y: CGFloat, bump: CGFloat, colour: Color) {
    var p = Path()
    p.move(to: CGPoint(x: -10, y: s.height + 10))
    p.addLine(to: CGPoint(x: -10, y: y + s.height * bump))
    p.addQuadCurve(to: CGPoint(x: s.width + 10, y: y + s.height * bump * 0.5), control: CGPoint(x: s.width * 0.5, y: y - s.height * bump))
    p.addLine(to: CGPoint(x: s.width + 10, y: s.height + 10))
    p.closeSubpath()
    c.fill(p, with: .color(colour))
  }

  /// A rounded hill standing on the ground line.
  private func mound(_ c: inout GraphicsContext, from x0: CGFloat, to x1: CGFloat, top: CGFloat, base: CGFloat, colour: Color) {
    var p = Path()
    p.move(to: CGPoint(x: x0, y: base))
    p.addCurve(to: CGPoint(x: x1, y: base), control1: CGPoint(x: x0 + (x1 - x0) * 0.2, y: top - (base - top) * 0.32),
               control2: CGPoint(x: x1 - (x1 - x0) * 0.2, y: top - (base - top) * 0.32))
    p.closeSubpath()
    c.fill(p, with: .color(colour))
  }

  private func mountainPath(peak: CGPoint, left: CGFloat, right: CGFloat, base: CGFloat) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: left, y: base))
    p.addLine(to: CGPoint(x: peak.x - (peak.x - left) * 0.35, y: peak.y + (base - peak.y) * 0.42))
    p.addLine(to: peak)
    p.addLine(to: CGPoint(x: peak.x + (right - peak.x) * 0.3, y: peak.y + (base - peak.y) * 0.34))
    p.addLine(to: CGPoint(x: right, y: base))
    p.closeSubpath()
    return p
  }

  private func flag(_ c: inout GraphicsContext, base: CGPoint, height: CGFloat, cloth: Color, pole: Color, t: Double) {
    var stick = Path()
    stick.move(to: base)
    stick.addLine(to: CGPoint(x: base.x, y: base.y - height))
    c.stroke(stick, with: .color(pole), style: StrokeStyle(lineWidth: max(2.5, height * 0.025), lineCap: .round))
    let ripple = CGFloat(sin(t * 2 * .pi / 1.2)) * height * 0.06
    let top = CGPoint(x: base.x, y: base.y - height)
    var f = Path()
    f.move(to: top)
    f.addQuadCurve(to: CGPoint(x: base.x + height * 0.5, y: top.y + height * 0.13 + ripple * 0.5),
                   control: CGPoint(x: base.x + height * 0.25, y: top.y - ripple))
    f.addQuadCurve(to: CGPoint(x: base.x, y: top.y + height * 0.3),
                   control: CGPoint(x: base.x + height * 0.25, y: top.y + height * 0.3 + ripple))
    f.closeSubpath()
    c.fill(f, with: .color(cloth))
  }

  private func flower(_ c: inout GraphicsContext, at p: CGPoint, size: CGFloat, colour: Color) {
    var stem = Path()
    stem.move(to: CGPoint(x: p.x, y: p.y + size * 2))
    stem.addLine(to: p)
    c.stroke(stem, with: .color(Color(hex: 0x6E9B6A)), lineWidth: max(1.5, size * 0.18))
    for i in 0..<5 {
      let a = Double(i) / 5 * 2 * .pi
      c.fill(circle(CGPoint(x: p.x + cos(a) * size * 0.55, y: p.y + sin(a) * size * 0.55), size * 0.45), with: .color(colour))
    }
    c.fill(circle(p, size * 0.32), with: .color(P.cream))
  }

  private func card(_ c: inout GraphicsContext, _ rect: CGRect, angle: Double, colour: Color, mark: String) {
    var t = c
    t.translateBy(x: rect.midX, y: rect.midY)
    t.rotate(by: .degrees(angle))
    let local = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
    t.fill(Path(roundedRect: local.offsetBy(dx: 3, dy: 5), cornerRadius: 12), with: .color(.black.opacity(0.08)))
    t.fill(Path(roundedRect: local, cornerRadius: 12), with: .color(colour))
    t.draw(Text(mark).font(.system(size: rect.height * 0.6, weight: .black, design: .rounded)).foregroundColor(P.pine), at: .zero)
  }

  private func clock(_ c: inout GraphicsContext, center: CGPoint, r: CGFloat) {
    c.fill(circle(center, r), with: .color(P.gold))
    c.fill(circle(center, r * 0.8), with: .color(P.paper))
    for i in stride(from: 0, to: 12, by: 3) {
      let a = Double(i) / 12 * 2 * .pi
      c.fill(circle(CGPoint(x: center.x + cos(a) * r * 0.62, y: center.y + sin(a) * r * 0.62), r * 0.05), with: .color(P.wood))
    }
    var hands = Path()
    hands.move(to: center)
    hands.addLine(to: CGPoint(x: center.x, y: center.y - r * 0.5))
    hands.move(to: center)
    hands.addLine(to: CGPoint(x: center.x + r * 0.34, y: center.y + r * 0.1))
    c.stroke(hands, with: .color(P.wood), style: StrokeStyle(lineWidth: r * 0.08, lineCap: .round))
  }

  /// Confetti in the goal colours, kept off the bear's disc, drifting slowly downward.
  private func confetti(_ c: inout GraphicsContext, _ s: CGSize, keepClear: CGPoint, radius: CGFloat, t: Double) {
    var rng = SeededRandom(5)
    let palette = colours + [P.coral, P.plum, P.cream]
    var placed = 0
    var i = 0
    while placed < 36 && i < 400 {
      i += 1
      let speed = 0.25 + rng.next() * 0.5
      let x = rng.next() * s.width
      let y0 = rng.next() * s.height * 0.8
      let spin = Double(rng.next()) * 180
      let colour = palette[i % palette.count]
      let y = (y0 + CGFloat(t) * speed * 18).truncatingRemainder(dividingBy: s.height * 0.8)
      let p = CGPoint(x: x, y: y)
      if hypot(p.x - keepClear.x, p.y - keepClear.y) < radius { continue }
      placed += 1
      var l = c
      l.translateBy(x: p.x, y: p.y)
      l.rotate(by: .degrees(spin + t * 40 * Double(speed)))
      if i % 3 == 0 {
        l.fill(circle(.zero, 4), with: .color(colour))
      } else {
        l.fill(Path(roundedRect: CGRect(x: -7, y: -2.5, width: 14, height: 5), cornerRadius: 1.5), with: .color(colour))
      }
    }
  }

  /// Very light film grain on the background layer.
  static func grain(_ c: inout GraphicsContext, _ s: CGSize, seed: UInt64) {
    var rng = SeededRandom(seed)
    let n = Int(s.width * s.height / 140)
    for i in 0..<n {
      let p = CGRect(x: rng.next() * s.width, y: rng.next() * s.height, width: 1, height: 1)
      c.fill(Path(p), with: .color((i % 2 == 0 ? Color.white : Color.black).opacity(0.03 + Double(rng.next()) * 0.03)))
    }
  }
}

/// The bear's body, in units of its head radius `r`, with the origin at the centre of the head.
/// Head, ears, torso, feet and arms are united into ONE path before filling, so no part can float or show a gap.
/// Proportions: about 1.6 heads tall (ear tops at −1.11, soles at +2.28).
struct BearRig {
  enum Arm {
    /// Hanging at the side.
    case down
    /// Lifted, with the paw at (x, y); the palm shows.
    case raised(CGFloat, CGFloat)
    /// Reaching forward to hold something at (x, y); drawn again over the held prop with `frontArms`.
    case front(CGFloat, CGFloat)
  }
  struct Pose {
    var left: Arm
    var right: Arm
  }

  static let feetDrop: CGFloat = 2.28

  let feet: CGPoint
  let r: CGFloat
  let pose: Pose
  var breath: CGFloat = 0

  var head: CGPoint { p(0, 0) }

  /// A point in head units. Breathing stretches the body upward from the soles; the head rides on top.
  func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: feet.x + x * r, y: feet.y - (Self.feetDrop - y) * r * (1 + breath))
  }

  private func ellipse(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
    let c = p(x, y)
    return Path(ellipseIn: CGRect(x: c.x - rx * r, y: c.y - ry * r, width: 2 * rx * r, height: 2 * ry * r))
  }

  // One round trunk tucked behind the head. Its outline curves inward before the feet.
  var torso: Path { ellipse(0, 1.38, 0.79, 0.75) }

  private func shoulder(_ side: CGFloat) -> CGPoint { p(0.49 * side, 0.94) }

  private func hand(_ arm: Arm, _ side: CGFloat) -> (CGFloat, CGFloat) {
    switch arm {
    case .down: (0.89 * side, 1.43)
    case .raised(let x, let y), .front(let x, let y): (x, y)
    }
  }

  /// One arm as a filled shape: a thick rounded stroke from inside the shoulder to the paw.
  private func limb(_ arm: Arm, _ side: CGFloat, from start: CGPoint? = nil) -> Path {
    let (hx, hy) = hand(arm, side)
    let a = start ?? shoulder(side)
    let b = p(hx, hy)
    var l = Path()
    l.move(to: a)
    // A slight outward bend at the elbow keeps the arm from looking like a stick.
    let mid = CGPoint(x: (a.x + b.x) / 2 + side * r * 0.12, y: (a.y + b.y) / 2)
    l.addQuadCurve(to: b, control: mid)
    return l.strokedPath(StrokeStyle(lineWidth: r * 0.44, lineCap: .round, lineJoin: .round))
  }

  var silhouette: Path {
    var s = ellipse(0, 0, 1.07, 1)
    for side: CGFloat in [-1, 1] {
      s = s.union(ellipse(0.55 * side, -0.78, 0.33, 0.33))
      s = s.union(ellipse(0.36 * side, 2.025, 0.30, 0.255))
    }
    s = s.union(torso)
    s = s.union(limb(pose.left, -1))
    s = s.union(limb(pose.right, 1))
    return s
  }

  func draw(_ c: inout GraphicsContext, mood: CoachMood, eyes: BearEyes, headphones: Bool, blink: CGFloat = 1) {
    let sil = silhouette
    c.fill(sil, with: .color(BearMark.body))
    // Belly patch, kept inside the torso.
    var belly = c
    belly.clip(to: torso)
    belly.fill(ellipse(0, 1.51, 0.405, 0.39), with: .color(BearMark.inner))
    // Palms on raised paws.
    for (arm, side) in [(pose.left, CGFloat(-1)), (pose.right, CGFloat(1))] {
      if case .raised(let x, let y) = arm {
        c.fill(ellipse(x - side * 0.02, y + 0.02, 0.12, 0.12), with: .color(BearMark.inner))
      }
    }
    // Face and ears from the logo, so the head matches the app icon exactly.
    let size = r * (headphones ? 2.42 : 2.2)
    var h = c
    h.translateBy(x: head.x - size / 2, y: head.y - size / 2 - 0.055 * r)
    BearMark.draw(in: &h, size: CGSize(width: size, height: size), mood: mood, headphones: headphones, tile: false, onAccent: false,
                  eyeOpenness: eyes.openness * blink)
  }

  /// Arms that hold something: drawn again after the prop, starting inside the torso so they stay attached.
  func frontArms(_ c: inout GraphicsContext) {
    for (arm, side) in [(pose.left, CGFloat(-1)), (pose.right, CGFloat(1))] {
      guard case .front = arm else { continue }
      let shape = limb(arm, side, from: p(0.5 * side, 1.05))
      c.fill(shape, with: .color(BearMark.body))
    }
  }
}

/// A tiny deterministic generator (SplitMix64) for grain and confetti.
struct SeededRandom {
  private var state: UInt64
  init(_ seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
  mutating func next() -> CGFloat {
    state &+= 0x9E3779B97F4A7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
    z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
    z ^= z >> 31
    return CGFloat(z >> 11) / CGFloat(1 << 53)
  }
}
