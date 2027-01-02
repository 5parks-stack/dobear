import Foundation

/// Which reveal plays on this launch.
public enum LaunchRevealVariant: String, Equatable, Sendable {
  /// Setting off, or the snapshot tool.
  case none
  /// Every other launch (quit + reopen): the quick ~1.2 s wake-up.
  case short
  /// The first launch of the (work) day: the same story with room to breathe (~3.3 s).
  case long
}

/// The "Wake up" launch reveal: which variant plays, and its pure timeline (all values are functions of elapsed
/// seconds, so the app's overlay and the snapshot harness draw the same frame for the same `t`).
public enum LaunchRevealPolicy {
  /// UserDefaults keys (app-local preferences, not synced store data).
  public static let enabledKey = "launchReveal.enabled"
  /// The work day the long reveal last played on (recorded only when the long one actually plays).
  public static let lastShownDayKey = "launchReveal.lastShownDay"

  /// `yyyy-MM-dd` of `date` in `calendar`'s time zone.
  public static func dayKey(_ date: Date, calendar: Calendar = AppCalendar.current) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  /// The day a launch at `now` counts for: the work day, so a relaunch in the after-midnight tail of overnight
  /// work hours (00:30 with 11:00 → 01:00) still belongs to the day that started the session.
  public static func dayKey(_ now: Date, hours: WorkHours?, calendar: Calendar = AppCalendar.current) -> String {
    dayKey(hours?.workDay(containing: now, calendar: calendar) ?? now, calendar: calendar)
  }

  /// Long on the first launch of each (work) day, short on every later launch; none when the setting is off
  /// or in the snapshot tool.
  public static func variant(
    enabled: Bool, snapshot: Bool = false,
    lastLongDay: String?, now: Date, hours: WorkHours? = nil, calendar: Calendar = AppCalendar.current
  ) -> LaunchRevealVariant {
    guard enabled, !snapshot else { return .none }
    return lastLongDay == dayKey(now, hours: hours, calendar: calendar) ? .short : .long
  }

  /// The timeline for a variant (nil for `.none`).
  public static func timeline(_ variant: LaunchRevealVariant) -> LaunchRevealTimeline? {
    switch variant {
    case .none: return nil
    case .short: return .short
    case .long: return .long
    }
  }
}

/// Timeline of the reveal (seconds). Geometry is expressed relative to the tile so it scales with the window.
/// The two variants share all the code; only their keyframes and durations differ.
public struct LaunchRevealTimeline: Equatable, Sendable {
  /// A value at a time; values between keyframes ease with `smooth`, and hold outside the first/last.
  public struct Key: Equatable, Sendable {
    public var t: Double
    public var v: Double
    public init(_ t: Double, _ v: Double) { self.t = t; self.v = v }
  }

  /// One ball arc: from (x0, y0) at `start` to (x1, y1) at `end`, rising about `apex` above the chord.
  public struct Arc: Equatable, Sendable {
    public var start: Double, end: Double
    public var x0: Double, x1: Double
    /// Starts on the head top (else the floor line); always ends on the floor line.
    public var fromHead: Bool
    public var apex: Double
  }

  // Ball fall and impact.
  public var impact: Double
  /// Arcs after the impact: the first leaves the head, the rest bounce on the floor line.
  public var arcs: [Arc]
  /// After the last arc the ball rolls `roll` further over [rollStart, rollEnd] and fades over [fadeStart, fadeEnd].
  public var roll: Double
  public var rollEnd: Double
  public var fadeStart: Double
  public var fadeEnd: Double

  // Bear.
  public var eyes: [Key]
  public var gazeKeys: [Key]
  public var squashAmount: Double
  public var squashFreq: Double
  public var squashDecay: Double
  public var hopAt: Double
  public var hopAmount: Double

  // Flight and page.
  public var flightStart: Double
  public var flightEnd: Double
  public var flightOmega: Double
  public var pageAt: Double
  /// The overlay removes itself here; the page's own stagger finishes ~0.4 s later.
  public var overlayEnd: Double

  public static let reducedDuration = 0.3

  /// The quick wake-up (every launch): ~1.3 s overlay, page settled by ~1.7 s.
  public static let short = LaunchRevealTimeline(
    impact: 0.35,
    arcs: [
      Arc(start: 0.35, end: 0.60, x0: 0, x1: 0.62, fromHead: true, apex: 0.16),
      Arc(start: 0.60, end: 0.76, x0: 0.62, x1: 0.80, fromHead: false, apex: 0.12),
      Arc(start: 0.76, end: 0.86, x0: 0.80, x1: 0.90, fromHead: false, apex: 0.045),
    ],
    roll: 0.10, rollEnd: 1.10, fadeStart: 0.92, fadeEnd: 1.10,
    // Asleep → half open at 0.47, dip, open by 0.60.
    eyes: [Key(0.40, 0), Key(0.47, 0.45), Key(0.51, 0.15), Key(0.60, 1)],
    // Glance to the side at 0.55, back to you at 0.70.
    gazeKeys: [Key(0.55, 0), Key(0.63, 0.12), Key(0.70, 0.12), Key(0.78, 0)],
    squashAmount: 0.09, squashFreq: 3.2, squashDecay: 11,
    hopAt: 0.70, hopAmount: 0.035,
    // Let the wake-up breathe before the tile leaves centre; the page follows the landing rather than
    // competing with it. The overlay is still brief, but its last third now reads as a handoff.
    flightStart: 0.90, flightEnd: 1.18, flightOmega: 19, pageAt: 1.14, overlayEnd: 1.28)

  /// The first launch of the work day: a higher, visible fall, a bigger squash, three decaying floor bounces,
  /// a sleepy beat, a slow blink, a look left and right, a hello hop, a pause, then the same flight (~3.3 s).
  public static let long = LaunchRevealTimeline(
    impact: 0.80,
    arcs: [
      Arc(start: 0.80, end: 1.22, x0: 0, x1: 0.56, fromHead: true, apex: 0.24),
      Arc(start: 1.22, end: 1.52, x0: 0.56, x1: 0.76, fromHead: false, apex: 0.16),
      Arc(start: 1.52, end: 1.74, x0: 0.76, x1: 0.88, fromHead: false, apex: 0.08),
      Arc(start: 1.74, end: 1.88, x0: 0.88, x1: 0.95, fromHead: false, apex: 0.03),
    ],
    roll: 0.07, rollEnd: 2.30, fadeStart: 2.80, fadeEnd: 3.10,
    // Still asleep a beat after the hit; slow blink: half (1.45), closed (1.78), open (2.02).
    eyes: [Key(1.25, 0), Key(1.45, 0.45), Key(1.58, 0.45), Key(1.72, 0), Key(1.80, 0), Key(2.02, 1)],
    // Glance left, glance right, then back to you.
    gazeKeys: [Key(2.06, 0), Key(2.18, -0.13), Key(2.30, -0.13), Key(2.44, 0.13), Key(2.56, 0.13), Key(2.66, 0)],
    squashAmount: 0.15, squashFreq: 2.8, squashDecay: 8,
    hopAt: 2.68, hopAmount: 0.045,
    flightStart: 2.95, flightEnd: 3.30, flightOmega: 19, pageAt: 3.22, overlayEnd: 3.36)

  /// Total time from launch to the page's cards settling (overlay end + the card stagger).
  public var settled: Double { overlayEnd + 0.4 }

  // MARK: Easing

  public static func clamp(_ x: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double { min(hi, max(lo, x)) }
  /// 0→1 over [a, b].
  public static func progress(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp((t - a) / (b - a)) }
  public static func smooth(_ x: Double) -> Double { let x = clamp(x); return x * x * (3 - 2 * x) }
  /// Cubic ease-out for things with momentum (the ball's horizontal travel and roll).
  public static func easeOut(_ x: Double) -> Double {
    let x = clamp(x)
    let inverse = 1 - x
    return 1 - inverse * inverse * inverse
  }
  /// Critically damped spring step from 0 to 1 starting at `start`; `omega` sets the speed (≈6.6/omega to settle).
  public static func spring(_ t: Double, start: Double, omega: Double) -> Double {
    let x = t - start
    guard x > 0 else { return 0 }
    return 1 - (1 + omega * x) * exp(-omega * x)
  }
  /// A damped kick: 0 at `start`, peaks quickly, rings out. Used for the squash and the hello bounce.
  public static func kick(_ t: Double, start: Double, freq: Double, decay: Double) -> Double {
    let x = t - start
    guard x > 0 else { return 0 }
    return sin(2 * .pi * freq * x) * exp(-decay * x)
  }
  /// Eased piecewise interpolation through `keys` (held before the first and after the last).
  public static func interpolate(_ keys: [Key], _ t: Double) -> Double {
    guard let first = keys.first, let last = keys.last else { return 0 }
    if t <= first.t { return first.v }
    if t >= last.t { return last.v }
    for (a, b) in zip(keys, keys.dropFirst()) where t < b.t {
      return a.v + (b.v - a.v) * smooth(progress(t, a.t, b.t))
    }
    return last.v
  }

  // MARK: Bear

  /// Eye openness: 0 closed (arc), ~0.45 half, 1 open.
  public func eyeOpenness(_ t: Double) -> Double { Self.interpolate(eyes, t) }

  /// Extra horizontal gaze in head radii (negative = left).
  public func gaze(_ t: Double) -> Double { Self.interpolate(gazeKeys, t) }

  /// Squash amount from the ball hitting the head.
  public func squash(_ t: Double) -> Double {
    max(0, squashAmount * Self.kick(t, start: impact, freq: squashFreq, decay: squashDecay))
  }

  /// The "hello" bounce, in tile heights (negative = up).
  public func hop(_ t: Double) -> Double { -hopAmount * max(0, Self.kick(t, start: hopAt, freq: 2.6, decay: 9)) }

  /// Flight progress 0…1 (spring from `flightStart`, settled by `flightEnd`).
  public func flight(_ t: Double) -> Double {
    t >= flightEnd
      ? 1 : Self.spring(t, start: flightStart, omega: flightOmega) / Self.spring(flightEnd, start: flightStart, omega: flightOmega)
  }

  /// Navy backdrop opacity: full until the flight starts, gone when it lands.
  public func backdrop(_ t: Double) -> Double { 1 - Self.smooth(Self.progress(t, flightStart, flightEnd)) }

  // MARK: Ball

  public struct Ball: Equatable {
    /// Offset from the tile centre, in tile sizes (x right, y down).
    public var x: Double
    public var y: Double
    public var opacity: Double
  }

  /// Head top (cy − r in BearMark's tile geometry) relative to the tile centre, less the ball radius.
  public static let ballRadius = 0.035
  public static let headY = (0.567 - 0.31) - 0.5 - ballRadius
  /// The tile's bottom edge, extended as a floor line.
  public static let floorY = 0.5 - ballRadius

  /// Ball position: falls from `startY` (tile units relative to the tile centre, above the window) to the head
  /// top at `impact`, bounces up and off to the right, bounces on the floor line, rolls and fades.
  public func ball(_ t: Double, startY: Double) -> Ball {
    if t <= impact {
      let p = max(0, t) / impact
      // A soft ease-in makes the drop feel intentional instead of arriving at a constant rate.
      let eased = p * p * (3 - 2 * p)
      return Ball(x: 0, y: startY + (Self.headY - startY) * eased, opacity: 1)
    }
    for a in arcs where t <= a.end {
      let p = (t - a.start) / (a.end - a.start)
      let x = a.x0 + (a.x1 - a.x0) * Self.easeOut(p)
      let y0 = a.fromHead ? Self.headY : Self.floorY, y1 = Self.floorY
      // y(p) = y0 + (y1 − y0)p − 4h·p(1−p) (approximately apex h above the chord).
      let y = y0 + (y1 - y0) * p - 4 * a.apex * p * (1 - p)
      return Ball(x: x, y: y, opacity: 1)
    }
    let lastEnd = arcs.last?.end ?? impact
    let lastX = arcs.last?.x1 ?? 0
    let r = Self.easeOut(Self.progress(t, lastEnd, rollEnd))
    return Ball(x: lastX + roll * r, y: Self.floorY, opacity: 1 - Self.smooth(Self.progress(t, fadeStart, fadeEnd)))
  }
}
