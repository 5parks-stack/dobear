import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Drag-to-create on empty grid space

/// What the "create here" menu makes from a dragged range.
enum GridCreateAction { case task, event, protected, hold }

/// The live drag-to-create selection of one day column. Held in the column's @State but observed only by
/// `GridSelectionLayer`, so dragging redraws the selection rectangle without re-laying out the day (round-6 rule).
/// Before choosing what to make, its edges and middle can be dragged; the "create here" menu is drawn in the calendar
/// window itself (`CreateMenuOverlay`), so it never takes focus away from the calendar and stays usable while dragging.
@MainActor final class GridSelection: ObservableObject {
  struct Range: Equatable {
    var y0: CGFloat
    var y1: CGFloat
    var start: Date
    var end: Date
  }
  @Published private(set) var range: Range?
  @Published private(set) var menuOpen = false
  /// Esc during a live drag: ignore the rest of that drag.
  private var cancelled = false
  nonisolated(unsafe) private var monitor: Any?
  /// The range when an edge or move drag began.
  private var adjustBase: Range?

  /// Snapshot harness only: draw the menu inline in the column and open it on this range when the column appears.
  static var inlineMenu = false
  static var preset: DateInterval?

  func update(_ r: Range) {
    guard !cancelled else { return }
    if menuOpen { menuOpen = false }
    if range != r { range = r }
    installEsc()
    CreateMenuHost.shared.activate(self)
  }
  /// Mouse-up: show the menu at the selection.
  func commit() {
    if cancelled {
      cancelled = false
      return
    }
    guard range != nil else { return }
    menuOpen = true
  }
  func open(_ r: Range) {
    range = r
    menuOpen = true
    installEsc()
    CreateMenuHost.shared.activate(self)
  }
  func clear() {
    if range != nil { range = nil }
    if menuOpen { menuOpen = false }
    adjustBase = nil
    removeEsc()
    CreateMenuHost.shared.resign(self)
  }

  /// Drag an edge (resize) or the middle (move), snapped exactly like task blocks.
  func adjust(_ edge: GridSelectionSnap.Edge, by dy: CGFloat, geometry g: GridSelectionGeometry) {
    guard let current = range else { return }
    if menuOpen { menuOpen = false }
    let base = adjustBase ?? current
    adjustBase = base
    let f = NSEvent.modifierFlags
    let r = GridSelectionSnap.adjust(start: g.minute(base.start), end: g.minute(base.end), edge: edge,
                                     by: Double(dy / g.hourHeight * 60), totalMinutes: g.totalMinutes,
                                     free: f.contains(.command), precise: f.contains(.command) || f.contains(.option))
    let start = g.date(r.start), end = g.date(r.end)
    guard end > start else { return }
    let next = Range(y0: g.y(start), y1: g.y(end), start: start, end: end)
    if range != next { range = next }
  }
  /// Drag released: the menu opens again at the new time.
  func endAdjust() {
    adjustBase = nil
    if range != nil { menuOpen = true }
  }

  private func installEsc() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.keyCode == 53, self.range != nil else { return event }
      // Mid-drag: drop the selection and swallow the rest of the gesture.
      if NSEvent.pressedMouseButtons & 1 != 0 { self.cancelled = true }
      self.clear()
      return nil
    }
  }
  private func removeEsc() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
  deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

/// The one open "create here" menu across all day columns: which selection it belongs to, where that selection and
/// the menu are on screen, and what picking does. A click anywhere outside both closes it.
@MainActor final class CreateMenuHost: ObservableObject {
  static let shared = CreateMenuHost()
  struct Request: Equatable {
    var frame: CGRect          // the selection, in window (.global) coordinates
    var interval: DateInterval
  }
  @Published private(set) var request: Request?
  private(set) weak var selection: GridSelection?
  var pick: ((GridCreateAction, DateInterval) -> Void)?
  /// The menu's own frame (window coordinates), for outside-click checks.
  var menuFrame: CGRect = .zero
  private var clickMonitor: Any?

  func activate(_ s: GridSelection) {
    if let old = selection, old !== s { old.clear() }
    selection = s
    installClickMonitor()
  }
  func resign(_ s: GridSelection) {
    guard selection === s else { return }
    selection = nil
    if request != nil { request = nil }
    removeClickMonitor()
  }
  /// The selection's layer reports where it is and whether its menu should show.
  func show(_ r: Request?, for s: GridSelection, pick: @escaping (GridCreateAction, DateInterval) -> Void) {
    guard selection === s else { return }
    self.pick = pick
    if request != r { request = r }
  }
  func choose(_ action: GridCreateAction) {
    guard let r = request else { return }
    let pick = self.pick
    selection?.clear()
    pick?(action, r.interval)
  }

  private func installClickMonitor() {
    guard clickMonitor == nil else { return }
    clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      guard let self, let window = event.window, let content = window.contentView else { return event }
      // Window points (bottom-left origin) → SwiftUI global (top-left origin).
      let p = CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
      let onSelection = self.request.map { $0.frame.insetBy(dx: -4, dy: -6).contains(p) } ?? false
      let onMenu = self.request != nil && self.menuFrame.insetBy(dx: -4, dy: -4).contains(p)
      if !onSelection && !onMenu {
        // After this click is handled, so a double-click elsewhere can start a new selection.
        DispatchQueue.main.async { if !onSelection { self.selection?.clear() } }
      }
      return event
    }
  }
  private func removeClickMonitor() {
    if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    clickMonitor = nil
  }
}

/// Converts between a day column's minutes, dates and points.
struct GridSelectionGeometry {
  let dayStart: Date
  let hourHeight: CGFloat
  let totalMinutes: Int
  private func position(_ d: Date) -> Double {
    CalendarRange.gridMinutes(from: dayStart, to: d, calendar: AppCalendar.current)
  }
  func minute(_ d: Date) -> Int { Int(position(d).rounded()) }
  func date(_ m: Int) -> Date { CalendarRange.gridDate(m, from: dayStart, calendar: AppCalendar.current) }
  func y(_ d: Date) -> CGFloat { CGFloat(max(0, min(Double(totalMinutes), position(d)))) / 60 * hourHeight }
}

/// The dashed selection rectangle with its snapped times. Drag its top or bottom edge to change the length, or its
/// middle to move it; the menu (drawn by `CreateMenuOverlay`) follows it and reopens when the drag ends.
struct GridSelectionLayer: View {
  @ObservedObject var selection: GridSelection
  var geometry: GridSelectionGeometry? = nil
  let pick: (GridCreateAction, DateInterval) -> Void
  /// Snapshot harness: a second instance above the tiles draws only the inline menu.
  var menuOnly = false

  var body: some View {
    if menuOnly {
      if GridSelection.inlineMenu, selection.menuOpen, let r = selection.range {
        CreateHereMenu(interval: DateInterval(start: r.start, end: max(r.start, r.end))) { _ in }
          .floating(radius: 10)
          .fixedSize()
          .padding(.trailing, 12).padding(.top, r.y0)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      }
    } else if let r = selection.range {
      let interval = DateInterval(start: r.start, end: max(r.start, r.end))
      VStack(spacing: 0) {
        Color.clear.frame(height: max(0, r.y0)).allowsHitTesting(false)
        rect(r)
          .frame(height: max(10, r.y1 - r.y0))
          .overlay { if let geometry { handles(geometry) } }
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            report(frame: frame, interval: interval)
          }
          .onChange(of: selection.menuOpen) { report(frame: nil, interval: interval) }
          .onChange(of: interval) { report(frame: nil, interval: interval) }
        Spacer(minLength: 0).allowsHitTesting(false)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
  }

  @State private var lastFrame: CGRect = .zero
  private func report(frame: CGRect?, interval: DateInterval) {
    if let frame { lastFrame = frame }
    let show = selection.menuOpen && !GridSelection.inlineMenu
    CreateMenuHost.shared.show(show ? .init(frame: frame ?? lastFrame, interval: interval) : nil, for: selection, pick: pick)
  }

  /// Edge strips resize, the middle moves.
  private func handles(_ g: GridSelectionGeometry) -> some View {
    VStack(spacing: 0) {
      edge(.top, g).pointerStyle(.frameResize(position: .top))
      Color.clear.contentShape(Rectangle())
        .gesture(drag(.move, g))
        .pointerStyle(.grabIdle)
      edge(.bottom, g).pointerStyle(.frameResize(position: .bottom))
    }
    .accessibilityElement()
    .accessibilityLabel("Selected time. Drag the top or bottom edge to change it, or the middle to move it.")
  }
  private func edge(_ e: GridSelectionSnap.Edge, _ g: GridSelectionGeometry) -> some View {
    Color.clear.frame(height: 7).contentShape(Rectangle()).gesture(drag(e, g))
  }
  /// Measured in a stationary space (like tile resizing): the rectangle moves under the pointer as it changes.
  private func drag(_ e: GridSelectionSnap.Edge, _ g: GridSelectionGeometry) -> some Gesture {
    DragGesture(minimumDistance: 1, coordinateSpace: .global)
      .onChanged { v in selection.adjust(e, by: v.translation.height, geometry: g) }
      .onEnded { _ in selection.endAdjust() }
  }

  private func rect(_ r: GridSelection.Range) -> some View {
    let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    return shape.fill(Theme.ink.opacity(0.07))
      .overlay { shape.strokeBorder(Theme.ink2.opacity(0.55), style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])) }
      .overlay(alignment: r.y1 - r.y0 < 22 ? .leading : .topLeading) {
        Text(CalendarTileTime.range(r.start, r.end) + " · " + TimeFormat.duration(minutes: Int(r.end.timeIntervalSince(r.start) / 60)))
          .font(Theme.Font.number(11, .semibold)).foregroundStyle(Theme.ink2)
          .lineLimit(1).fixedSize()
          .padding(.horizontal, 8).padding(.top, r.y1 - r.y0 < 22 ? 0 : 5)
      }
      .padding(.horizontal, 3)
      .allowsHitTesting(false)
  }
}

/// "New task here", "New event here", "Protected time here".
struct CreateHereMenu: View {
  let interval: DateInterval
  let pick: (GridCreateAction) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(CalendarTileTime.range(interval.start, interval.end))
        .font(Theme.Font.number(11, .medium)).foregroundStyle(Theme.muted)
        .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 4)
      CreateHereRow(title: "New task here", symbol: "checklist") { pick(.task) }
      CreateHereRow(title: "New event here", symbol: "calendar") { pick(.event) }
      CreateHereRow(title: "Protected time here", symbol: "lock.shield") { pick(.protected) }
      CreateHereRow(title: "Hold time here", symbol: "hourglass") { pick(.hold) }
    }
    .padding(6)
    .frame(width: 210, alignment: .leading)
  }
}

private struct CreateHereRow: View {
  let title: String
  let symbol: String
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted).frame(width: 16)
        Text(title).font(Theme.Font.ui).foregroundStyle(Theme.ink)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8).frame(height: 28)
      .background(hovering ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
  }
}

@MainActor enum GridCreate {
  /// Opens the sheet for the picked action, after the popover has gone.
  static func open(_ action: GridCreateAction, _ interval: DateInterval) {
    DispatchQueue.main.async {
      let ws = Workspace.shared
      switch action {
      case .task: ws.newTask = NewTaskSeed(slot: interval)
      case .event: ws.newEvent = NewEventSeed(day: interval.start, start: interval.start, end: interval.end)
      case .protected: ws.newProtected = ProtectedSeed(start: interval.start, end: interval.end)
      case .hold: HoldActions.create(interval, env: AppEnvironment.shared)
      }
    }
  }
}

/// Draws the open "create here" menu beside its selection, inside the calendar window (no popover window, so the
/// calendar keeps focus and the selection can be dragged with the menu open). Sits to the right of the selection, or
/// to the left when there's no room.
struct CreateMenuOverlay: View {
  @ObservedObject var host = CreateMenuHost.shared
  @State private var size: CGSize = .zero
  var body: some View {
    GeometryReader { geo in
      if let r = host.request {
        let origin = geo.frame(in: .global).origin
        let local = r.frame.offsetBy(dx: -origin.x, dy: -origin.y)
        let right = local.maxX + 8
        let x = right + size.width <= geo.size.width - 8 ? right : max(8, local.minX - 8 - size.width)
        let y = min(max(8, local.minY), max(8, geo.size.height - size.height - 8))
        CreateHereMenu(interval: r.interval) { action in host.choose(action) }
          .floating(radius: 10)
          .fixedSize()
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
            size = f.size
            host.menuFrame = f
          }
          .offset(x: x, y: y)
          .transition(.opacity)
      }
    }
    .animation(DS.animation(Theme.Motion.snappy), value: host.request?.interval)
  }
}
