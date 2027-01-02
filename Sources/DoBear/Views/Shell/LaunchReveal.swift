import AppKit
import DoBearCore
import SwiftUI

// MARK: - "Wake up" launch reveal
//
// A self-contained overlay over the real UI (which is built underneath from the first frame, so the reveal never
// delays readiness). Every frame is a pure function of elapsed time (`LaunchRevealTimeline` in DoBearCore), drawn
// in one Canvas. Two variants share the code: the long one (~3.3 s) on the first launch of each work day, the short
// one (~1.2 s) on every other launch, during setup too; any click or key skips. Reduce Motion: a 0.3 s fade
// from navy for both, no ball, no flight. The normal path gives the page a quiet handoff after the tile's flight.
//
// Hooks for the page: `.launchRevealPage()` (the screen container fades/rises in at `pageAt`), `.launchRise(i)` for
// cards that should rise with a 60 ms stagger, and `.launchRevealLogoAnchor()` on the sidebar logo (flight target).

@MainActor final class LaunchRevealState: ObservableObject {
  static let shared = LaunchRevealState()
  /// The overlay is on screen.
  @Published private(set) var active = false
  @Published private(set) var reduced = false
  @Published private(set) var timeline = LaunchRevealTimeline.short
  /// False while the page waits under the navy; flips at `pageAt` (or immediately on skip).
  @Published var pageShown = true
  /// The real sidebar logo hides while the flying tile is still on its way.
  @Published var logoHidden = false
  /// Sidebar logo frame in global (window) coordinates.
  @Published var logoFrame: CGRect?
  private(set) var start = Date()
  private var generation = 0
  private var monitor: Any?
  private var unhideObserver: NSObjectProtocol?
  private static var consideredThisProcess = false

  /// Called once when the main window appears. Picks the variant, records the day (long only), and starts.
  func considerPlaying(
    hours: WorkHours? = nil, defaults: UserDefaults = .standard
  ) {
    guard DS.motionEnabled, !Self.consideredThisProcess else { return }
    Self.consideredThisProcess = true
    // Launched hidden (login item, `open -j`): playing now would spend the day's reveal on nobody. Wait until
    // the app is first brought forward.
    if NSApp.isHidden {
      unhideObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          if let o = self.unhideObserver { NotificationCenter.default.removeObserver(o) }
          self.unhideObserver = nil
          self.decide(hours: hours, defaults: defaults)
        }
      }
      return
    }
    decide(hours: hours, defaults: defaults)
  }

  private func decide(hours: WorkHours?, defaults: UserDefaults) {
    let enabled = defaults.object(forKey: LaunchRevealPolicy.enabledKey) as? Bool ?? true
    let now = AppClock.now
    let variant = LaunchRevealPolicy.variant(
      enabled: enabled,
      snapshot: !DS.motionEnabled, lastLongDay: defaults.string(forKey: LaunchRevealPolicy.lastShownDayKey), now: now,
      hours: hours)
    guard let timeline = LaunchRevealPolicy.timeline(variant) else { return }
    // Only the long one spends the day's moment; a short launch leaves it for later.
    if variant == .long {
      defaults.set(LaunchRevealPolicy.dayKey(now, hours: hours), forKey: LaunchRevealPolicy.lastShownDayKey)
    }
    play(timeline, reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }

  func play(_ timeline: LaunchRevealTimeline = .short, reduced: Bool) {
    // A replay must not leak the previous run's event monitor.
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    generation += 1
    let gen = generation
    self.reduced = reduced
    self.timeline = timeline
    start = Date()
    active = true
    pageShown = reduced
    logoHidden = !reduced
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) {
      [weak self] event in
      guard let self, self.active else { return event }
      self.finish()
      return nil  // The skip gesture doesn't also click whatever sits under the overlay.
    }
    let end = reduced ? LaunchRevealTimeline.reducedDuration : timeline.overlayEnd
    if !reduced {
      after(timeline.pageAt, gen) { $0.pageShown = true }
      after(timeline.flightEnd, gen) { $0.logoHidden = false }
    }
    after(end, gen) { $0.finish() }
  }

  /// Jumps to the final state and removes the overlay.
  func finish() {
    generation += 1
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    var t = Transaction()
    t.disablesAnimations = true
    withTransaction(t) {
      active = false
      logoHidden = false
      if !pageShown { pageShown = true }
    }
  }

  private func after(_ seconds: Double, _ gen: Int, _ body: @escaping (LaunchRevealState) -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let self, self.generation == gen else { return }
      body(self)
    }
  }

  /// Snapshot harness: pose the page for a frame at `t` without running the clock.
  func pose(at t: Double, _ timeline: LaunchRevealTimeline = .short) {
    self.timeline = timeline
    pageShown = t >= timeline.pageAt
    logoHidden = t < timeline.flightEnd
  }
}

/// One frame of the reveal at elapsed time `t`, sized to its container. `logo` is the sidebar logo frame in this
/// view's local coordinates (nil: a default top-left spot).
struct LaunchRevealFrame: View {
  let t: Double
  var timeline = LaunchRevealTimeline.short
  var reduced = false
  var logo: CGRect?

  static let navy = BearMark.tileColor
  static let ball = Color(hex: Theme.goalHex[4])  // Amber goal colour: reads on navy and against the blue bear.
  static let ballDiameter: CGFloat = 14

  var body: some View {
    Canvas { c, size in draw(&c, size) }
      .ignoresSafeArea()
      .accessibilityHidden(true)
  }

  private func draw(_ c: inout GraphicsContext, _ size: CGSize) {
    typealias T = LaunchRevealTimeline
    let tl = timeline
    let rect = CGRect(origin: .zero, size: size)
    let s0 = min(200, min(size.width, size.height) * 0.3)
    let c0 = CGPoint(x: size.width / 2, y: size.height / 2)

    if reduced {
      let a = 1 - T.smooth(T.progress(t, 0, T.reducedDuration))
      c.opacity = a
      c.fill(Path(rect), with: .color(Self.navy))
      drawTile(&c, center: c0, side: s0, eyes: 1, gaze: 0, squash: 0)
      return
    }

    c.drawLayer { l in
      l.opacity = tl.backdrop(t)
      l.fill(Path(rect), with: .color(Self.navy))
    }

    // Tile: wakes in the centre, then flies along a curve to the sidebar logo.
    let target = logo ?? CGRect(x: 22, y: 40, width: 28, height: 28)
    let f = tl.flight(t)
    let side = s0 + (target.width - s0) * f
    let start = CGPoint(x: c0.x, y: c0.y + tl.hop(t) * s0)
    let end = CGPoint(x: target.midX, y: target.midY)
    let control = CGPoint(x: start.x - (start.x - end.x) * 0.3, y: end.y + (start.y - end.y) * 0.08)
    let u = 1 - f
    let center = CGPoint(
      x: u * u * start.x + 2 * u * f * control.x + f * f * end.x,
      y: u * u * start.y + 2 * u * f * control.y + f * f * end.y)
    var tc = c
    // No sidebar logo to land on (sidebar collapsed): the tile fades out with the navy instead of popping off.
    if logo == nil { tc.opacity = tl.backdrop(t) }
    if f > 0 && f < 1 {
      tc.addFilter(.shadow(color: .black.opacity(0.25 * (1 - f)), radius: 10 * (1 - f), x: 0, y: 4 * (1 - f)))
    }
    drawTile(&tc, center: center, side: side, eyes: tl.eyeOpenness(t), gaze: tl.gaze(t), squash: tl.squash(t))
    // Ball, over the tile so it lands visibly on the head.
    let b = tl.ball(t, startY: -(size.height / 2 + 24) / s0)
    if b.opacity > 0.01 {
      let d = Self.ballDiameter
      let p = CGPoint(x: c0.x + b.x * s0, y: c0.y + b.y * s0)
      c.drawLayer { l in
        l.opacity = b.opacity
        l.addFilter(.shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 2))
        l.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(Self.ball))
      }
    }
  }

  private func drawTile(_ c: inout GraphicsContext, center: CGPoint, side: CGFloat, eyes: Double, gaze: Double, squash: Double) {
    var tc = c
    tc.translateBy(x: center.x - side / 2, y: center.y - side / 2)
    // A hairline rim (as in the storyboard) so the tile still reads while it sits on the navy.
    tc.stroke(
      Path(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: side * 0.227, style: .continuous),
      with: .color(.white.opacity(0.07 * Double(min(1, side / 100)))), lineWidth: 1)
    BearMark.draw(
      in: &tc, size: CGSize(width: side, height: side), mood: .alert, headphones: false, tile: true, onAccent: false,
      eyeOpenness: eyes, gaze: gaze, squash: squash)
  }
}

/// The live overlay: ticks a `TimelineView` only while active, then removes itself.
private struct LaunchRevealOverlay: View {
  @ObservedObject var state = LaunchRevealState.shared
  var body: some View {
    if state.active {
      GeometryReader { geo in
        let origin = geo.frame(in: .global).origin
        let logo = state.logoFrame.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
        TimelineView(.animation) { ctx in
          LaunchRevealFrame(
            t: ctx.date.timeIntervalSince(state.start), timeline: state.timeline, reduced: state.reduced, logo: logo)
        }
      }
      .ignoresSafeArea()
      .contentShape(Rectangle())
      .onTapGesture { state.finish() }
      .transition(.identity)
    }
  }
}

private struct LaunchRevealHost: ViewModifier {
  @EnvironmentObject var store: DataStore
  func body(content: Content) -> some View {
    content
      .overlay { LaunchRevealOverlay() }
      .onAppear {
        LaunchRevealState.shared.considerPlaying(
          hours: store.settings.planner.hours)
      }
  }
}

/// The screen container under the reveal: hidden until `pageAt`, then rises 8 pt and fades in.
private struct LaunchRevealPage: ViewModifier {
  @ObservedObject var state = LaunchRevealState.shared
  func body(content: Content) -> some View {
    content
      .opacity(state.pageShown ? 1 : 0)
      .offset(y: state.pageShown ? 0 : 8)
      .animation(DS.animation(.spring(response: 0.5, dampingFraction: 0.92)), value: state.pageShown)
  }
}

/// Opt-in per-card rise (e.g. Plan · Focus · Reflect = 0, 1, 2): 14 pt with an 80 ms stagger after `pageAt`.
private struct LaunchRise: ViewModifier {
  let index: Int
  @ObservedObject var state = LaunchRevealState.shared
  func body(content: Content) -> some View {
    content
      .opacity(state.pageShown ? 1 : 0)
      .offset(y: state.pageShown ? 0 : 14)
      .animation(
        DS.animation(.spring(response: 0.46, dampingFraction: 0.86).delay(0.08 * Double(index))), value: state.pageShown)
  }
}

private struct LaunchRevealLogoAnchor: ViewModifier {
  @ObservedObject var state = LaunchRevealState.shared
  func body(content: Content) -> some View {
    content
      .opacity(state.logoHidden ? 0 : 1)
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
        if state.logoFrame != frame { state.logoFrame = frame }
      }
      // Sidebar collapsed: no target, so the tile doesn't fly to where the logo used to be.
      .onDisappear { state.logoFrame = nil }
  }
}

extension View {
  /// Root window: adds the reveal overlay and decides whether it plays on this launch.
  func launchReveal() -> some View { modifier(LaunchRevealHost()) }
  func launchRevealPage() -> some View { modifier(LaunchRevealPage()) }
  func launchRise(_ index: Int) -> some View { modifier(LaunchRise(index: index)) }
  func launchRevealLogoAnchor() -> some View { modifier(LaunchRevealLogoAnchor()) }
}
