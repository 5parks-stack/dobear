import CoreGraphics
import Foundation

/// Everything about how the bear stands at one moment. Every value is a number, so poses blend into each other.
/// Lengths are in head units (`r`), measured from the centre of the head.
struct DeskPose: Equatable {
  var turn: CGFloat = 0          // face direction, -1 left … 1 right
  var lean: CGFloat = 0          // degrees, about the feet
  var headTilt: CGFloat = 0
  var lift: CGFloat = 0          // body up
  var squash: CGFloat = 0
  var sit: CGFloat = 0           // 0 standing, 1 on the floor
  var footL = CGPoint(x: -0.36, y: 0), footR = CGPoint(x: 0.36, y: 0)   // y up
  var handL = CGPoint(x: -0.89, y: 1.43), handR = CGPoint(x: 0.89, y: 1.43)
  var eyes: CGFloat = 1
  var smile: CGFloat = 0         // below 0 is a frown
  var cross: CGFloat = 0         // angry brows
  var fold: CGFloat = 0          // arms in front of the body, elbows out
  var headphones: CGFloat = 0
  var laptop: CGFloat = 0

  mutating func blend(to p: DeskPose, _ k: CGFloat) {
    func m(_ a: inout CGFloat, _ b: CGFloat) { a += (b - a) * k }
    m(&turn, p.turn); m(&lean, p.lean); m(&headTilt, p.headTilt); m(&lift, p.lift); m(&squash, p.squash); m(&sit, p.sit)
    m(&footL.x, p.footL.x); m(&footL.y, p.footL.y); m(&footR.x, p.footR.x); m(&footR.y, p.footR.y)
    m(&handL.x, p.handL.x); m(&handL.y, p.handL.y); m(&handR.x, p.handR.x); m(&handR.y, p.handR.y)
    m(&eyes, p.eyes); m(&smile, p.smile); m(&headphones, p.headphones); m(&laptop, p.laptop)
    m(&cross, p.cross); m(&fold, p.fold)
  }
}

enum DeskAct: Equatable { case stand, work, nap, wave, cheer, putDown, stretch, angry(Int) }
enum DeskEvent: Equatable { case openFile, left }

enum DeskStep {
  case walk(CGFloat, speed: CGFloat)
  case stop                      // slows down first, when something interrupts a walk
  case act(DeskAct, Double)          // `.infinity` stays until something else happens
  case takeFile, dropFile
  case tell(DeskEvent)
}

/// The bear's little world: a floor `width` wide, `x` along it and `y` above it, in points.
struct DeskSim {
  var width: CGFloat
  var r: CGFloat = 26
  var x: CGFloat = -80, y: CGFloat = 0, vx: CGFloat = 0, vy: CGFloat = 0
  /// Walking speed now, easing up and down. `hand` is where the pointer holds the bear.
  var pace: CGFloat = 0, hand = CGPoint.zero
  var visible = false
  var pose = DeskPose()
  private var mid = DeskPose()
  var hasFile = false
  var held = false
  var clock = 0.0
  var steps: [DeskStep] = []
  var stepTime = 0.0
  var act = DeskAct.stand
  var actTime = 0.0
  var facing: CGFloat = 1
  var stride = 0.0
  var events: [DeskEvent] = []
  var working = false
  var session = 0.0
  private var restAt = 60.0
  /// Sitting at the laptop, so an act keeps the seat.
  private(set) var seated = false
  private var tries = 0, lastTry = 0.0
  /// No walking about: the bear appears where it is needed.
  var still = false
  private var nextBlink = 2.0
  /// A blink or a dip finishes before the bear goes still again.
  private var busyUntil = 0.0

  init(width: CGFloat) { self.width = width }

  var spot: CGFloat { width * 0.72 }
  var airborne: Bool { y > 0.5 || vy != 0 }
  /// Sat down long enough for the timer to drop in: the bear has all but stopped moving by then.
  static let seatedBeforeTimer = 0.5
  var readyForTimer: Bool { act == .work && actTime > Self.seatedBeforeTimer }
  var settled: Bool { !held && !airborne && (act == .work || act == .nap) }
  /// Sat still: nothing needs drawing until the next blink, a click or a new scene.
  var resting: Bool { settled && actTime > restAt + 3 && !blinking && clock > busyUntil }
  var blinking: Bool { clock > nextBlink - 0.05 && clock < nextBlink + 0.6 }
  /// Swaying and typing fade out as the bear comes to rest.
  private var liveliness: CGFloat {
    let f = max(0, min(1, (actTime - restAt) / 2.5))
    return CGFloat(1 - f * f * (3 - 2 * f))
  }

  // MARK: Scenes

  mutating func startFocus(withFile: Bool) {
    if !visible { visible = true; x = width + 3 * r; y = 0; facing = -1 }
    working = true
    session = 0; tries = 0; lastTry = 0
    play([withFile ? .takeFile : .dropFile, .walk(spot, speed: max(92, abs(spot - x) / 4))]
      + (withFile ? [.act(.putDown, 0.7), .tell(.openFile), .dropFile] : [])
      + [.act(.wave, 1.0), .act(.work, .infinity)])
  }
  /// Something blocked was opened. Each try in a row is worse; a calm minute and a half is forgiven.
  mutating func blocked() {
    guard visible, working, !held, !airborne else { return }
    if session - lastTry > 90 { tries = 0 }
    lastTry = session
    tries = min(3, tries + 1)
    if case .stop? = steps.first { steps.removeFirst() }
    if case .act(.angry, _)? = steps.first { steps.removeFirst() }
    steps.insert(.act(.angry(tries), [2.0, 2.6, 3.2][tries - 1]), at: 0)
    if pace > 0 { steps.insert(.stop, at: 0) }
    stepTime = 0
  }
  mutating func resume() {
    guard visible, !working else { return }
    working = true
    play((x > width - r ? [.walk(spot, speed: 92)] : []) + [.act(.work, .infinity)])
  }
  mutating func breakTime() {
    guard visible else { return }
    working = false
    // Paused on the way in: its files are open by now, so there is nothing left to carry.
    hasFile = false
    play([.act(.stretch, 1.6), .act(.nap, .infinity)])
  }
  mutating func finish() {
    guard visible else { return }
    working = false
    play([.act(.cheer, 3.2), .act(.wave, 1.4), .walk(width + 4 * r, speed: 100), .tell(.left)])
  }
  /// Stopped early: a wave and away, no cheering.
  mutating func leave() {
    guard visible else { return }
    working = false
    play([.act(.wave, 1.0), .walk(width + 4 * r, speed: 110), .tell(.left)])
  }
  mutating func poke() {
    guard visible, !held, act == .work else { return }
    steps.insert(.act(.wave, 1.2), at: 0)
    stepTime = 0
  }
  mutating func pickUp() { held = true; vy = 0; vx = 0; pace = 0; hand = CGPoint(x: x, y: y) }
  mutating func letGo(vx: CGFloat, vy: CGFloat) {
    held = false
    self.vx = max(-900, min(900, vx)); self.vy = max(-900, min(700, vy)) - 1
  }
  mutating func play(_ s: [DeskStep]) { steps = s; stepTime = 0 }
  mutating func wakeToBlink() { nextBlink = clock; busyUntil = clock + 0.7 }
  /// The timer dropped in: a small dip, and a blink to keep it moving until it is over.
  mutating func gulp() {
    guard visible, !still, !held, !airborne else { return }
    pose.squash = 0.14; mid.squash = 0.14
    wakeToBlink()
  }

  // MARK: Time

  mutating func step(_ dt: Double) {
    guard visible else { return }
    clock += dt
    if working { session += dt }
    var target = DeskPose()
    if held || airborne { seated = false }
    if held {
      act = .stand
      let k = CGFloat(1 - exp(-dt * 32)), before = x
      // Ease towards the landing bounds so release never snaps the bear back on screen.
      let heldX = min(max(hand.x, 1.25 * r), width - 1.25 * r)
      x += (heldX - x) * k; y += (hand.y - y) * k
      vx += ((x - before) / CGFloat(max(dt, 0.001)) - vx) * CGFloat(1 - exp(-dt * 12))
      target = dangling()
    } else if airborne {
      let g: CGFloat = 1900
      vy -= g * dt; y += vy * dt; x += vx * dt
      let edge = r * 1.2
      if x < edge && vx < 0 || x > width - edge && vx > 0 { vx *= -0.5; x = min(width - edge, max(edge, x)) }
      if y <= 0 {
        y = 0
        pose.squash = min(0.32, abs(vy) / 2600); mid.squash = pose.squash
        vy = vy < -500 ? -vy * 0.28 : 0
        vx *= 0.4
        if vy == 0 { vx = 0; x = min(max(x, 1.25 * r), width - 1.25 * r) }
      }
      target = falling()
    } else {
      target = run(dt)
    }
    blink(&target)
    // Two easings in a row, so a new pose starts gently as well as ending gently. Sitting down takes its time.
    let slow = settled && actTime < 1
    let k = CGFloat(1 - exp(-dt * (slow ? 9 : 24)))
    mid.blend(to: target, k)
    pose.blend(to: mid, k)
  }

  private mutating func next() { if !steps.isEmpty { steps.removeFirst() }; stepTime = 0 }

  private mutating func run(_ dt: Double) -> DeskPose {
    stepTime += dt
    guard let now = steps.first else { return posed(act, dt) }
    switch now {
    case .walk(let to, let speed):
      act = .stand; seated = false
      let gap = to - x
      let size = r / 26, pull = 330 * size
      facing = gap > 0 ? 1 : -1
      // Speed up from a stand, and slow down in time to stop on the spot.
      let cruise = speed * size
      let wanted = min(cruise, sqrt(2 * pull * abs(gap)), abs(gap) * 8 + 4)
      pace += max(-pull * 1.6 * dt, min(pull * dt, wanted - pace))
      let go = max(0, pace) * dt
      if still || abs(gap) <= max(go, 0.1) {
        x = to
        pace = 0
        next()
        return DeskPose()
      }
      x += facing * go
      stride += Double(go / r) * 2.7
      return walking()
    case .stop:
      pace = max(0, pace - 420 * r / 26 * dt)
      if pace == 0 { next(); return DeskPose() }
      x += facing * pace * dt
      stride += Double(pace * dt / r) * 2.7
      return walking()
    case .act(let a, let length):
      if act != a { act = a; actTime = 0; restAt = still ? 0 : a == .nap ? 20 : max(8, 57 - session) }
      switch a {
      case .work, .nap: seated = true
      case .angry, .wave: break
      default: seated = false
      }
      actTime += dt
      if stepTime >= length { next() }
      return posed(a, 0)
    case .takeFile: hasFile = true; next()
    case .dropFile: hasFile = false; next()
    case .tell(let e):
      events.append(e)
      if e == .left { visible = false; steps = []; act = .stand; pose = DeskPose() } else { next() }
    }
    return pose
  }

  // MARK: Poses

  private mutating func blink(_ p: inout DeskPose) {
    guard p.eyes > 0.5 else { return }
    if clock > nextBlink + 0.14 { nextBlink = clock + 2.4 + 2.2 * abs(sin(clock * 7.3)) }
    if clock > nextBlink { p.eyes = 0; pose.eyes = min(pose.eyes, 0.25) }
  }

  private func walking() -> DeskPose {
    var p = DeskPose()
    // Small steps while slow, so the feet end up together.
    let amount = min(1, pace / (60 * r / 26))
    let s = CGFloat(sin(stride)) * amount, c = CGFloat(cos(stride)) * amount
    func up(_ v: CGFloat) -> CGFloat { v > 0 ? v * v : 0 }
    p.turn = facing
    p.footL = CGPoint(x: -0.34 + 0.30 * s * facing, y: up(c) * 0.30)
    p.footR = CGPoint(x: 0.34 - 0.30 * s * facing, y: up(-c) * 0.30)
    p.lift = 0.08 * c * c
    p.lean = 3.5 * s + facing * 3 * amount
    p.headTilt = -2.5 * s
    p.handL = CGPoint(x: -0.86 + 0.18 * s * facing, y: 1.40 - 0.10 * s * s)
    p.handR = CGPoint(x: 0.86 + 0.18 * s * facing, y: 1.40 - 0.10 * s * s)
    if hasFile {
      p.handL = CGPoint(x: -0.42, y: 1.32); p.handR = CGPoint(x: 0.42, y: 1.32)
      p.smile = 0.6
    }
    return p
  }

  private func dangling() -> DeskPose {
    var p = DeskPose()
    let s = CGFloat(sin(clock * 9))
    p.handL = CGPoint(x: -1.05, y: -0.55 + 0.08 * s); p.handR = CGPoint(x: 1.05, y: -0.55 - 0.08 * s)
    p.footL = CGPoint(x: -0.34 + 0.12 * s, y: -0.12 + 0.08 * s); p.footR = CGPoint(x: 0.34 + 0.12 * s, y: -0.12 - 0.08 * s)
    p.lean = max(-24, min(24, vx / 28)) + 3 * CGFloat(sin(clock * 4))
    return p
  }

  private func falling() -> DeskPose {
    var p = DeskPose()
    p.handL = CGPoint(x: -1.2, y: 0.0); p.handR = CGPoint(x: 1.2, y: 0.0)
    p.footL = CGPoint(x: -0.5, y: 0.1); p.footR = CGPoint(x: 0.5, y: 0.1)
    p.lean = max(-14, min(14, vx / 40))
    return p
  }

  private func posed(_ a: DeskAct, _ dt: Double) -> DeskPose {
    var p = DeskPose()
    let t = actTime
    switch a {
    case .stand:
      p.lift = 0.012 * CGFloat(sin(clock * 2))
      if hasFile { p.handL = CGPoint(x: -0.42, y: 1.32); p.handR = CGPoint(x: 0.42, y: 1.32) }
    case .work:
      p.sit = 1; p.headphones = 1; p.laptop = 1; p.eyes = 0.86; p.smile = 0.35
      let live = liveliness
      p.headTilt = 3.2 * live * CGFloat(sin(clock * 2.1))
      p.lift = 0.014 * live * CGFloat(sin(clock * 4.2))
      let tap = CGFloat(sin(clock * 6)) * 0.03 * live
      p.handL = CGPoint(x: -0.36, y: 1.42 + tap); p.handR = CGPoint(x: 0.36, y: 1.42 - tap)
    case .nap:
      p.sit = 1; p.eyes = 0
      let breath = liveliness * CGFloat(sin(clock * 1.5))
      p.headTilt = 11 + 1.5 * breath
      p.lift = 0.022 * breath
      p.handL = CGPoint(x: -0.42, y: 1.62); p.handR = CGPoint(x: 0.42, y: 1.62)
    case .wave:
      if seated { p = desk() }
      p.smile = 1
      p.handR = CGPoint(x: 1.18 + 0.14 * CGFloat(sin(clock * 11)), y: -0.12)
      p.headTilt = -5
    case .cheer:
      let hop = abs(CGFloat(sin(t * 6.5)))
      p.smile = 1; p.eyes = 1
      p.lift = 0.62 * hop
      p.footL = CGPoint(x: -0.36, y: 0.6 * hop); p.footR = CGPoint(x: 0.36, y: 0.6 * hop)
      p.handL = CGPoint(x: -1.12, y: -0.45 - 0.15 * hop); p.handR = CGPoint(x: 1.12, y: -0.45 - 0.15 * hop)
      p.squash = hop < 0.2 ? 0.10 : 0
    case .angry(let level):
      // Up from the screen, arms folded, straight at you.
      if seated { p = desk() }
      p.cross = level == 1 ? 0.75 : 1
      p.smile = level == 3 ? -0.55 : -1
      p.eyes = level == 3 ? 0.62 : 0.95
      if !hasFile { p.fold = 1; p.handL = CGPoint(x: 0.36, y: 1.20); p.handR = CGPoint(x: -0.36, y: 1.30) }
      let fade = CGFloat(min(1, max(0, t - 0.25) * 4) * min(1, max(0, (level == 1 ? 1.7 : 2.2) - t) * 4)) * (still ? 0 : 1)
      if level < 3 { p.turn = 0.75 * fade * CGFloat(sin((t - 0.25) * (level == 1 ? 9.5 : 11.5))) }
      if level == 2 {
        p.lift += 0.03 * fade * CGFloat(sin(t * 23))
        p.footR.y = 0.16 * fade * pow(CGFloat(sin(t * 9)), 2)
      }
      if level == 3 { p.headTilt = 0; p.lift = 0.05 }
    case .putDown:
      p.squash = 0.16; p.headTilt = 6
      p.handL = CGPoint(x: -0.4, y: 1.75); p.handR = CGPoint(x: 0.4, y: 1.75)
    case .stretch:
      p.eyes = 0; p.lift = 0.10
      p.lean = 6 * CGFloat(sin(t * 3))
      p.handL = CGPoint(x: -0.95, y: -0.75); p.handR = CGPoint(x: 0.95, y: -0.75)
    }
    return p
  }

  private func desk() -> DeskPose {
    var p = DeskPose()
    p.sit = 1; p.headphones = 1; p.laptop = 1
    p.handL = CGPoint(x: -0.36, y: 1.42); p.handR = CGPoint(x: 0.36, y: 1.42)
    return p
  }
}
