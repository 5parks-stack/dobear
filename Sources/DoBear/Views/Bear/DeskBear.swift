import AppKit
import Combine
import DoBearCore
import DoBearFocus
import QuartzCore
import SwiftUI

/// One see-through window along the floor of the screen, with the bear as a layer gliding inside it.
/// The window stays put, so movement isn't rounded to whole points. It never takes clicks: a second, invisible window the
/// size of the bear does that.
@MainActor final class DeskBear: NSObject, ObservableObject {
  static let shared = DeskBear()
  @Published private(set) var visible = false
  private weak var env: AppEnvironment?
  private var watching = Set<AnyCancellable>()
  private var current: UUID?
  private let bar = DeskBar()
  private var minute: Timer?
  /// The task's files, until the bear puts them down.
  private var parcel: [LaunchItem] = []
  private var lastBlocked = Date.distantPast
  /// The time left, while it shows.
  private var clock: NSPanel?, clockTimer: Timer?
  private var since = Date.distantPast
  /// The timer folds into the bear once per session, unless the owner opened it again.
  private var foldDue = false
  private(set) var sim = DeskSim(width: 1400)
  private var floor = CGRect.zero
  private var window: NSPanel?, touch: NSPanel?
  private let bear = DeskSprite()
  private var link: CADisplayLink?, blink: Timer?
  private var last = 0.0
  private var pressed = CGPoint.zero, grab = CGPoint.zero, trail: [(Double, CGPoint)] = []

  func act(_ change: (inout DeskSim) -> Void) {
    if !sim.visible {
      let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
      floor = screen.map(Self.ground) ?? CGRect(x: 0, y: 0, width: 1400, height: 800)
      sim.width = floor.width
      sim.still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    change(&sim)
    if sim.visible { start() }
  }

  // MARK: The focus session

  /// Follows the focus engine. The bear only ever watches a session; it never changes one except through its card.
  func attach(_ env: AppEnvironment) {
    guard self.env == nil else { return }
    self.env = env
    let engine = env.engine
    Publishers.CombineLatest4(
      engine.$session.map { $0?.id }, engine.$isPaused, engine.$phase.map { $0?.isBreak == true },
      env.store.$data.map { data in data.settings.focus.showsBear ? data.settings.focus.bearSize ?? .medium : nil }
    )
    .map { State(session: $0, resting: $1 || $2, size: $3) }
    .removeDuplicates().receive(on: RunLoop.main)
    .sink { [weak self] in self?.follow($0) }.store(in: &watching)
    engine.ended.sink { [weak self] session in
      guard let self, self.current == session.id else { return }
      self.current = nil
      // Undone: its files stay shut.
      self.parcel = []
      self.hideClock()
      self.showProgress()
      self.act { session.isDeleted ? $0.leave() : $0.finish() }
    }.store(in: &watching)
    engine.blockedSite = { [weak self] in self?.blocked(site: true) }
    NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
      .sink { [weak self] _ in self?.screensChanged() }.store(in: &watching)
    // A full-screen app has its own space, and its window is only there once the slide is over.
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
      .sink { [weak self] _ in
        self?.screensChanged()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.screensChanged() }
      }.store(in: &watching)
  }
  private struct State: Equatable { var session: UUID?, resting: Bool, size: FocusPreferences.BearSize? }
  private func follow(_ s: State) {
    guard let size = s.size else {
      if visible { hide() }
      // The timer may be folded away in the bear that is leaving.
      if current != nil, let env, env.engine.session != nil, env.store.settings.focus.showFloatingWidget, !env.panels.timerOpen { current = nil; env.panels.widget() }
      current = nil
      return
    }
    let r = Self.r(size)
    if sim.r != r { sim.r = r; if visible { layout(); wake() } }
    // The end is handled by `ended`, which knows how it ended.
    guard let id = s.session else { return }
    if current != id {
      current = id
      since = Date()
      foldDue = true
      act { $0.startFocus(withFile: true) }
    }
    showProgress()
    if s.resting && sim.working { openParcel(); act { $0.breakTime() } }
    if !s.resting && !sim.working { act { $0.resume() } }
  }
  /// Something blocked was opened. Sites that were already open when the session began don't count.
  func blocked(site: Bool = false) {
    guard visible, !site || sim.session > 12, Date().timeIntervalSince(lastBlocked) > 1 else { return }
    lastBlocked = Date()
    // In front of the blocked screen, until that closes. A blocked page is just a page.
    if !site { setLevel(Self.front) }
    act { $0.blocked() }
  }
  private static let front = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
  /// Just in front of the Dock, which slides up exactly where the bear sits and would take its clicks.
  private static let normal = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
  func shieldClosed() { setLevel(Self.normal) }
  private func setLevel(_ level: NSWindow.Level) { window?.level = level; touch?.level = level; clock?.level = level }
  /// Files and links set to open at the start. True when the bear will bring them.
  func bring(_ items: [LaunchItem]) -> Bool {
    guard let env, env.store.settings.focus.showsBear, env.engine.session != nil else { return false }
    parcel = items
    // Whatever happens to the bear on the way, the files still open.
    DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in self?.openParcel() }
    return true
  }
  private func openParcel() {
    let items = parcel
    parcel = []
    let missing = items.filter { !OpenAtStart.open($0) }.map(\.name)
    if !missing.isEmpty { env?.notice = "Couldn’t open \(missing.joined(separator: ", "))" }
  }

  /// The bar moves about a point at a time, so it needs a look only every few seconds.
  private func showProgress() {
    minute?.invalidate(); minute = nil
    guard let engine = env?.engine else { return }
    let live = engine.session != nil && current != nil
    CATransaction.begin()
    CATransaction.setAnimationDuration(0.4)
    bar.set(engine.fraction, paused: engine.isPaused, shown: live)
    CATransaction.commit()
    guard live, !engine.isPaused, let session = engine.session else { return }
    let step = max(1, min(20, (engine.phase?.length ?? FocusEngine.plannedSeconds(session)) / 60))
    let t = Timer(timeInterval: step, repeats: false) { _ in MainActor.assumeIsolated { DeskBear.shared.showProgress() } }
    t.tolerance = step / 4
    RunLoop.main.add(t, forMode: .common)
    minute = t
  }

  // MARK: The timer, folded into the bear

  /// Where the timer folds to and opens from: the bear, while it is minding a session.
  var pocket: CGRect? {
    guard visible, current != nil, env?.engine.session != nil else { return nil }
    let r = sim.r
    return CGRect(x: floor.minX + sim.x - r, y: floor.minY + sim.y + 1.2 * r, width: 2 * r, height: 1.6 * r)
  }
  /// The owner opened the timer: leave it open. Opening it as the session starts doesn't count.
  func timerOpened(byOwner: Bool) {
    if byOwner, current != nil, Date().timeIntervalSince(since) > 2 { foldDue = false }
  }
  func timerFolded() {
    foldDue = false
    sim.gulp()
    wake()
  }
  /// Once the bear is at its desk, the timer isn't needed as well.
  /// At its desk and still due to take the timer.
  var takesTimer: Bool {
    foldDue && pocket != nil && sim.readyForTimer && env?.startedNext == nil && env?.store.settings.focus.bearTakesTimer == true
  }
  private func foldTimer() {
    guard takesTimer, let env else { return }
    if env.panels.foldWidget(unlessPointed: true) { foldDue = false }
  }

  private func toggleClock() {
    if clock != nil { hideClock(); return }
    guard let env, pocket != nil else { return }
    // The timer already shows the time, so it goes back in the bear. Beside any other card, just a wave.
    if env.panels.timerOpen { env.panels.foldWidget(); return }
    guard !env.panels.cardOpen else { return }
    let p = panel()
    p.level = touch?.level ?? Self.normal
    p.contentView = NSHostingView(rootView: DeskClock(
      engine: env.engine, open: { env.panels.widget() },
      hover: { [weak self] in $0 ? self?.clockTimer?.invalidate() : self?.clockSoonGone() }).doBearAppearance())
    clock = p
    placeClock()
    p.orderFrontRegardless()
    Self.fade(p, from: 0, to: 1)
    clockSoonGone()
  }
  private func clockSoonGone() {
    clockTimer?.invalidate()
    guard clock != nil else { return }
    let t = Timer(timeInterval: 6, repeats: false) { _ in MainActor.assumeIsolated { DeskBear.shared.hideClock() } }
    RunLoop.main.add(t, forMode: .common)
    clockTimer = t
  }
  /// `now` when another card takes its place.
  func hideClock(now: Bool = false) {
    clockTimer?.invalidate(); clockTimer = nil
    guard let p = clock else { return }
    clock = nil
    if now { p.contentView = nil; p.close(); return }
    p.ignoresMouseEvents = true
    Self.fade(p, from: 1, to: 0)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { p.contentView = nil; p.close() }
  }
  private static func fade(_ p: NSPanel, from: Float, to: Float) {
    p.contentView?.wantsLayer = true
    let a = CABasicAnimation(keyPath: "opacity")
    a.fromValue = from; a.toValue = to; a.duration = 0.15
    a.fillMode = .forwards; a.isRemovedOnCompletion = to == 1
    p.contentView?.layer?.add(a, forKey: "fade")
  }
  private func placeClock() {
    guard let clock else { return }
    let size = CGSize(width: DeskClock.size.width + 2 * DeskClock.inset, height: DeskClock.size.height + 2 * DeskClock.inset)
    let top = floor.minY + sim.y + (DeskBar.up(sim) + 0.36) * sim.r
    let x = min(floor.maxX - size.width, max(floor.minX, floor.minX + sim.x - size.width / 2))
    let want = CGRect(x: x.rounded(), y: (top - DeskClock.inset + 3).rounded(), width: size.width, height: size.height)
    if clock.frame != want { clock.setFrame(want, display: false) }
  }

  func hide() { openParcel(); sim = { var s = DeskSim(width: sim.width); s.r = sim.r; return s }(); end() }
  private func screensChanged() {
    guard visible else { return }
    let screen = NSScreen.screens.first { $0.frame.intersects(floor) } ?? NSScreen.main
    guard let screen else { return }
    let ground = Self.ground(screen)
    guard ground != floor else { return }
    floor = ground
    sim.width = floor.width
    if !sim.held, sim.x > floor.width - sim.r, sim.act == .work || sim.act == .nap { sim.x = sim.spot }
    layout(); wake()
  }

  /// The floor is the top of the Dock, or the bottom of the screen in front of a full-screen app, where there is no Dock.
  static func ground(_ screen: NSScreen) -> CGRect {
    let v = screen.visibleFrame, f = screen.frame
    guard v.minY > f.minY, fullScreen(on: f) else { return v }
    return CGRect(x: f.minX, y: f.minY, width: f.width, height: v.maxY - f.minY)
  }
  private static func fullScreen(on frame: CGRect) -> Bool {
    let top = NSScreen.screens.first?.frame.maxY ?? frame.maxY
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.contains { w in
      guard w[kCGWindowLayer as String] as? Int == 0, let b = w[kCGWindowBounds as String] as? NSDictionary,
        let r = CGRect(dictionaryRepresentation: b) else { return false }
      return r.minX == frame.minX && r.width == frame.width && r.maxY == top - frame.minY && r.minY - (top - frame.maxY) < 40
    }
  }
  static func r(_ size: FocusPreferences.BearSize) -> CGFloat { size == .small ? 20 : size == .large ? 34 : 26 }

  private func start() {
    if window == nil {
      let w = panel(), root = NSView()
      root.wantsLayer = true
      w.ignoresMouseEvents = true
      w.contentView = root
      root.layer?.addSublayer(bear)
      root.layer?.addSublayer(bar)
      bear.paint = { [weak self] c, s in
        guard let self else { return }
        drawDeskBear(c, self.sim, feet: CGPoint(x: s.width / 2, y: s.height - Self.sole * self.sim.r))
      }
      window = w
      let t = panel()
      t.contentView = DeskTouch()
      t.backgroundColor = NSColor.black.withAlphaComponent(0.01)
      t.ignoresMouseEvents = false
      touch = t
      let l = root.displayLink(target: self, selector: #selector(tick(_:)))
      l.isPaused = true
      l.add(to: .main, forMode: .common)
      link = l
    }
    layout()
    window?.orderFrontRegardless(); touch?.orderFrontRegardless()
    if !visible { visible = true }
    wake()
  }
  private func end() {
    minute?.invalidate(); minute = nil
    hideClock()
    link?.invalidate(); link = nil
    blink?.invalidate(); blink = nil
    window?.close(); touch?.close(); window = nil; touch = nil
    if visible { visible = false }
  }

  // MARK: Time

  private func wake() {
    blink?.invalidate(); blink = nil
    guard let link else { return }
    if link.isPaused { last = 0; link.isPaused = false }
    // Full speed while it moves; half is plenty for typing and breathing.
    let rate: Float = sim.settled && sim.actTime > 1 ? 30 : 60
    if link.preferredFrameRateRange.preferred != rate {
      link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
    }
  }
  /// At rest nothing runs at all, except one short blink now and then.
  private func rest() {
    link?.isPaused = true
    guard sim.act == .work, blink == nil else { return }
    let t = Timer(timeInterval: .random(in: 7...13), repeats: false) { _ in
      MainActor.assumeIsolated {
        let s = DeskBear.shared
        s.blink = nil
        s.sim.wakeToBlink()
        s.wake()
      }
    }
    t.tolerance = 2
    RunLoop.main.add(t, forMode: .common)
    blink = t
  }

  @objc private func tick(_ link: CADisplayLink) {
    let now = link.targetTimestamp
    sim.step(last == 0 ? 1 / 60 : min(0.05, max(0, now - last)))
    last = now
    let events = sim.events
    sim.events = []
    if events.contains(.openFile) { openParcel() }
    if events.contains(.left) { end(); return }
    layout()
    foldTimer()
    if sim.resting { rest() } else { wake() }
  }

  // MARK: Placing

  static let sole: CGFloat = 0.5
  private func layout() {
    guard let window else { return }
    let r = sim.r
    // Tall only while something is up in the air.
    let high = sim.held || sim.airborne
    let want = CGRect(x: floor.minX, y: (floor.minY - Self.sole * r).rounded(), width: floor.width, height: high ? floor.height : (10 * r).rounded())
    if window.frame != want { window.setFrame(want, display: false) }
    let base = floor.minY - want.minY, scale = window.backingScaleFactor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // Confetti needs more room than the bear.
    let box = sim.act == .cheer ? CGSize(width: 12, height: 9.4) : CGSize(width: 6.2, height: 5.6)
    bear.place(size: CGSize(width: (box.width * r).rounded(), height: (box.height * r).rounded()), x: sim.x, y: base + sim.y - Self.sole * r, scale: scale, sharp: sim.settled)
    bar.place(over: sim, base: base, scale: scale)
    CATransaction.commit()
    let hit = CGRect(x: (floor.minX + sim.x - 1.15 * r).rounded(), y: (floor.minY + sim.y - 0.2 * r).rounded(), width: (2.3 * r).rounded(), height: ((DeskBar.up(sim) + 0.45) * r).rounded())
    if let touch, touch.frame != hit { touch.setFrame(hit, display: false) }
    placeClock()
  }

  private func panel() -> NSPanel {
    let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = Self.normal
    p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
    p.hidesOnDeactivate = false; p.canHide = false; p.isReleasedWhenClosed = false; p.animationBehavior = .none
    return p
  }

  // MARK: Picking the bear up

  func down() {
    let m = NSEvent.mouseLocation
    pressed = m
    grab = CGPoint(x: m.x - floor.minX - sim.x, y: m.y - floor.minY - sim.y)
    trail = []
  }
  func drag() {
    let m = NSEvent.mouseLocation
    if !sim.held {
      // A click that slips a little is still a click.
      guard hypot(m.x - pressed.x, m.y - pressed.y) > 4 else { return }
      hideClock()
      sim.pickUp()
    }
    sim.hand = CGPoint(x: min(floor.width, max(0, m.x - floor.minX - grab.x)), y: min(max(0, floor.height - 4.2 * sim.r), max(0, m.y - floor.minY - grab.y)))
    let now = CACurrentMediaTime()
    trail.append((now, m)); trail.removeAll { now - $0.0 > 0.1 }
    wake()
  }
  func menu(_ event: NSEvent, in view: NSView) {
    let m = NSMenu()
    let open = m.addItem(withTitle: "Open timer", action: #selector(openTimer), keyEquivalent: "")
    open.isHidden = pocket == nil
    m.addItem(withTitle: "Turn off desktop bear", action: #selector(turnOff), keyEquivalent: "")
    m.items.forEach { $0.target = self }
    NSMenu.popUpContextMenu(m, with: event, for: view)
  }
  @objc private func openTimer() { env?.panels.widget() }
  @objc private func turnOff() { env?.store.updateSettings { $0.focus.desktopBear = false } }
  func click() { sim.poke(); toggleClock(); wake() }
  func up() {
    guard sim.held else { click(); return }
    var v = CGPoint.zero
    // Held still before letting go: just drop.
    if let a = trail.first, let b = trail.last, b.0 > a.0, CACurrentMediaTime() - b.0 < 0.08 {
      v = CGPoint(x: (b.1.x - a.1.x) / (b.0 - a.0), y: (b.1.y - a.1.y) / (b.0 - a.0))
    }
    sim.letGo(vx: v.x, vy: v.y)
    wake()
  }
}

/// A layer that draws itself with a `DeskPen`, only when its picture changes.
final class DeskSprite: CALayer {
  /// Each picture replaces the last at once. By default the system fades between them, which ghosts anything that moves.
  override func action(forKey event: String) -> CAAction? { nil }
  var paint: (@MainActor (DeskPen, CGSize) -> Void)?
  func place(size: CGSize, x: CGFloat, y: CGFloat, scale: CGFloat, sharp: Bool) {
    if bounds.size != size { bounds = CGRect(origin: .zero, size: size) }
    if contentsScale != scale { contentsScale = scale }
    anchorPoint = .zero
    var p = CGPoint(x: x - size.width / 2, y: y)
    if sharp { p = CGPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale) }
    position = p
    setNeedsDisplay()
  }
  override func draw(in cg: CGContext) {
    MainActor.assumeIsolated { paint?(DeskPen(cg, height: bounds.height), bounds.size) }
  }
}

final class DeskTouch: NSView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { DeskBear.shared.down() }
  override func mouseDragged(with event: NSEvent) { DeskBear.shared.drag() }
  override func mouseUp(with event: NSEvent) { DeskBear.shared.up() }
  override func rightMouseDown(with event: NSEvent) { DeskBear.shared.menu(event, in: self) }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .button }
  override func accessibilityLabel() -> String? { "Bear, show time left" }
  override func accessibilityPerformPress() -> Bool { DeskBear.shared.click(); return true }
}

@MainActor func drawDeskBear(_ c: DeskPen, _ sim: DeskSim, feet: CGPoint) {
  DeskRig(r: sim.r, pose: sim.pose).draw(
    c, feet: feet, height: sim.y, file: sim.hasFile, sleeping: sim.act == .nap && sim.pose.eyes < 0.2 ? sim.clock : nil,
    confetti: sim.act == .cheer ? sim.actTime : nil, steam: sim.act == .angry(2) && !sim.still ? sim.actTime : nil)
}

/// How far through the session, over the bear's head, drawn like a health bar in a game. Plain layers: the system draws
/// them, and they only change every few seconds.
final class DeskBar: CALayer {
  private let fill = CALayer(), shine = CALayer(), ring = CALayer()
  private var notches: [CALayer] = []
  private var fraction: CGFloat = 0
  override init() {
    super.init()
    backgroundColor = NSColor(srgbRed: 0.10, green: 0.17, blue: 0.14, alpha: 0.95).cgColor
    borderColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.08, alpha: 1).cgColor
    fill.backgroundColor = NSColor(srgbRed: 0.20, green: 0.76, blue: 0.35, alpha: 1).cgColor
    shine.backgroundColor = NSColor(srgbRed: 0.55, green: 0.94, blue: 0.60, alpha: 1).cgColor
    addSublayer(fill)
    fill.addSublayer(shine)
    fill.masksToBounds = true
    // Keeps the edge on a dark background.
    ring.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
    ring.borderWidth = 1
    ring.cornerRadius = 4
    addSublayer(ring)
    // Quarters.
    notches = (0..<3).map { _ in
      let n = CALayer()
      n.backgroundColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.08, alpha: 0.55).cgColor
      addSublayer(n)
      return n
    }
    opacity = 0
  }
  override init(layer: Any) { super.init(layer: layer) }
  required init?(coder: NSCoder) { nil }
  /// How high it sits, in head units: above the ears, and it comes down with the bear when it sits.
  static func up(_ sim: DeskSim) -> CGFloat { 3.74 - 0.42 * sim.pose.sit }
  func set(_ f: Double, paused: Bool, shown: Bool) {
    fraction = CGFloat(max(0, min(1, f)))
    opacity = shown ? (paused ? 0.5 : 1) : 0
    fit()
  }
  func place(over sim: DeskSim, base: CGFloat, scale: CGFloat) {
    let r = sim.r, size = CGSize(width: (2.4 * r).rounded(), height: (0.38 * r).rounded())
    if bounds.size != size {
      bounds = CGRect(origin: .zero, size: size); cornerRadius = 3; borderWidth = 1.5
      ring.frame = bounds.insetBy(dx: -1, dy: -1)
      for (n, notch) in notches.enumerated() {
        notch.frame = CGRect(x: (size.width * CGFloat(n + 1) / 4).rounded() - 0.5, y: 1.5, width: 1, height: size.height - 3)
      }
    }
    let p = CGPoint(x: sim.x, y: base + sim.y + (Self.up(sim) + sim.pose.lift) * r)
    position = CGPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale)
    fit()
  }
  private func fit() {
    let inset: CGFloat = 1.5, h = bounds.height - 2 * inset, w = bounds.width - 2 * inset
    guard h > 0 else { return }
    fill.cornerRadius = 1.5
    fill.frame = CGRect(x: inset, y: inset, width: max(2, w * fraction), height: h)
    let top = (h * 0.36).rounded()
    shine.frame = CGRect(x: 0, y: h - top, width: w, height: top)
  }
}
