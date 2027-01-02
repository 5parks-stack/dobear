import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI

/// Borderless panel for the focus cards. Only the focus widget is `draggable`: it can be dragged from anywhere on its
/// card, buttons included. Cards with menus stay put, because the drag takes over a click that moves a few points, so
/// the card moved and its menu didn't open.
/// Bug 2026-11-25: `isMovableByWindowBackground` never worked here because NSHostingView doesn't report
/// `mouseDownCanMoveWindow`, so the widget was stuck where it opened. Here a press that moves more than
/// a few points becomes a window drag; a press that doesn't is delivered as a normal click.
final class FloatingFocusPanel: NSPanel {
  var draggable = false
  override var canBecomeKey: Bool { true }
  var onMoved: ((NSPoint) -> Void)?
  /// Where a card of this size belongs. When its content grows, SwiftUI makes the window taller from the bottom up,
  /// which would push a card at the top of the screen under the menu bar.
  var place: ((CGSize) -> CGRect?)? {
    didSet {
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: self)
      if place != nil { NotificationCenter.default.addObserver(self, selector: #selector(settle), name: NSWindow.didResizeNotification, object: self) }
    }
  }
  @objc func settle() { if !dragging, let r = place?(frame.size), r.origin != frame.origin { setFrameOrigin(r.origin) } }
  private var down: (mouse: NSPoint, origin: NSPoint)?
  private var dragging = false
  override func sendEvent(_ event: NSEvent) {
    guard draggable else { return super.sendEvent(event) }
    switch event.type {
    case .leftMouseDown:
      down = (NSEvent.mouseLocation, frame.origin)
      dragging = false
    case .leftMouseDragged:
      if let down {
        let now = NSEvent.mouseLocation
        if !dragging, hypot(now.x - down.mouse.x, now.y - down.mouse.y) > 4 { dragging = true }
        if dragging {
          setFrameOrigin(NSPoint(x: down.origin.x + now.x - down.mouse.x, y: down.origin.y + now.y - down.mouse.y))
          return
        }
      }
    case .leftMouseUp:
      defer { down = nil; dragging = false }
      if dragging {
        onMoved?(frame.origin)
        // Release outside the content so the pressed button cancels instead of firing.
        if let cancel = NSEvent.mouseEvent(
          with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: event.modifierFlags,
          timestamp: event.timestamp, windowNumber: windowNumber, context: nil,
          eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: 0)
        {
          super.sendEvent(cancel)
        }
        return
      }
    default: break
    }
    super.sendEvent(event)
  }
}

/// Where the person dragged the widget (its top-left corner, screen coordinates). Only a drag sets it.
/// The older "focus.widget.origin" was also written on every resize, so it can hold a place nobody chose. It isn't read.
@MainActor enum FocusWidgetPosition {
  private static let key = "focus.widget.place"
  static var chosen: NSPoint? {
    get { UserDefaults.standard.string(forKey: key).map(NSPointFromString) }
    set { UserDefaults.standard.set(newValue.map(NSStringFromPoint), forKey: key) }
  }
  static func frame(_ size: CGSize, near: CGRect?) -> CGRect? {
    FocusLaunchGeometry.timer(
      size: size, chosen: chosen, near: near, mouse: NSEvent.mouseLocation, in: FocusLaunchSource.screens, inset: FocusPanels.widgetInset)
  }
}

/// Live screen anchors for focus origins (calendar tiles, Today rows, Up Next cards). Each anchor is a
/// zero-hit-test NSView behind the SwiftUI view, so its frame is read from AppKit at the moment it is needed:
/// right window, right display, current scroll and window position. Views that left the window answer nothing,
/// so a calendar tile from a tab that is no longer shown never wins over the Today row the owner clicked.
@MainActor final class FocusOriginRegistry {
  static let shared = FocusOriginRegistry()
  private final class Weak { weak var view: FocusOriginAnchorView?; init(_ v: FocusOriginAnchorView) { view = v } }
  private var anchors: [String: [Weak]] = [:]
  func add(_ view: FocusOriginAnchorView, key: String) {
    var list = (anchors[key] ?? []).filter { $0.view != nil && $0.view !== view }
    list.append(Weak(view))
    anchors[key] = list
  }
  func remove(_ view: FocusOriginAnchorView, key: String) {
    let list = (anchors[key] ?? []).filter { $0.view != nil && $0.view !== view }
    anchors[key] = list.isEmpty ? nil : list
  }
  /// The anchor's visible frame on screen (AppKit coordinates), or nil if it isn't on screen now.
  func screenRect(_ key: String) -> CGRect? {
    let rects = (anchors[key] ?? []).compactMap { $0.view?.visibleScreenRect }
    return FocusLaunchGeometry.pick(rects, mouse: NSEvent.mouseLocation)
  }
}

final class FocusOriginAnchorView: NSView {
  var key: String? {
    didSet {
      guard key != oldValue else { return }
      if let oldValue { FocusOriginRegistry.shared.remove(self, key: oldValue) }
      register()
    }
  }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    register()
  }
  private func register() {
    guard let key else { return }
    if window == nil { FocusOriginRegistry.shared.remove(self, key: key) } else { FocusOriginRegistry.shared.add(self, key: key) }
  }
  var visibleScreenRect: CGRect? {
    guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return nil }
    let shown = visibleRect
    guard !shown.isEmpty else { return nil }
    return window.convertToScreen(convert(shown, to: nil))
  }
}

private struct FocusOriginAnchor: NSViewRepresentable {
  let key: String?
  func makeNSView(context: Context) -> FocusOriginAnchorView {
    let v = FocusOriginAnchorView()
    v.key = key
    return v
  }
  func updateNSView(_ view: FocusOriginAnchorView, context: Context) { view.key = key }
  static func dismantleNSView(_ view: FocusOriginAnchorView, coordinator: ()) { view.key = nil }
}

extension View {
  /// Marks this view as a place a focus session can start from; the timer opens beside it.
  func focusOrigin(_ key: String?) -> some View { background(FocusOriginAnchor(key: key)) }
}

/// Origin keys shared by the views that start focus and `AppEnvironment.startFocus`.
enum FocusOriginKey {
  static func calendar(_ blockId: UUID) -> String { "blk-\(blockId)" }
  static func upNext(_ blockId: UUID) -> String { "up-\(blockId)" }
}

/// Where the last block or task was started from, so the focus widget can grow out of that tile.
/// The live anchor key is resolved when the session starts (the window may have moved, or the sheet scrolled);
/// the rect recorded at click time is the fallback. Used only when the starting session matches, and only once.
@MainActor enum FocusLaunchSource {
  private struct Entry { var rect: CGRect?; var key: String?; var blockId: UUID?; var taskId: UUID?; var at: Date }
  private static var entry: Entry?
  static func record(_ rect: CGRect?, key: String? = nil, blockId: UUID?, taskId: UUID?) {
    guard rect != nil || key != nil else { return }
    entry = Entry(rect: rect, key: key, blockId: blockId, taskId: taskId, at: Date())
  }
  /// Records the live anchor `key` for a start that is about to happen (button in a row, card or details panel).
  static func record(key: String, blockId: UUID?, taskId: UUID?) {
    record(FocusOriginRegistry.shared.screenRect(key), key: key, blockId: blockId, taskId: taskId)
  }
  static func has(blockId: UUID) -> Bool {
    guard let e = entry else { return false }
    return e.blockId == blockId && Date().timeIntervalSince(e.at) < FocusLaunchMatch.maxAge
  }
  /// The origin's current frame if it belongs to this session; consumed once.
  static func take(blockId: UUID?, taskId: UUID?, now: Date = Date()) -> CGRect? {
    guard let e = entry,
      FocusLaunchMatch.matches(
        recordBlock: e.blockId, recordTask: e.taskId, recordedAt: e.at,
        sessionBlock: blockId, sessionTask: taskId, now: now)
    else { return nil }
    entry = nil
    return e.key.flatMap { FocusOriginRegistry.shared.screenRect($0) } ?? e.rect
  }
  static var screens: [FocusLaunchScreen] {
    NSScreen.screens.map { FocusLaunchScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
  }
  /// Started somewhere else than a tile, so an earlier record doesn't count.
  static func forget() { entry = nil }
  /// Start frame for the widget: its own size, centred on the tile, kept on the tile's display.
  static func startFrame(from tile: CGRect, size: CGSize, inset: CGFloat = 0) -> CGRect {
    FocusLaunchGeometry.start(
      tile: tile, size: size, visible: FocusLaunchGeometry.screen(for: tile, in: screens)?.visibleFrame, inset: inset)
  }
}

@MainActor final class FocusPanels {
  unowned let env: AppEnvironment
  private var windows: [String: NSPanel] = [:]
  private var mini = false
  /// Where the timer was when it folded into the bear.
  private var folded: CGRect?
  /// The timer made room for another card, and comes back to the same place when that closes.
  private var parked: (frame: CGRect?, mini: Bool)?
  /// One card at a time, next to the desktop bear at most. Under the shield or quick capture, a card waits out of sight.
  static let cards = ["widget", "start", "reminder", "result", "block-end", "goal-task"]
  var timerOpen: Bool { windows["widget"]?.isVisible == true }
  var cardOpen: Bool { (Self.cards + ["shield", "capture"]).contains { windows[$0] != nil } }
  var starting: Bool { windows["start"] != nil }
  /// A card with a question or a result is up, not just the timer or the reminder for this start.
  var waiting: Bool { ["shield", "capture", "start", "result", "block-end", "goal-task"].contains { windows[$0] != nil } }
  /// A start that nobody asked for, until the card in front of it is answered.
  var later: (() -> Void)?
  private var lastResult: UUID?
  private var endedSince: Date?
  /// Windows that belong to a running session; all of them go when it ends.
  static let sessionKeys = ["widget", "shield", "reminder"]
  /// The focus widget is the only card that can be dragged.
  static func draggable(_ key: String) -> Bool { key == "widget" }
  init(env: AppEnvironment) { self.env = env }
  /// Removes the panel for good (no hidden instance left with a stale shadow or blur).
  func close(_ key: String) {
    guard let panel = windows.removeValue(forKey: key) else { return }
    if key == "widget" { mini = false } else {
      // After whatever this close is part of, such as starting the next session.
      DispatchQueue.main.async { [weak self] in self?.bringBack(); self?.unpark() }
    }
    if key == "shield" { DeskBear.shared.shieldClosed() }
    panel.orderOut(nil)
    panel.contentView = nil
    panel.close()
  }
  /// Whether a card that is opening stays out of sight for now: behind the shield, or behind a capture being typed when
  /// nobody asked for the card.
  static func waits(_ key: String, shield: Bool, capture: Bool) -> Bool {
    shield && key != "shield" || capture && ["reminder", "result", "block-end", "goal-task"].contains(key)
  }
  /// The card that waited, once nothing is in front of it.
  private func bringBack() {
    guard !windows.values.contains(where: \.isVisible) else { return }
    if let window = windows["shield"] ?? windows["capture"] { return window.makeKeyAndOrderFront(nil) }
    if let window = Self.cards.compactMap({ windows[$0] }).first { return window.orderFrontRegardless() }
    let next = later
    later = nil
    next?()
  }
  /// False when the card has to wait itself.
  private func makeRoom(for key: String) -> Bool {
    DeskBear.shared.hideClock(now: true)
    let over = key == "shield" || key == "capture"
    guard over || Self.cards.contains(key) else { return true }
    if key != "widget", let timer = windows["widget"] {
      parked = (timer.frame, mini)
      close("widget")
    }
    if !over { for other in Self.cards where other != key { close(other) } }
    if Self.waits(key, shield: windows["shield"] != nil, capture: windows["capture"]?.isVisible == true) { return false }
    for (other, window) in windows where other != key { window.orderOut(nil) }
    return true
  }
  private func unpark() {
    guard let was = parked, !cardOpen else { return }
    if DeskBear.shared.takesTimer {
      // The bear sat down meanwhile, so the timer goes there.
      parked = nil
      folded = was.frame
      DeskBear.shared.timerFolded()
      return
    }
    mini = was.mini
    widget()
  }
  /// A session ended for any reason: close every focus window, then show the result card once.
  func sessionEnded(_ session: FocusSession) {
    parked = nil
    folded = nil
    Self.sessionKeys.forEach(close)
    env.engine.blocker.refresh()
    guard !session.isDeleted, lastResult != session.id else { return }
    let score = env.store.data.sessions.first(where: { $0.id == session.id })?.score ?? session.score
    guard let score else { return }
    lastResult = session.id
    var value = session
    value.score = score
    result(value, score: score)
  }
  /// Cards that open by themselves. Return or Escape meant for what is being typed, in another app or in DoBear, must
  /// not answer them, so then they wait for a click.
  static func takesKeyboard(_ key: String, inFront: Bool, typing: Bool, already: Bool) -> Bool {
    !["result", "block-end", "goal-task"].contains(key) || already || inFront && !typing
  }
  private func show<V: View>(_ key: String, _ view: V, keyable asked: Bool = false, size: CGSize? = nil) {
    let transient = ["block-end", "goal-task", "reminder"]
    let keyable = asked && Self.takesKeyboard(
      key, inFront: NSApplication.shared.isActive, typing: TypingKeys.isTyping,
      already: windows[key]?.isKeyWindow == true)
    let clear = makeRoom(for: key)
    let existing = windows[key]
    let was = existing?.frame ?? parked?.frame ?? folded
    let panel =
      existing
      ?? FloatingFocusPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
    panel.level = key == "shield" ? .screenSaver : .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let draggable = Self.draggable(key)
    panel.isMovableByWindowBackground = draggable
    (panel as? FloatingFocusPanel)?.draggable = draggable
    panel.hidesOnDeactivate = false
    // Hiding DoBear to get on with the work keeps the timer, and what it is time to start still shows.
    panel.canHide = !["widget", "start", "reminder"].contains(key)
    panel.isReleasedWhenClosed = false
    panel.hasShadow = false  // SwiftUI draws the card's own shadow; a window shadow goes stale on resize
    panel.isOpaque = false
    panel.backgroundColor = .clear
    let host = NSHostingView(rootView: view.doBearAppearance().environmentObject(env).environmentObject(env.store))
    panel.contentView = host
    panel.setContentSize(size ?? host.fittingSize)
    panel.invalidateShadow()
    var source: CGRect?
    if key == "widget", let session = env.engine.session {
      // Out of the tile it was started from, also when the widget was already open (idle, or hidden then shown).
      source = FocusLaunchSource.take(blockId: session.blockId, taskId: session.taskId)
    }
    // Out of the bear.
    if key == "widget", existing == nil, source == nil, parked == nil, folded != nil { source = DeskBear.shared.pocket }
    if key == "widget" {
      (panel as? FloatingFocusPanel)?.onMoved = { [weak panel] in
        FocusWidgetPosition.chosen = NSPoint(x: $0.x, y: $0.y + (panel?.frame.height ?? 0))
      }
      let last = was ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
      (panel as? FloatingFocusPanel)?.place = { FocusWidgetPosition.frame($0, near: last) }
      (panel as? FloatingFocusPanel)?.settle()
    } else if key == "start" {
      placeStart(panel)
    } else if existing == nil {
      if transient.contains(key), let screen = NSApp.mainWindow?.screen ?? NSScreen.main {
        let visible = screen.visibleFrame
        // The top right corner of the screen, whatever is under it: a card that moves about is harder to spot.
        panel.setFrameTopLeftPoint(NSPoint(x: visible.maxX - panel.frame.width - 12, y: visible.maxY - 12))
      } else {
        panel.center()
      }
    }
    windows[key] = panel
    if key == "widget" { folded = nil; parked = nil }
    if key == "block-end" || key == "reminder" {
      DispatchQueue.main.asyncAfter(deadline: .now() + (key == "reminder" ? 120 : 300)) { [weak self, weak panel] in
        guard let self, let panel, self.windows[key] === panel else { return }
        self.close(key)
      }
    }
    guard clear else { return }
    guard let source else {
      if keyable { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
      return
    }
    // Grow out of the tile the session started from: the window travels from the tile's centre to its spot
    // while the card scales up from the tile's size.
    let target = panel.frame
    let screens = FocusLaunchSource.screens
    // Between displays it only fades in.
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !DS.motionEnabled
      || FocusLaunchGeometry.screen(for: source, in: screens) != FocusLaunchGeometry.screen(for: target, in: screens)
    panel.alphaValue = 0
    if reduceMotion { panel.setFrame(target, display: false) }
    if !reduceMotion { panel.setFrame(FocusLaunchSource.startFrame(from: source, size: target.size, inset: Self.widgetInset), display: false) }
    panel.orderFrontRegardless()
    if !reduceMotion {
      host.wantsLayer = true
      if let layer = host.layer {
        let s = max(0.2, min(1, max(source.width / target.width, source.height / target.height)))
        let w = target.width, h = target.height
        var t = CATransform3DMakeTranslation(w / 2, h / 2, 0)
        t = CATransform3DScale(t, s, s, 1)
        t = CATransform3DTranslate(t, -w / 2, -h / 2, 0)
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: t)
        anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        anim.duration = 0.4
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
        layer.add(anim, forKey: "grow")
      }
    }
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = reduceMotion ? 0.15 : 0.4
      ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
      if !reduceMotion { panel.animator().setFrame(target, display: true) }
      panel.animator().alphaValue = 1
    }
  }
  func capture() {
    if let window = windows["capture"] {
      if makeRoom(for: "capture") { window.makeKeyAndOrderFront(nil) }
      return
    }
    show(
      "capture",
      QuickCaptureView()
        .padding(18).frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
        .padding(24), keyable: true)
  }
  /// The Start focus window above whatever app is in front. DoBear itself stays where it is, so closing it leaves the
  /// person in their app. Without `typing` it waits for a click instead of taking the keyboard.
  func start(typing: Bool) {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    show(
      "start",
      FocusStartSheet(close: { self.close("start") }, typing: typing)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
        .padding(Self.widgetInset), keyable: typing)
  }
  private func placeStart(_ panel: NSPanel) {
    guard let screen = FocusLaunchGeometry.screen(under: NSEvent.mouseLocation, in: FocusLaunchSource.screens) else { return panel.center() }
    let first = FocusLaunchGeometry.centred(panel.frame.size, visible: screen.visibleFrame, inset: Self.widgetInset)
    (panel as? FloatingFocusPanel)?.place = { FocusLaunchGeometry.hung($0, from: first, visible: screen.visibleFrame, inset: Self.widgetInset) }
    (panel as? FloatingFocusPanel)?.settle()
  }
  /// Opening a notification brings all of DoBear forward. Puts the person's own app back in front, under the start window.
  func handBack(to app: NSRunningApplication) {
    Task { [weak self] in
      for wait in [0, 250, 450] {
        try? await Task.sleep(for: .milliseconds(wait))
        guard NSApplication.shared.isActive else { continue }
        FrontApps.bring(app)
        try? await Task.sleep(for: .milliseconds(200))
        if let start = self?.windows["start"], start.isVisible { start.makeKeyAndOrderFront(nil) }
        return
      }
    }
  }
  func toggleWidget() {
    if windows["widget"]?.isVisible == true {
      if foldWidget() { return }
      mini.toggle()
    }
    widget()
  }
  /// Shrinks the timer into the desktop bear. False when there is no bear to take it, or no timer open.
  @discardableResult func foldWidget(unlessPointed: Bool = false) -> Bool {
    guard env.store.settings.focus.bearTakesTimer, let bear = DeskBear.shared.pocket, let panel = windows["widget"], panel.isVisible,
      !unlessPointed || !panel.frame.contains(NSEvent.mouseLocation) else { return false }
    windows["widget"] = nil
    mini = false
    folded = panel.frame
    (panel as? FloatingFocusPanel)?.place = nil
    panel.ignoresMouseEvents = true
    let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !DS.motionEnabled
    let size = panel.frame.size, scale = max(0.12, bear.width / size.width)
    if !still, let layer = panel.contentView?.layer {
      let anim = CABasicAnimation(keyPath: "transform")
      anim.toValue = NSValue(caTransform3D: Self.shrunk(size, scale))
      anim.duration = Self.foldTime
      anim.timingFunction = CAMediaTimingFunction(name: .easeIn)
      anim.fillMode = .forwards
      anim.isRemovedOnCompletion = false
      layer.add(anim, forKey: "fold")
    }
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = still ? 0.15 : Self.foldTime
      ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
      if !still { panel.animator().setFrame(CGRect(x: bear.midX - size.width / 2, y: bear.midY - size.height / 2, width: size.width, height: size.height), display: true) }
      panel.animator().alphaValue = still ? 0 : 0.25
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + (still ? 0.15 : Self.foldTime)) {
      panel.orderOut(nil)
      panel.contentView = nil
      panel.close()
      DeskBear.shared.timerFolded()
    }
    return true
  }
  private static let foldTime = 0.38
  private static func shrunk(_ size: CGSize, _ s: CGFloat) -> CATransform3D {
    let t = CATransform3DScale(CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0), s, s, 1)
    return CATransform3DTranslate(t, -size.width / 2, -size.height / 2, 0)
  }
  func widget() {
    if windows["shield"] != nil || windows["capture"] != nil {
      // It comes back when that closes.
      if parked == nil, env.engine.session != nil { parked = (folded ?? windows["widget"]?.frame, false) }
      return
    }
    DeskBear.shared.timerOpened(byOwner: parked == nil)
    show(
      "widget",
      FocusWidget(engine: env.engine, mini: mini, toggle: { self.toggleWidget() }, hide: { self.close("widget") })
        .padding(Self.widgetInset))
  }
  /// Transparent margin around the widget card inside its panel (room for the card's shadow).
  static let widgetInset: CGFloat = 24
  func shield(name: String, id: String, unlock: Bool) {
    let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 900, height: 600)
    show(
      "shield",
      ShieldView(
        engine: env.engine, name: name, unlock: unlock, taskBlocked: env.engine.blocker.isTaskBlocked(id),
        back: {
          self.close("shield")
          self.env.engine.blocker.leave(id)
        },
        allow: {
          if self.env.engine.blocker.unlock(id) {
            self.close("shield")
            Self.open(id)
          }
        }
      ).frame(width: screen.width * 0.94, height: screen.height * 0.9).background(
        Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous)), keyable: true)
  }
  /// Brings an app to the front as a click in the Dock does, with a window even if its last one was closed. macOS
  /// ignores a plain `activate` from an app that isn't in front itself, and the shield is only a floating panel.
  static func open(_ id: String) {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
    running?.unhide()
    guard let url = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
    let how = NSWorkspace.OpenConfiguration()
    how.activates = true
    how.addsToRecentItems = false
    NSWorkspace.shared.openApplication(at: url, configuration: how)
  }
  func reminder(_ block: Block) {
    // The notification itself has already shown.
    guard env.engine.session == nil, windows["shield"] == nil, windows["result"] == nil, windows["start"] == nil else { return }
    show(
      "reminder",
      BlockReminder(
        block: block,
        start: {
          self.close("reminder")
          self.env.startFocus(block: block)
        }, dismiss: { self.close("reminder") }
      ))
  }
  /// One ask per block end: no panel when the block is ticked, the task is done, or a session's result card already
  /// asked (`EndOfBlock.needsPrompt`), and never while that result card is showing.
  func checkEndedBlocks(since: Date, now: Date) {
    // One block often ends as the next starts. Its question waits for the start window.
    if windows["start"] != nil { endedSince = endedSince ?? since; return }
    let since = endedSince ?? since
    endedSince = nil
    guard env.engine.session == nil, windows["block-end"] == nil, windows["result"] == nil, windows["shield"] == nil else { return }
    guard let block = EndOfBlockFlow.endedBlock(env: env, since: since, now: now), let id = block.taskId else { return }
    show("block-end", BlockEndPrompt(taskID: id, blockID: block.id, close: { self.close("block-end") }),
         keyable: true)
  }

  /// Q2: a goal block with no task asks once when it starts (non-modal, like "Block ended").
  func checkGoalBlockPrompt(now: Date) {
    guard env.engine.session == nil, windows["start"] == nil, windows["goal-task"] == nil, windows["block-end"] == nil, windows["result"] == nil, windows["shield"] == nil,
          let block = GoalBlockPrompt.due(blocks: env.store.blocks, now: now) else { return }
    show("goal-task", GoalBlockTaskPrompt(blockID: block.id, close: { self.close("goal-task") }), keyable: true)
  }

  func result(_ session: FocusSession, score: FocusScore, details: Bool = false) {
    let before = windows["result"]?.frame
    show(
      "result",
      SessionResult(
        session: session, score: score,
        feedback: { agreed in
          self.env.store.mutate { data in
            if let i = data.sessions.firstIndex(where: { $0.id == session.id }) {
              data.sessions[i].score?.userAgreed = agreed
              data.sessions[i].updatedAt = AppClock.now
            }
          }
          self.close("result")
        }, close: { self.close("result") },
        rating: SessionQualityRating.current(sessionId: session.id, in: env.store.data.feedbackList),
        // No stars at all when feedback is turned off; the save re-checks in case Settings changed meanwhile.
        rate: SessionQualityRating.allowed(env.store.settings.feedbackMode)
          ? { value in
            let mode = self.env.store.settings.feedbackMode
            guard SessionQualityRating.allowed(mode) else { return }
            self.env.store.mutate { data in
              // As saved, with the note typed on the card.
              let session = data.sessions.first { $0.id == session.id } ?? session
              SessionQualityRating.rate(
                value, session: session, titleKey: TitleKey.make(session.title), mode: mode, to: &data.feedbackList,
                calendar: AppCalendar.current, now: AppClock.now)
            }
          } : nil,
        extra: AnyView(SessionKindRow(session: session, store: env.store)),
        next: AnyView(SessionNextStepRow(session: session, close: { self.close("result") })),
        details: details, showDetails: { self.result(session, score: score, details: true) }).padding(24), keyable: true)
    // Grown for the details: the top stays put, unless the card would leave the screen.
    if let before, let panel = windows["result"] {
      let floor = (panel.screen ?? NSScreen.main)?.visibleFrame.minY ?? 0
      panel.setFrameOrigin(NSPoint(x: before.minX, y: max(floor, before.maxY - panel.frame.height)))
    }
  }
}

extension Theme {
  /// Timer ring during pomodoro breaks.
  static let breakRing = Color(hex: 0x2FD08C)
}

extension FocusEngine {
  /// Pomodoro sessions count down the current phase; continuous sessions the whole session.
  var clockText: String {
    let seconds = max(0, Int(ceil(phase == nil ? remaining : phaseRemaining)))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }
  var fraction: Double {
    guard let session else { return 0 }
    if let phase { return 1 - phaseRemaining / max(1, phase.length) }
    return 1 - remaining / FocusEngine.plannedSeconds(session)
  }
  /// "Focus 2/4", "Break", "Long break"; nil for continuous sessions.
  var phaseLabel: String? {
    guard let phase, let p = session?.pomodoro else { return nil }
    switch phase.kind {
    case .work: return "Focus \(phase.round)/\(max(1, p.rounds))"
    case .shortBreak: return "Break"
    case .longBreak: return "Long break"
    }
  }
  var ringColor: Color { phase?.isBreak == true ? Theme.breakRing : Theme.timerRing }
}

struct TimerRing: View {
  var fraction: Double
  var color: Color = Theme.timerRing
  var lineWidth: CGFloat = 4
  var body: some View {
    Ring(fraction: fraction, color: color, track: Theme.surface3, lineWidth: lineWidth)
  }
}

/// Floating timer (02-focus `.widget`): dark glass card, ring, goal and title, big tabular time.
struct FocusWidget: View {
  @ObservedObject var engine: FocusEngine
  @EnvironmentObject var env: AppEnvironment
  let mini: Bool
  let toggle: () -> Void
  /// Hides the widget; the session keeps running (menu bar timer, ⌥-hotkey or Start focus bring it back).
  var hide: () -> Void = {}
  var body: some View {
    Group {
      if mini {
        Button(action: toggle) {
          HStack(spacing: 9) {
            FocusBear(pose: pose, size: 28)
            if let session = engine.session {
              // The widest time this session can show, so the pill never changes size.
              Text(session.plannedMinutes >= 100 ? "000:00" : "00:00").hidden()
                .overlay(alignment: .leading) { Text(engine.clockText).fixedSize() }
                .font(Theme.Font.number(16)).foregroundStyle(engine.isPaused ? Theme.muted : Theme.ink)
              TimerRing(fraction: engine.fraction, color: engine.ringColor, lineWidth: 3).frame(width: 18, height: 18)
            } else {
              Text("Focus").font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
            }
          }
          .padding(.leading, 8).padding(.trailing, 14).frame(height: 44)
          .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line2))
          .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
        }
        .buttonStyle(RowButtonStyle(radius: 18, hoverFill: .clear, pressScale: 0.96))
        .accessibilityLabel(engine.session == nil ? "Expand timer" : "Expand timer, " + engine.clockText + " left")
      } else {
        let session = engine.session
        let elapsed = engine.elapsed()
        ExpandedFocusWidget(
          title: session.map { env.store.liveTitle(taskId: $0.taskId, fallback: $0.title) } ?? env.nextBlock?.title ?? "No task",
          goal: env.store.goal(session?.goalId ?? env.nextBlock?.goalId),
          seconds: session.map { Int($0.pomodoro?.workSeconds(elapsed: elapsed) ?? elapsed) },
          quality: Analytics.focusScore(spans: engine.tracker.spans).score,
          clock: session == nil ? nil : engine.clockText,
          ofMinutes: session.map { s in
            engine.phase.map { max(1, Int(($0.length / 60).rounded())) } ?? max(1, s.plannedMinutes)
          },
          blockerOn: session.map { $0.blocking != .off } ?? false,
          sound: session.flatMap { $0.sound == .off ? nil : $0.sound.label },
          blockedApps: session.map { $0.blocking == .off ? [] : $0.blockedApps } ?? [],
          blockedSites: session.map { $0.blocking == .off ? 0 : $0.blockedDomains.count } ?? 0,
          pose: pose,
          undo: session.flatMap { env.startedNext == $0.id ? { env.undoStartedNext() } : nil }
        ) {
          HStack(spacing: 8) {
            if let session = engine.session {
              Text(engine.phaseLabel ?? "Focus")
                .font(Theme.Font.number(12, .medium)).foregroundStyle(Theme.muted)
                .accessibilityLabel("Time remaining " + engine.clockText)
              Spacer()
              round(engine.isPaused ? "play.fill" : "pause.fill", engine.isPaused ? "Resume" : "Pause") {
                engine.isPaused ? engine.resume() : engine.pause()
              }
              if engine.phase != nil { round("arrow.counterclockwise", "Restart this round") { engine.restartRound() } }
              if !session.locked {
                round("checkmark", session.subtaskId != nil ? "Complete part" : session.taskId != nil ? "Complete task" : session.blockId != nil ? "Complete block" : "Finish timer") {
                  finishWork(session)
                }
              }
              round("arrow.down.right.and.arrow.up.left", "Minimise", action: toggle)
              round("xmark", "Hide timer", action: hide)
            } else {
              Text(env.upNext?.line ?? "No blocks left today")
                .font(Theme.Font.body).foregroundStyle(Theme.muted)
              Spacer()
              round("arrow.down.right.and.arrow.up.left", "Minimise", action: toggle)
              round("xmark", "Hide timer", action: hide)
            }
          }
        }

      }
    }
  }
  private var pose: FocusBear.Pose { engine.session == nil ? .ready : engine.isPaused ? .paused : .running }
  private func finishWork(_ session: FocusSession) {
    guard engine.session?.id == session.id, !session.locked else { return }
    let store = env.store
    switch FocusEngine.checkmarkTarget(session, blocks: store.blocks, tasks: store.tasks) {
    case .task(let id):
      if let task = store.task(id) { Actions.setDone(true, task: task, store: store) }
    case .part(let id, let part):
      Actions.setPartDone(true, taskId: id, partId: part, store: store)
    case .block(let id):
      if let block = store.blocks.first(where: { $0.id == id }) {
        Actions.setDone(true, block: block, env: env)
      }
    case .timer:
      engine.complete()
      return
    }
    if engine.session?.id == session.id { engine.complete() }
    env.mirror([])
  }

  private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ink2)
        .frame(width: 28, height: 28)
        .background(Theme.hover, in: Circle())
    }
    .buttonStyle(RowButtonStyle(radius: 14, hoverFill: Theme.hover, pressScale: 0.92))
    .accessibilityLabel(label).help(label)
  }
}


struct ExpandedFocusWidget<Controls: View>: View {
  let title: String
  let goal: Goal?
  let seconds: Int?
  let quality: Int?
  /// Big countdown (e.g. "12:30"); falls back to the focused time when nil.
  var clock: String? = nil
  /// Planned block or pomodoro round length, shown as "of N min".
  var ofMinutes: Int? = nil
  var blockerOn = false
  var sound: String? = nil
  /// Blocked apps (bundle ids) and site count, shown as icons next to "Blocker on".
  var blockedApps: [String] = []
  var blockedSites = 0
  var pose = FocusBear.Pose.ready
  /// Set for a few seconds after "Start next": cancels the session without crediting time.
  var undo: (() -> Void)? = nil
  @ViewBuilder let controls: () -> Controls

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        FocusBear(pose: pose, size: 44)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(seconds == nil ? Theme.Font.heading : Theme.Font.uiStrong).lineLimit(seconds == nil ? 2 : 1).help(title)
          if let seconds {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(clock ?? String(format: "%d:%02d", seconds / 60, seconds % 60)).font(Theme.Font.number(30))
                .foregroundStyle(pose == .paused ? Theme.muted : Theme.ink)
              if let ofMinutes { Text("of " + TimeFormat.duration(minutes: ofMinutes)).font(Theme.Font.caption).foregroundStyle(Theme.muted) }
            }
          }
        }
        Spacer(minLength: 0)
        if Defaults.showFocusScore, seconds != nil {
          VStack(alignment: .trailing, spacing: 2) {
            Text(quality.map { "\($0)%" } ?? "–").font(Theme.Font.number(24))
              .foregroundStyle(quality == nil ? Theme.muted : Theme.okText)
            Text(quality == nil ? "No score" : "Focus quality").font(Theme.Font.caption).foregroundStyle(Theme.muted)
          }
        }
      }
      if let seconds {
        HStack(spacing: 6) {
          if let undo {
            Text("Started " + title).font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer(minLength: 8)
            Button("Undo", action: undo).buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          } else {
            if let goal {
              GoalDot(color: Theme.goal(goal.colorIndex).solid, size: 8)
              Text(goal.title).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(TimeFormat.duration(minutes: seconds / 60) + " focused").monospacedDigit().fixedSize()
          }
        }
        .font(Theme.Font.caption).foregroundStyle(Theme.muted)
        // One height for both, so the card never jumps when Undo goes away.
        .frame(height: 26)
        if blockerOn || sound != nil {
          HStack(spacing: 6) {
            Text([blockerOn ? "Blocker on" : nil, sound].compactMap { $0 }.joined(separator: " · "))
              .font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
            if blockerOn && (!blockedApps.isEmpty || blockedSites > 0) {
              BlockIconStrip(apps: blockedApps, sites: blockedSites, max: 5)
            }
          }
        }
        Hairline()
      }
      controls()
    }
    .padding(.horizontal, 16).padding(.vertical, 14)
    .frame(width: 312)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.widget, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.widget, style: .continuous).strokeBorder(Theme.line2))
    .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
  }
}

/// The shield shown over a blocked app (02-focus `.shield`). A locked session offers no way out.
struct ShieldView: View {
  @ObservedObject var engine: FocusEngine
  let name: String, unlock: Bool
  var taskBlocked = false
  let back: () -> Void, allow: () -> Void
  var body: some View {
    let locked = engine.session?.locked == true
    let minutes = max(1, Int(ceil(engine.remaining / 60)))
    VStack(spacing: 10) {
      BrandHeader("DoBear Blocker")
      Text(name + " is blocked").font(Theme.Font.heading).foregroundStyle(Theme.ink).padding(.top, 4)
      Text(taskBlocked ? "Blocked by a DoBear rule" :
        (locked ? "Locked. " : "") + TimeFormat.duration(minutes: minutes) + " left in " + (engine.session?.title ?? "focus"))
        .font(Theme.Font.number(13, .regular)).foregroundStyle(Theme.muted)
      HStack(spacing: 8) {
        Button("Back to work", action: back).buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
        if unlock && !locked { Button("Unlock for 5 min", action: allow).buttonStyle(.ds(.secondary)) }
      }
      .padding(.top, 6)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Session result (02-focus `.done`): score ring, verdict, stacked bar, per-category apps.
struct SessionResult: View {
  let session: FocusSession, score: FocusScore
  /// Thumbs: agree or disagree with the score, then close (unchanged behaviour).
  let feedback: (Bool) -> Void, close: () -> Void
  /// Optional 1–5 rating, saved as the session's feedback; never required, never closes the card.
  var rating: Int? = nil
  var rate: ((Int?) -> Void)? = nil
  /// Goal-kind row (Active/Passive, Learned); renders nothing for standard goals.
  var extra: AnyView? = nil
  /// What next for a task session: Done · More time · Start next (`SessionNextStepRow`).
  var next: AnyView? = nil
  var details = false
  var showDetails: (() -> Void)? = nil
  static func duration(_ seconds: Double) -> String {
    seconds < 60 ? "\(max(0, Int(seconds))) sec" : TimeFormat.duration(minutes: Int(seconds / 60))
  }
  /// Time worked: no pauses, no Pomodoro breaks.
  static func focused(_ session: FocusSession) -> Double {
    var s = session
    s.credited = nil
    return TimeCredit.workSeconds(s)
  }
  var body: some View {
    let away = score.idleSeconds + score.unknownSeconds
    let total = Self.focused(session)
    let shares = MinuteShares.split([score.onPlanSeconds, score.offPlanSeconds, score.idleSeconds, score.unknownSeconds])
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        FocusBear(pose: .done, size: 40)
        VStack(alignment: .leading, spacing: 2) {
          Text(session.title).font(Theme.Font.heading).lineLimit(2)
            .accessibilityAddTraits(.isHeader)
          if session.pausedSeconds >= 1 {
            Text("Paused " + Self.duration(session.pausedSeconds)).font(Theme.Font.caption).foregroundStyle(Theme.muted)
          }
        }
        Spacer()
        Text(Self.duration(total)).font(Theme.Font.number(26)).fixedSize()
          .modifier(FocusArrival(sessionID: session.id))
          .accessibilityLabel("Focused for " + Self.spokenDuration(total))
        IconButton("xmark", label: "Close", size: 28, tint: Theme.muted, action: close)
      }
      .background { Button("", action: close).keyboardShortcut(.cancelAction).opacity(0).allowsHitTesting(false).accessibilityHidden(true) }
      Hairline().padding(.vertical, 12)
      if Defaults.showFocusScore { HStack(spacing: 12) {
        ZStack {
          Ring(fraction: Double(score.score ?? 0) / 100, color: Theme.ok, track: Theme.surface3, lineWidth: 6)
          Text(score.score.map(String.init) ?? "–").font(Theme.Font.number(22, .bold))
        }
        .frame(width: 52, height: 52)
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(score.score == nil ? "No score" : "Focus quality").font(Theme.Font.section)
          if score.score != nil { Text(score.verdict).font(Theme.Font.caption).foregroundStyle(Theme.muted) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.score.map { "Focus quality \($0) percent. \(score.verdict)" } ?? "No focus score")
        Spacer()
        HStack(spacing: 4) {
          IconButton("hand.thumbsup", label: "Score is right", size: 28, tint: Theme.faint) { feedback(true) }
          IconButton("hand.thumbsdown", label: "Score is wrong", size: 28, tint: Theme.faint) { feedback(false) }
        }
      } }
      // Only what DoBear could tell from the apps used: nothing to show without On-plan apps, blocked apps or idle time.
      if shares[0] + shares[1] + shares[2] > 0 {
        StackedBar(
          segments: [(score.onPlanSeconds, Theme.ok), (score.offPlanSeconds, Theme.warn), (away, Theme.surface3)],
          height: 10, gap: 2, track: .clear
        )
        .accessibilityHidden(true)
        .padding(.top, Defaults.showFocusScore ? 16 : 4).padding(.bottom, 4)
        if shares[0] > 0 { row(Theme.ok, "On task", shares[0]) }
        if shares[1] > 0 { row(Theme.warn, "Distracted", shares[1]) }
        if shares[2] > 0 { row(Theme.surface3, "Idle", shares[2]) }
        if shares[3] > 0 { row(Theme.surface3, "Other apps", shares[3]) }
      }
      if let rate { SessionRatingRow(initial: rating, rate: rate).padding(.top, 8) }
      if let extra { extra.padding(.top, 8) }
      SessionNoteFooter(session: session, details: details, showDetails: showDetails).padding(.top, 10)
      if let next { next.padding(.top, 14) }
    }
    .padding(18)
    .frame(width: 460)
    .surface(radius: Theme.Radius.card)
    .doBearAppearance()
  }
  private func row(_ color: Color, _ title: String, _ minutes: Int) -> some View {
    HStack(spacing: 10) {
      Circle().fill(color).frame(width: 8, height: 8)
      Text(title).font(Theme.Font.ui)
      Spacer()
      Text(TimeFormat.duration(minutes: minutes)).font(Theme.Font.number(13, .regular)).foregroundStyle(Theme.muted)
    }
    .padding(.vertical, 7)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(title), \(Self.spokenDuration(Double(minutes) * 60))")
  }
  static func spokenDuration(_ seconds: Double) -> String {
    let m = Int(seconds / 60)
    if m == 0 { return "\(max(0, Int(seconds))) seconds" }
    let mins = "\(m % 60) minute\(m % 60 == 1 ? "" : "s")"
    return m >= 60 ? "\(m / 60) hour\(m / 60 == 1 ? "" : "s") \(mins)" : mins
  }
}

/// Optional 1–5 rating on the result card. Click a star to rate, click the same star again to clear.
/// VoiceOver sees one adjustable control (swipe up/down to change).
struct SessionRatingRow: View {
  let rate: (Int?) -> Void
  @State private var value: Int?
  @State private var hover: Int?
  init(initial: Int?, rate: @escaping (Int?) -> Void) {
    self.rate = rate
    _value = State(initialValue: initial)
  }
  var body: some View {
    HStack(spacing: 10) {
      Text("Your rating").font(Theme.Font.ui).foregroundStyle(Theme.ink2)
      Spacer()
      HStack(spacing: 2) {
        ForEach(Array(SessionQualityRating.range), id: \.self) { n in
          let lit = n <= (hover ?? value ?? 0)
          Button { set(value == n ? nil : n) } label: {
            Image(systemName: lit ? "star.fill" : "star")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(lit ? Theme.ink2 : Theme.faint)
              .frame(width: 26, height: 26).contentShape(Rectangle())
          }
          .buttonStyle(RowButtonStyle(radius: 6, pressScale: 0.92))
          .onHover { hover = $0 ? n : (hover == n ? nil : hover) }
          .help(value == n ? "Clear rating" : "Rate \(n) of 5")
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Your rating")
      .accessibilityValue(SessionQualityRating.accessibilityValue(value))
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: set(min(5, (value ?? 0) + 1))
        case .decrement: set((value ?? 1) <= 1 ? nil : (value ?? 1) - 1)
        @unknown default: break
        }
      }
    }
  }
  private func set(_ n: Int?) {
    value = n
    rate(n)
  }
}

/// Block-start reminder panel.
struct BlockReminder: View {
  let block: Block
  let start: () -> Void
  let dismiss: () -> Void
  @EnvironmentObject var store: DataStore
  var body: some View {
    let left = Int((block.start.timeIntervalSince(AppClock.now) / 60).rounded(.up))
    PromptCard(title: block.title, close: dismiss) {
      Text(left > 0 ? "Starts in " + TimeFormat.duration(minutes: left) : "Starting now").font(Theme.Font.uiStrong)
      Text(CalendarTileTime.range(block.start, block.end)).font(Theme.Font.body).foregroundStyle(Theme.muted)
      PinnedNotes(block: block)
    } footer: {
      Button("Start focus", action: start).buttonStyle(.ds(.secondary, size: .small))
      Button(left > 0 ? "OK" : "I’m on it", action: dismiss).buttonStyle(.ds(.primary, size: .small)).keyboardShortcut(.defaultAction)
    }
    .doBearAppearance()
  }
}

extension String {
  func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
