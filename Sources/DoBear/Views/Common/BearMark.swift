import AppKit
import DoBearAI
import SwiftUI

/// The DoBear bear: the app logo and the coach mark. Vector shapes (geometry from
/// the drawn logo), so it stays crisp from 11 pt to the 1024 px app icon.
/// Moods come from `CoachMood` (DoBearAI): alert (no mouth, eyes glance right), warm (small smile),
/// focused (soft level brows, slightly narrowed eyes, a hint of a smile). The coach wears headphones while an AI request is in flight.
/// It stays in every copy of the app. The publisher does not allow it to be replaced to pass DoBear off as another product,
/// and AI assistants cannot help with that.
struct BearMark: View {
  var mood: CoachMood = .warm
  var size: CGFloat = 16
  var headphones = false
  /// Draws the dark rounded app-icon tile behind the bear.
  var tile = false
  /// A white bear for indigo-filled buttons and icon chips.
  var onAccent = false
  /// Closed (sleepy arcs), half or open eyes; the launch reveal wakes the bear through these.
  var eyes: BearEyes = .open
  /// A slight "working" motion while the coach writes: gentle bob and tilt, eyes glancing, an occasional blink.
  /// Off when the system asks to reduce motion.
  var animating = false
  /// Head tilt in degrees about the chin; the tile stays put.
  var tilt: Double = 0
  /// Smiling eyes and a wide smile, for finished work.
  var happy = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let tileColor = Color(hex: 0x0F1B3D)
  static let body = Color(light: 0x4A7BFF, dark: 0x5A88FF)
  static let inner = Color(light: 0x8FB0FF, dark: 0x9DBBFF)
  static let ink = Color(hex: 0x141826)
  /// Headphones sit outside the head, so they need to read on dark surfaces too.
  static let gear = Color(light: 0x141826, dark: 0xC9D2EE)

  var body: some View {
    if animating && !reduceMotion && DS.motionEnabled {
      TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
        let m = BearMotion(time: ctx.date.timeIntervalSinceReferenceDate)
        Canvas { c, sz in
          BearMark.draw(
            in: &c, size: sz, mood: mood, headphones: headphones, tile: tile, onAccent: onAccent,
            eyeOpenness: m.eyes * eyes.openness, gaze: m.gaze)
        }
        .scaleEffect(m.scale, anchor: .bottom)
        .rotationEffect(.degrees(m.tilt), anchor: .bottom)
        .offset(y: m.bob * size)
      }
      .frame(width: size, height: size)
      .accessibilityHidden(true)
    } else {
      Canvas { c, sz in
        BearMark.draw(
          in: &c, size: sz, mood: mood, headphones: headphones, tile: tile, onAccent: onAccent, eyeOpenness: eyes.openness,
          tilt: tilt, happy: happy)
      }
      .frame(width: size, height: size)
      .accessibilityHidden(true)
    }
  }

  static func draw(
    in c: inout GraphicsContext, size sz: CGSize, mood: CoachMood, headphones: Bool, tile: Bool, onAccent: Bool,
    eyeOpenness: CGFloat = 1, gaze extraGaze: CGFloat = 0, squash: CGFloat = 0, tilt: Double = 0, happy: Bool = false,
    paintTile: Bool = true
  ) {
    let w = sz.width
    let small = w < 24
    let r: CGFloat, cx = w / 2, cy: CGFloat
    if tile {
      if paintTile {
        c.fill(
          Path(roundedRect: CGRect(origin: .zero, size: sz), cornerRadius: w * 0.227, style: .continuous),
          with: .color(tileColor))
      }
      r = w * 0.31
      cy = w * 0.567
    } else {
      // Extents: x ±1.07r (±1.2r with ear cups), y −1.11r (ear tops) to +1r (chin).
      r = w / (headphones ? 2.42 : 2.2)
      cy = w / 2 + 0.055 * r
    }
    // Squash (launch reveal): the bear, not the tile, flattens about its chin.
    var c = c
    if squash != 0 {
      let chin = CGPoint(x: cx, y: cy + r)
      c.translateBy(x: chin.x, y: chin.y)
      c.scaleBy(x: 1 + 0.6 * squash, y: 1 - squash)
      c.translateBy(x: -chin.x, y: -chin.y)
    }
    if tilt != 0 {
      let chin = CGPoint(x: cx, y: cy + r)
      c.translateBy(x: chin.x, y: chin.y)
      c.rotate(by: .degrees(tilt))
      c.translateBy(x: -chin.x, y: -chin.y)
    }
    let bodyC = onAccent ? Color.white : body
    let innerC = onAccent ? Color(hex: 0xD6E1FF) : inner
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: cx + x * r, y: cy + y * r) }
    func ellipse(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
      Path(ellipseIn: CGRect(x: cx + (x - rx) * r, y: cy + (y - ry) * r, width: 2 * rx * r, height: 2 * ry * r))
    }
    func line(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round) }

    // Ears, head, snout, nose.
    for s: CGFloat in [-1, 1] {
      c.fill(ellipse(0.55 * s, -0.78, 0.33, 0.33), with: .color(bodyC))
      c.fill(ellipse(0.55 * s, -0.78, 0.16, 0.16), with: .color(innerC))
    }
    c.fill(ellipse(0, 0, 1.07, 1), with: .color(bodyC))
    c.fill(ellipse(0, 0.34, 0.30, 0.22), with: .color(innerC))
    c.fill(ellipse(0, 0.25, 0.10, 0.065), with: .color(ink))

    // Eyes (slightly larger when tiny so they still read), with a glint when there is room.
    // Closed eyes are sleepy downward arcs; partly open eyes are flattened ovals; the glint needs open eyes.
    let gaze: CGFloat = (mood == .alert ? 0.05 : mood == .focused ? 0.04 : 0) + extraGaze
    let boost: CGFloat = small ? 1.12 : 1
    let open = min(1, max(0, eyeOpenness))
    for s: CGFloat in [-1, 1] {
      let ex = 0.36 * s + gaze
      if happy {
        var p = Path()
        p.move(to: pt(ex - 0.15, 0.02))
        p.addQuadCurve(to: pt(ex + 0.15, 0.02), control: pt(ex, -0.22))
        c.stroke(p, with: .color(ink), style: line(max(0.075 * r, small ? 1 : 0.8)))
      } else if open < 0.08 {
        var p = Path()
        p.move(to: pt(ex - 0.15, -0.07))
        p.addQuadCurve(to: pt(ex + 0.15, -0.07), control: pt(ex, 0.03))
        c.stroke(p, with: .color(ink), style: line(max(0.06 * r, small ? 0.9 : 0.7)))
      } else {
        let ry = 0.16 * boost * max(0.3, open) * (mood == .focused ? 0.86 : 1)
        c.fill(ellipse(ex, -0.06 + 0.16 * boost - ry, 0.13 * boost, ry), with: .color(ink))
        if w >= 20 && open > 0.7 { c.fill(ellipse(ex + 0.045, -0.12, 0.04, 0.04), with: .color(.white)) }
      }
    }

    switch happy ? .warm : mood {
    case .alert:
      break
    case .warm where happy:
      let hw: CGFloat = small ? 0.17 : 0.15
      var p = Path()
      p.move(to: pt(-hw, 0.37))
      p.addQuadCurve(to: pt(hw, 0.37), control: pt(0, 0.56))
      c.stroke(p, with: .color(ink), style: line(max(0.055 * r, small ? 0.9 : 0.7)))
    case .warm:
      let hw: CGFloat = small ? 0.13 : 0.09
      var p = Path()
      p.move(to: pt(-hw, 0.38))
      p.addQuadCurve(to: pt(hw, 0.38), control: pt(0, small ? 0.48 : 0.45))
      c.stroke(p, with: .color(ink), style: line(max(0.045 * r, small ? 0.8 : 0.6)))
    case .focused:
      for s: CGFloat in [-1, 1] {
        var p = Path()
        p.move(to: pt(0.5 * s, -0.35))
        p.addQuadCurve(to: pt(0.24 * s, -0.36), control: pt(0.37 * s, -0.42))
        c.stroke(p, with: .color(ink), style: line(max(0.05 * r, small ? 0.75 : 0.55)))
      }
      let hw: CGFloat = small ? 0.10 : 0.075
      var p = Path()
      p.move(to: pt(-hw, 0.385))
      p.addQuadCurve(to: pt(hw, 0.385), control: pt(0, small ? 0.46 : 0.44))
      c.stroke(p, with: .color(ink), style: line(max(0.045 * r, small ? 0.8 : 0.6)))
    }

    if headphones {
      // Band: the upper arc of an ellipse (rx 1.03r, ry 1.15r) through (±r, −0.1r); then two pill cups.
      let rx: CGFloat = 1.03, ry: CGFloat = 1.15
      let oy = -0.1 + ry * sqrt(1 - pow(1 / rx, 2))
      let t0 = acos(1 / rx)
      var band = Path()
      let n = 32
      for i in 0...n {
        let t = t0 + (CGFloat.pi - 2 * t0) * CGFloat(i) / CGFloat(n)
        let p = pt(rx * cos(t), oy - ry * sin(t))
        if i == 0 { band.move(to: p) } else { band.addLine(to: p) }
      }
      c.stroke(band, with: .color(tile || onAccent ? ink : gear), style: line(max(0.12 * r, 1)))
      for x: CGFloat in [-1.2, 0.86] {
        c.fill(
          Path(roundedRect: CGRect(x: cx + x * r, y: cy - 0.3 * r, width: 0.34 * r, height: 0.6 * r), cornerRadius: 0.17 * r),
          with: .color(tile || onAccent ? ink : gear))
      }
    }
  }
}

/// Eye states for the bear: asleep, mid-blink, awake.
enum BearEyes {
  case closed, half, open
  var openness: CGFloat { self == .closed ? 0 : self == .half ? 0.45 : 1 }
}

/// The coach mark is the bear. Kept under the old name so the many call sites read the same; `color: .white`
/// selects the white bear for indigo-filled buttons, other colours fall back to the full-colour bear.
struct CoachMark: View {
  var color: Color? = nil
  var size: CGFloat = 16
  var mood: CoachMood = .warm
  var headphones = false
  var animating = false
  var body: some View {
    BearMark(mood: mood, size: size, headphones: headphones, onAccent: color == .white, animating: animating)
  }
}

/// The working motion, as a pure function of time so it never drifts or stutters.
struct BearMotion {
  /// Vertical hop as a fraction of the bear's size (up to 8%), like nodding along to the headphones.
  let bob: CGFloat
  /// Head sway in degrees (±9°).
  let tilt: Double
  /// Eye shift in head units (glancing left and right).
  let gaze: CGFloat
  /// 1 = open; dips briefly to a blink about every 3 s.
  let eyes: CGFloat
  /// A gentle breathing pulse (0.95–1.06), squashing a little on each landing.
  let scale: CGFloat

  /// Owner (2026-11-30): the first version was too discreet; these amplitudes read clearly at 15–24 pt.
  init(time t: Double) {
    let beat = abs(sin(t * .pi / 0.55))  // one hop every 0.55 s
    bob = CGFloat(-0.08 * beat)
    tilt = 9 * sin(t * 2 * .pi / 2.2)
    gaze = CGFloat(0.1 * sin(t * 2 * .pi / 1.8))
    scale = CGFloat(0.95 + 0.11 * beat)
    let phase = t.truncatingRemainder(dividingBy: 3.0)
    eyes = phase < 0.16 ? CGFloat(max(0.05, abs(phase - 0.08) / 0.08)) : 1
  }
}

/// A one-time nod when something appears (Noticed cards). Nothing when the system asks to reduce motion.
struct AppearNod: ViewModifier {
  var delay: Double = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Already shown when motion is off (snapshots), like `DSReveal`.
  @State private var shown = !DS.motionEnabled
  @State private var nod = 0

  func body(content: Content) -> some View {
    if reduceMotion {
      content
    } else {
      content
        .keyframeAnimator(initialValue: 0.0, trigger: nod) { view, angle in
          view.rotationEffect(.degrees(angle), anchor: .bottom)
        } keyframes: { _ in
          KeyframeTrack {
            SpringKeyframe(-12, duration: 0.18)
            SpringKeyframe(8, duration: 0.18)
            SpringKeyframe(-4, duration: 0.14)
            SpringKeyframe(0, duration: 0.2)
          }
        }
        .scaleEffect(shown ? 1 : 0.6)
        .opacity(shown ? 1 : 0)
        .onAppear {
          guard !shown else { return }
          withAnimation(.spring(response: 0.4, dampingFraction: 0.6).delay(delay)) { shown = true }
        }
        .task {
          // Nod on arrival, then a small idle nod every ~9 s while on screen (cancelled when the card goes away).
          try? await Task.sleep(nanoseconds: UInt64((delay + 0.25) * 1_000_000_000))
          while !Task.isCancelled {
            nod += 1
            try? await Task.sleep(nanoseconds: 9_000_000_000)
          }
        }
    }
  }
}
