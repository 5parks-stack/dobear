import AppKit
import QuartzCore
import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Selection state

/// Multi-selection on the Day / 3-day / Week grid. Ids are calendar item ids: "b…" blocks, "w…" protected
/// windows, "e…" events. Observed only by the selection rings, the bar and the marquee, never by the day columns.
final class CalendarSelection: ObservableObject {
  static let shared = CalendarSelection()
  /// The coordinate space of the whole time grid (all day columns), scrolled content coordinates.
  static let space = "calendar-time-grid"
  @Published private(set) var ids: Set<String> = []

  func set(_ new: Set<String>) { if ids != new { ids = new } }
  func toggle(_ id: String) {
    var s = ids
    if s.contains(id) { s.remove(id) } else { s.insert(id) }
    set(s)
  }
  func add(_ id: String) { set(ids.union([id])) }
  func clear() { set([]) }
  func contains(_ id: String) -> Bool { ids.contains(id) }

  /// The selection id for a tile, or nil when it isn't selectable (coach proposals, removed previews).
  static func id(for item: CalendarItem) -> String? {
    switch item.kind {
    case .task, .meeting, .busy, .protectedWindow: item.id
    case .proposed, .removed: nil
    }
  }
}

/// Tile frames per visible day column, in `CalendarSelection.space`. Plain storage (not observed): written while
/// the columns lay out, read by the marquee and ⌘A.
final class CalendarTileRegistry {
  static let shared = CalendarTileRegistry()
  private struct Column {
    var origin: CGPoint = .zero
    var interval: DateInterval?
    var frames: [String: CGRect] = [:]
    var windows: Set<String> = []
  }
  private var columns: [Date: Column] = [:]

  func setOrigin(_ day: Date, _ origin: CGPoint) { columns[day, default: Column()].origin = origin }
  func setFrames(_ day: Date, frames: [String: CGRect], windows: Set<String>) {
    let changed = columns[day]?.frames != frames
    columns[day, default: Column()].frames = frames
    columns[day, default: Column()].windows = windows
    // Off-screen pills read these frames; tell them after this layout pass (never publish mid-render).
    if changed { DispatchQueue.main.async { GridViewport.shared.framesChanged() } }
  }
  /// One column's tile frames (column-local), protected windows excluded.
  func tiles(_ day: Date) -> [String: CGRect] {
    guard let c = columns[day] else { return [:] }
    return c.frames.filter { !c.windows.contains($0.key) }
  }
  func setInterval(_ day: Date, _ interval: DateInterval) { columns[day, default: Column()].interval = interval }
  func remove(_ day: Date) { columns[day] = nil }
  /// A tile's frame inside its own column.
  func localFrame(_ id: String) -> CGRect? {
    for c in columns.values { if let f = c.frames[id] { return f } }
    return nil
  }
  /// The visible columns' spans and origins, for placing group-drag ghosts.
  var gridColumns: [CalendarSelectionMath.GridColumn] {
    columns.values.compactMap { c in c.interval.map { .init(interval: $0, origin: c.origin) } }
  }
  /// Content y of the first visible hour (all columns share it).
  var gridTop: CGFloat? { columns.values.first?.origin.y }
  func origin(_ day: Date) -> CGPoint? { columns[day]?.origin }
  func keep(only days: Set<Date>) { columns = columns.filter { days.contains($0.key) } }

  /// Every selectable tile frame in grid coordinates.
  var frames: [String: CGRect] {
    var out: [String: CGRect] = [:]
    for c in columns.values {
      for (id, f) in c.frames { out[id] = f.offsetBy(dx: c.origin.x, dy: c.origin.y) }
    }
    return out
  }
  /// Protected windows: selected by the marquee only when fully enclosed.
  var windows: Set<String> { columns.values.reduce(into: Set<String>()) { $0.formUnion($1.windows) } }
}

/// What a drag on empty grid space does, fixed at its start.
final class GridDragMode {
  enum Mode { case marquee, create }
  var mode: Mode?
}

/// The live marquee rectangle (grid coordinates).
final class MarqueeState: ObservableObject {
  static let shared = MarqueeState()
  @Published var rect: CGRect?
  /// The selection before the drag, kept when ⌘ or ⇧ is held at the start.
  var base: Set<String> = []
}

extension MarqueeState {
  /// Draws the marquee from `anchor` to `point` (both content coordinates) and selects every tile it touches.
  func update(from anchor: CGPoint, to point: CGPoint) {
    let r = CalendarSelectionMath.rect(from: anchor, to: point)
    rect = r
    let registry = CalendarTileRegistry.shared
    let hits = CalendarSelectionMath.hits(rect: r, frames: registry.frames, containOnly: registry.windows)
    CalendarSelection.shared.set(base.union(hits))
  }
}

// MARK: - Group drag

/// Dragging one selected tile carries the whole selection. The members are snapshotted when the drag begins; the
/// live delta is set by the hovered day column (the same math the drop uses), so the ghosts show exactly where
/// the drop will land.
final class GroupDrag: ObservableObject {
  static let shared = GroupDrag()
  struct Member {
    let id: String
    let start: Date
    let end: Date
    /// Column-local tile x and width.
    let x: CGFloat
    let width: CGFloat
    let inset: CGFloat
    let title: String
    let goalIndex: Int
  }
  struct Delta: Equatable {
    var days: Int
    var minutes: Int
  }
  private(set) var members: [Member] = []
  /// The selection ids carried by this drag, snapshotted at its start. The drop moves exactly these, even if the
  /// live selection changes mid-drag.
  private(set) var ids: Set<String> = []
  /// Ids drawn hidden in place while the group is dragged (none for an ⌥ duplicate).
  @Published private(set) var hidden: Set<String> = []
  @Published private(set) var delta: Delta?
  var isActive: Bool { !members.isEmpty }

  func setDelta(_ d: Delta?) { if delta != d { delta = d } }
  func end() {
    members = []
    ids = []
    if !hidden.isEmpty { hidden = [] }
    setDelta(nil)
  }

  /// Starts a group drag when `anchor` (a selection id) is part of a multi-selection; otherwise clears any.
  @MainActor func begin(anchor: String, env: AppEnvironment) {
    end()
    guard let carried = CalendarSelectionMath.groupDragIds(anchor: anchor, selection: CalendarSelection.shared.ids)
    else { return }
    let r = CalendarSelectionActions.resolve(carried, env: env)
    let registry = CalendarTileRegistry.shared
    var out: [Member] = []
    for b in r.blocks {
      let window = b.kind == .protected
      let id = (window ? "w" : "b") + b.id.uuidString
      guard let f = registry.localFrame(id) else { continue }
      out.append(
        Member(
          id: id, start: b.start, end: b.end, x: f.minX, width: f.width, inset: window ? 0 : 1, title: b.title,
          goalIndex: env.store.goal(b.goalId)?.colorIndex ?? 7))
    }
    for e in r.events {
      let id = "e" + e.id
      guard let f = registry.localFrame(id) else { continue }
      out.append(Member(id: id, start: e.start, end: e.end, x: f.minX, width: f.width, inset: 1, title: e.title, goalIndex: 7))
    }
    guard out.contains(where: { $0.id == anchor }) else { return }
    members = out
    ids = carried
    if !NSEvent.modifierFlags.contains(.option) { hidden = Set(out.map(\.id)) }
  }
}

/// Ghosts of every member of a group drag at its prospective position, over the whole grid.
struct GroupDragLayer: View {
  @ObservedObject var group = GroupDrag.shared
  let hourHeight: CGFloat
  let calendar: Calendar
  var body: some View {
    if let d = group.delta, group.isActive {
      let columns = CalendarTileRegistry.shared.gridColumns
      ZStack(alignment: .topLeading) {
        ForEach(group.members, id: \.id) { m in
          let s = CalendarSelectionMath.shifted(start: m.start, end: m.end, days: d.days, minutes: d.minutes, calendar: calendar)
          if let f = CalendarSelectionMath.previewFrame(
            start: s.start, end: s.end, x: m.x, width: m.width, columns: columns, hourHeight: hourHeight, inset: m.inset)
          {
            ghost(m, start: s.start, end: s.end, height: f.height)
              .frame(width: f.width, height: f.height)
              .offset(x: f.minX, y: f.minY)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .allowsHitTesting(false)
      .transaction { $0.animation = nil }
    }
  }

  private func ghost(_ m: GroupDrag.Member, start: Date, end: Date, height: CGFloat) -> some View {
    let g = Theme.goal(m.goalIndex >= 0 ? m.goalIndex : 7)
    return HStack(alignment: .center, spacing: 6) {
      Text(m.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
      Spacer(minLength: 0)
      if height >= 16 {
        Text(CalendarTileTime.range(start, end)).font(Theme.Font.number(11, .medium)).fixedSize()
      }
    }
    .foregroundStyle(g.text)
    .padding(.horizontal, 8)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: height < 34 ? .leading : .topLeading)
    .padding(.top, height < 34 ? 0 : 4)
    .background(g.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .strokeBorder(g.solid, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
    }
  }
}

// MARK: - Off-screen indicators

/// The scrolled-into-view band of the grid, published for the small "↑ 2 earlier" / "↓ 1 later" pills only; the
/// grid itself never observes it.
final class GridViewport: ObservableObject {
  static let shared = GridViewport()
  /// Content y of the viewport's top, and the viewport's height.
  @Published private(set) var offset: CGFloat = 0
  @Published private(set) var height: CGFloat = 0
  /// Bumped when a column's tile frames change, so the pills recount without a scroll.
  @Published private(set) var framesRevision = 0
  func set(offset: CGFloat, height: CGFloat) {
    // Whole points: enough for counting, and it keeps a fast scroll from publishing every subpixel step.
    let o = offset.rounded(), h = height.rounded()
    if self.offset != o { self.offset = o }
    if self.height != h { self.height = h }
  }
  func framesChanged() { framesRevision &+= 1 }
}

/// A row of per-column pills pinned to the top or bottom edge of the time grid's viewport, counting the blocks and
/// events of each day scrolled out of view on that side. Clicking one scrolls to the nearest hidden item.
struct OffscreenIndicators: View {
  let days: [Date]
  let edge: VerticalEdge
  /// Height of the band a pill sits in, so it never covers a tile’s title or time.
  static let strip: CGFloat = 24
  @ObservedObject var viewport = GridViewport.shared
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    let _ = viewport.framesRevision
    HStack(spacing: 0) {
      Spacer(minLength: 0).frame(width: CalendarView.gutter)
      ForEach(days, id: \.self) { day in
        ZStack { pill(day) }.frame(maxWidth: .infinity)
      }
    }
    .animation(DS.animation(Theme.Motion.surface), value: viewport.offset)
  }

  @ViewBuilder private func pill(_ day: Date) -> some View {
    let registry = CalendarTileRegistry.shared
    if viewport.height > 0, let origin = registry.origin(day) {
      let tiles = registry.tiles(day).sorted { $0.key < $1.key }
      let spans = tiles.map { (top: Double($0.value.minY), bottom: Double($0.value.maxY)) }
      let top = Double(viewport.offset - origin.y)
      let above = edge == .top
      let o = CalendarSelectionMath.offscreen(spans: spans, visibleTop: top, visibleBottom: top + Double(viewport.height),
                                              strip: Double(Self.strip))
      let n = above ? o.earlier : o.later
      if n > 0, let i = above ? o.nearestEarlier : o.nearestLater {
        let id = tiles[i].key
        let tint = color(id)
        Button {
          let s = GridScroller.shared
          let y = CalendarSelectionMath.revealOffset(
            span: (Double(origin.y) + spans[i].top, Double(origin.y) + spans[i].bottom), above: above,
            viewportHeight: Double(s.viewportHeight), minOffset: Double(s.minOffset), maxOffset: Double(s.maxOffset))
          withAnimation(DS.animation(Theme.Motion.surface)) { s.scroll(to: CGFloat(y)) }
        } label: {
          HStack(spacing: 3) {
            Image(systemName: above ? "arrow.up" : "arrow.down").font(.system(size: 8.5, weight: .bold))
            Text("\(n) " + (above ? "earlier" : "later")).font(Theme.Font.number(10.5, .semibold))
          }
          .foregroundStyle(Theme.ink2)
          .padding(.horizontal, 7).frame(height: 18)
          .background(Theme.surface, in: Capsule())
          .overlay { Capsule().strokeBorder(Theme.line2, lineWidth: 0.75) }
          .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
          .fixedSize()
          // The whole width of the day takes the click, not just the small label.
          .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .help("Scroll to \(above ? "earlier" : "later") items")
        .accessibilityLabel("\(n) \(above ? "earlier" : "later"), scroll to show")
        .frame(maxWidth: .infinity).frame(height: Self.strip)
        .background { Theme.surface.padding(.leading, 1).allowsHitTesting(false) }
        .transition(.opacity)
      }
    }
  }

  /// The hidden item's own colour: its goal for a block, its calendar for an event.
  private func color(_ id: String) -> Color {
    let rest = String(id.dropFirst())
    if id.hasPrefix("b"), let uuid = UUID(uuidString: rest), let b = store.block(uuid) {
      return Theme.goal(store.goal(b.goalId)?.colorIndex ?? 7).solid
    }
    if id.hasPrefix("e"), let e = env.events.first(where: { $0.id == rest }) {
      if e.isPrivate || store.settings.ai.privateCalendarIds.contains(e.calendarId) { return Theme.muted }
      return NewEventSheet.color(env.calendars.first { $0.id == e.calendarId })
    }
    return Theme.meetingEdge
  }
}

// MARK: - Programmatic scrolling (edge auto-scroll, zoom around the pointer)

/// Drives the time grid's scroll view by code. Geometry is plain storage written by `GridScrollControl`; nothing
/// here is observed, so tracking it never re-renders the grid.
final class GridScroller {
  static let shared = GridScroller()
  /// Content offset (y) and its scrollable range, and the visible height.
  var offset: CGFloat = 0
  var minOffset: CGFloat = 0
  var maxOffset: CGFloat = 0
  var viewportHeight: CGFloat = 0
  var scrollTo: ((CGFloat) -> Void)?
  var atEdge: ((Bool) -> Void)?

  /// The grid's clip view (set by `GridScrollProbe`), for reading where the pointer is on screen.
  weak var clip: NSClipView?

  private var timer: Timer?
  private var lastTick = CACurrentMediaTime()
  /// The pointer relative to the visible top.
  private var pointer: CGPoint = .zero
  private var onScroll: ((CGPoint) -> Void)?
  private var intent = CalendarSelectionMath.EdgeScrollIntent()
  private var velocity = 0.0

  /// The pointer's height below the visible top, read from the mouse itself: working it out from a content point
  /// jumps back whenever the grid has scrolled and the drag has not yet reported again, which looks like the
  /// pointer moving away from the edge.
  private var mouseY: CGFloat? {
    guard let clip, clip.isFlipped, let window = clip.window else { return nil }
    return clip.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil).y - clip.bounds.minY
  }

  private func aim() {
    velocity = intent.velocity(pointerY: Double(pointer.y), viewportHeight: Double(viewportHeight))
  }

  /// The pointer moved to `point` (content coordinates). Moving towards the top or bottom edge, near it, starts the
  /// grid scrolling; after every scroll step `onScroll` gets the pointer's new content position.
  func track(_ point: CGPoint, onScroll: @escaping (CGPoint) -> Void) {
    pointer = CGPoint(x: point.x, y: mouseY ?? point.y - offset)
    self.onScroll = onScroll
    aim()
    guard velocity != 0 else { return stop() }
    guard timer == nil else { return }
    lastTick = CACurrentMediaTime()
    let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
    // Common modes: keeps firing inside a drag session's event-tracking run loop.
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  /// Stops scrolling; the drag may carry on (it left this day column, or the pointer is resting).
  func stop() {
    timer?.invalidate()
    timer = nil
    onScroll = nil
  }

  /// The drag was dropped or cancelled, or a new one begins.
  func endDrag() {
    stop()
    intent = .init()
  }

  /// Scrolls to `y` (content offset) at once.
  func scroll(to y: CGFloat) {
    let clamped = max(minOffset, y)
    offset = clamped
    scrollTo?(clamped)
  }

  private func tick() {
    let now = CACurrentMediaTime()
    let dt = min(0.05, now - lastTick)
    lastTick = now
    guard NSEvent.pressedMouseButtons & 1 != 0 else { return endDrag() }
    if let y = mouseY { pointer.y = y }
    aim()
    let v = velocity
    guard v != 0 else { return stop() }
    let next = CGFloat(
      CalendarSelectionMath.scrolled(
        offset: Double(offset), velocity: v, dt: dt, minOffset: Double(minOffset), maxOffset: Double(maxOffset)))
    guard next != offset else {
      if pointer.y < 0 || pointer.y > viewportHeight { atEdge?(v < 0) }
      return
    }
    offset = next
    scrollTo?(next)
    onScroll?(CalendarSelectionMath.contentPoint(viewport: pointer, offset: Double(next)))
  }
}

/// Sits behind the grid's content to hand its clip view to `GridScroller`. AppKit also scrolls by itself while a drag
/// is within about 30 points of the edge; there is no public way to turn that off, so it is left alone.
struct GridScrollProbe: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { Probe() }
  func updateNSView(_ view: NSView, context: Context) {}

  private final class Probe: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil, let clip = enclosingScrollView?.contentView else { return }
      GridScroller.shared.clip = clip
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

/// Connects the grid's ScrollView to `GridScroller`. The scroll position lives in this modifier, so updating it
/// re-evaluates only this small body, not the grid.
struct GridScrollControl: ViewModifier {
  @State private var position = ScrollPosition()
  private struct Geo: Equatable {
    var offset: CGFloat
    var minOffset: CGFloat
    var maxOffset: CGFloat
    var height: CGFloat
  }
  func body(content: Content) -> some View {
    content
      .scrollPosition($position)
      .onScrollGeometryChange(for: Geo.self) { g in
        let minOffset = -g.contentInsets.top
        return Geo(
          offset: g.contentOffset.y, minOffset: minOffset,
          maxOffset: max(minOffset, g.contentSize.height + g.contentInsets.bottom - g.containerSize.height),
          height: g.containerSize.height)
      } action: { _, g in
        let s = GridScroller.shared
        s.offset = g.offset
        s.minOffset = g.minOffset
        s.maxOffset = g.maxOffset
        s.viewportHeight = g.height
        GridViewport.shared.set(offset: g.offset, height: g.height)
      }
      .onAppear {
        let binding = $position
        GridScroller.shared.scrollTo = { y in binding.wrappedValue.scrollTo(y: y) }
      }
      .onDisappear {
        GridScroller.shared.endDrag()
        GridScroller.shared.scrollTo = nil
      }
  }
}

struct MarqueeLayer: View {
  @ObservedObject var marquee = MarqueeState.shared
  var body: some View {
    if let r = marquee.rect {
      Rectangle().fill(Theme.ink.opacity(0.06))
        .overlay { Rectangle().strokeBorder(Theme.ink2.opacity(0.6), lineWidth: 1) }
        .frame(width: max(1, r.width), height: max(1, r.height))
        .offset(x: r.minX, y: r.minY)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
  }
}

/// The highlight ring on a selected tile.
struct SelectionRing: View {
  let id: String?
  var radius: CGFloat = 6
  @ObservedObject var selection = CalendarSelection.shared
  var body: some View {
    if let id, selection.ids.contains(id) {
      RoundedRectangle(cornerRadius: radius + 1, style: .continuous)
        .strokeBorder(Theme.ink, lineWidth: 2)
        .padding(-1.5)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
  }
}

// MARK: - Actions

@MainActor enum CalendarSelectionActions {
  struct Resolved {
    var blocks: [Block] = []
    var events: [ExternalEvent] = []
    /// Read-only or hidden events, skipped by edits.
    var skipped = 0
  }

  static func resolve(_ ids: Set<String>, env: AppEnvironment) -> Resolved {
    var r = Resolved()
    let store = env.store
    let privateIds = store.settings.ai.privateCalendarIds
    for id in ids.sorted() {
      guard let first = id.first else { continue }
      let rest = String(id.dropFirst())
      switch first {
      case "b", "w":
        if let uuid = UUID(uuidString: rest), let b = store.block(uuid), !b.isDeleted { r.blocks.append(b) }
      case "e":
        guard let e = env.events.first(where: { $0.id == rest }) else { continue }
        let hidden = e.isPrivate || privateIds.contains(e.calendarId)
        if e.isEditable && !e.isAllDay && !e.isBlockMirror && !hidden { r.events.append(e) } else { r.skipped += 1 }
      default: continue
      }
    }
    return r
  }

  private static func report(_ skipped: Int, env: AppEnvironment) {
    if skipped > 0 { env.notice = "Skipped \(skipped) read-only" }
  }

  /// Moves everything selected by whole days plus minutes: blocks in one undo step, events one by one.
  static func move(days: Int, minutes: Int, env: AppEnvironment, ids: Set<String>? = nil, duplicate: Bool = false) {
    guard days != 0 || minutes != 0 || duplicate else { return }
    let r = resolve(ids ?? CalendarSelection.shared.ids, env: env)
    let cal = env.calendar
    let moved = CalendarSelectionMath.moved(r.blocks, days: days, minutes: minutes, calendar: cal)
    var ops: [ChangeOp] = []
    var newIds: [String: String] = [:]
    for (old, new) in zip(r.blocks, moved) {
      if duplicate {
        var copy = new
        copy.id = UUID()
        copy.calendarEventId = nil
        copy.completedAt = nil
        copy.seriesId = nil   // a copy of a repeating window stands alone
        copy.seriesDay = nil
        ops.append(ChangeOp(kind: .add, before: nil, after: copy, reason: "Duplicate block"))
        newIds[(old.kind == .protected ? "w" : "b") + old.id.uuidString] = (old.kind == .protected ? "w" : "b") + copy.id.uuidString
      } else {
        ops.append(ChangeOp(kind: .move, before: old, after: new, reason: "Move block"))
      }
    }
    withAnimation(DS.animation(Theme.Motion.spring)) {
      env.applyUserOps(ops, title: duplicate ? "Duplicate blocks" : "Move blocks")
      if !duplicate {
        for e in r.events {
          let s = CalendarSelectionMath.shifted(start: e.start, end: e.end, days: days, minutes: minutes, calendar: cal)
          env.retimeEvent(e, start: s.start, end: s.end)
        }
      }
    }
    if duplicate {
      CalendarSelection.shared.set(Set(newIds.values))
    }
    report(r.skipped + (duplicate ? r.events.count : 0), env: env)
  }

  static func nudge(_ n: CalendarSelectionMath.Nudge, env: AppEnvironment) {
    let d = CalendarSelectionMath.nudge(n)
    move(days: d.days, minutes: d.minutes, env: env)
  }

  static func delete(env: AppEnvironment) {
    let r = resolve(CalendarSelection.shared.ids, env: env)
    if !r.events.isEmpty {
      let alert = NSAlert()
      alert.messageText = r.events.count == 1 ? "Delete “\(r.events[0].title)”?" : "Delete \(r.events.count) events?"
      alert.alertStyle = .warning
      alert.addButton(withTitle: "Delete")
      alert.addButton(withTitle: "Cancel")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
    }
    withAnimation(DS.animation(Theme.Motion.list)) {
      env.applyUserOps(r.blocks.map { ChangeOp(kind: .remove, before: $0, after: nil, reason: "Delete block") }, title: "Delete blocks")
    }
    if let service = env.calendarService {
      var failed = 0
      for e in r.events {
        do {
          try EventCreation.delete(e, service: service)
          env.events.removeAll { $0.id == e.id }
        } catch { failed += 1 }
      }
      if !r.events.isEmpty { env.refreshEvents() }
      if failed > 0 { env.notice = "Couldn’t delete \(failed) " + (failed == 1 ? "event" : "events") }
    }
    CalendarSelection.shared.clear()
    report(r.skipped, env: env)
  }

  static func markDone(env: AppEnvironment) {
    let r = resolve(CalendarSelection.shared.ids, env: env)
    for b in r.blocks where !b.kind.isReservation && b.completedAt == nil {
      Actions.setDone(true, block: b, env: env)
    }
  }

  /// Everything selected lands on tomorrow at its own time of day, whichever days it was on: blocks in one undo step.
  static func moveToTomorrow(env: AppEnvironment) {
    let r = resolve(CalendarSelection.shared.ids, env: env), cal = env.calendar
    // Work days, so that late at night "tomorrow" follows the day still on screen in Today.
    let tomorrow = cal.date(byAdding: .day, value: 1, to: env.todayWorkDay)!, planner = env.store.settings.planner
    func days(_ start: Date) -> Int { cal.dateComponents([.day], from: planner.anchorDay(containing: start, calendar: cal), to: tomorrow).day ?? 0 }
    let ops = r.blocks.filter { days($0.start) != 0 }.compactMap { old in
      CalendarSelectionMath.moved([old], days: days(old.start), minutes: 0, calendar: cal).first
        .map { ChangeOp(kind: .move, before: old, after: $0, reason: "Move to tomorrow") }
    }
    withAnimation(DS.animation(Theme.Motion.spring)) {
      if !ops.isEmpty { env.applyUserOps(ops, title: "Move blocks") }
      for e in r.events where days(e.start) != 0 {
        let s = CalendarSelectionMath.shifted(start: e.start, end: e.end, days: days(e.start), minutes: 0, calendar: cal)
        env.retimeEvent(e, start: s.start, end: s.end)
      }
    }
    report(r.skipped, env: env)
  }

  /// What the selection can do: ticking, finding free time and copying are for bookings, not calendar events.
  static func can(env: AppEnvironment) -> (tick: Bool, book: Bool, copy: Bool) {
    let blocks = resolve(CalendarSelection.shared.ids, env: env).blocks, work = blocks.filter { !$0.kind.isReservation }
    let open = work.contains { $0.completedAt == nil }
    return (open, open, !blocks.isEmpty)
  }

  /// Blocks only: each lands whole in the earliest free gap from now (planner free time), durations unchanged.
  static func moveToNextFreeSlot(env: AppEnvironment) {
    let r = resolve(CalendarSelection.shared.ids, env: env)
    // Work already ticked stays where it was done.
    let blocks = r.blocks.filter { !$0.kind.isReservation && $0.completedAt == nil }
    guard !blocks.isEmpty else { return }
    let now = AppClock.now
    let input = env.input(DateInterval(start: now, end: now.addingTimeInterval(14 * 86_400)))
    let slots = CalendarSelectionMath.nextFreeSlots(for: blocks, input: input)
    let ops = blocks.compactMap { b -> ChangeOp? in
      guard let start = slots[b.id], start != b.start else { return nil }
      var after = b
      after.start = start
      after.end = start.addingTimeInterval(b.duration)
      return ChangeOp(kind: .move, before: b, after: after, reason: "Move to next free time")
    }
    withAnimation(DS.animation(Theme.Motion.spring)) { env.applyUserOps(ops, title: "Move to next free time") }
    let missing = blocks.count - slots.count
    let late = ops.compactMap { op -> String? in
      guard let before = op.before, let after = op.after, let task = before.taskId.flatMap(env.store.task), task.dueDate != nil else { return nil }
      let due = input.deadline(for: task)
      return after.end > due && before.end <= due ? task.title : nil
    }
    let lateText = late.isEmpty ? nil : late.count == 1 ? "“\(late[0])” is now after its due date" : "\(late.count) are now after their due dates"
    let noRoom = missing > 0 ? "No free time for \(missing)" : nil
    if noRoom != nil || lateText != nil { env.notice = [noRoom, lateText].compactMap { $0 }.joined(separator: " · ") }
    else { report(r.skipped + r.events.count, env: env) }
  }

  static func duplicate(env: AppEnvironment) { move(days: 0, minutes: 0, env: env, duplicate: true) }

  /// The right-click menu for a selection, shown at the pointer.
  static func showMenu(env: AppEnvironment) {
    let n = CalendarSelection.shared.ids.count
    let menu = ClosureMenu(), can = can(env: env)
    menu.add("\(n) selected", enabled: false) {}
    menu.separator()
    menu.add("Mark done", enabled: can.tick) { markDone(env: env) }
    menu.add("Move to tomorrow") { moveToTomorrow(env: env) }
    menu.add("Move to next free time", enabled: can.book) { moveToNextFreeSlot(env: env) }
    menu.add("Duplicate", enabled: can.copy) { duplicate(env: env) }
    menu.separator()
    menu.add("Delete") { delete(env: env) }
    menu.popUpAtMouse()
  }
}

extension AppEnvironment {
  /// Several user block edits as one change set: one undo step, mirrored once.
  func applyUserOps(_ ops: [ChangeOp], title: String) {
    guard !ops.isEmpty else { return }
    mirror(store.apply(ChangeSet(source: .user, title: title, ops: ops)))
  }
}

/// An NSMenu whose items run closures.
final class ClosureMenu: NSObject {
  let menu = NSMenu()
  private var actions: [() -> Void] = []
  func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
    let item = NSMenuItem(title: title, action: enabled ? #selector(run(_:)) : nil, keyEquivalent: "")
    item.target = self
    item.tag = actions.count
    item.isEnabled = enabled
    actions.append(action)
    menu.addItem(item)
  }
  func separator() { menu.addItem(.separator()) }
  @objc private func run(_ sender: NSMenuItem) {
    let action = actions[sender.tag]
    DispatchQueue.main.async { action() }
  }
  func popUpAtMouse() {
    menu.autoenablesItems = false
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }
}

// MARK: - Keys

/// Selection keys while the time grid is on screen: Esc, Delete, arrows (nudge), ⌘A.
struct CalendarSelectionKeys: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  @State private var monitor: Any?
  func body(content: Content) -> some View {
    content
      .onAppear {
        guard monitor == nil else { return }
        let env = env
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
          MainActor.assumeIsolated { Self.handle(e, env: env) } ? nil : e
        }
      }
      .onDisappear {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        CalendarSelection.shared.clear()
      }
  }

  /// True when the key was used.
  @MainActor static func handle(_ e: NSEvent, env: AppEnvironment) -> Bool {
    guard let w = NSApp.keyWindow, !(w is NSPanel), !w.className.contains("Popover"), w.attachedSheet == nil,
      !(w.firstResponder is NSText),
      env.screen == .week, [.day, .three, .week].contains(env.period)
    else { return false }
    let flags = e.modifierFlags.intersection([.command, .option, .control])
    let selection = CalendarSelection.shared
    if flags == .command, e.charactersIgnoringModifiers?.lowercased() == "a" {
      let all = Set(CalendarTileRegistry.shared.frames.keys).subtracting(CalendarTileRegistry.shared.windows)
      selection.set(all)
      return true
    }
    guard !selection.ids.isEmpty, flags.isEmpty else { return false }
    switch e.keyCode {
    case 53: selection.clear()
    case 51, 117: DispatchQueue.main.async { CalendarSelectionActions.delete(env: env) }
    case 123: CalendarSelectionActions.nudge(.left, env: env)
    case 124: CalendarSelectionActions.nudge(.right, env: env)
    case 125: CalendarSelectionActions.nudge(.down, env: env)
    case 126: CalendarSelectionActions.nudge(.up, env: env)
    default: return false
    }
    return true
  }
}

// MARK: - Floating bar

/// "3 selected · Move to tomorrow · Delete", floating near the bottom of the grid.
struct SelectionBar: View {
  @ObservedObject var selection = CalendarSelection.shared
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let n = selection.ids.count
    ZStack {
      if n > 0 {
        HStack(spacing: 6) {
          Text("\(n) selected").font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
            .monospacedDigit().contentTransition(.numericText())
            .padding(.leading, 6).padding(.trailing, 4)
          Button("Move to tomorrow") { CalendarSelectionActions.moveToTomorrow(env: env) }
            .buttonStyle(.ds(.secondary, size: .small))
          Button("Delete") { CalendarSelectionActions.delete(env: env) }
            .buttonStyle(.ds(.destructive, size: .small))
          Menu {
            let can = CalendarSelectionActions.can(env: env)
            Button("Mark done") { CalendarSelectionActions.markDone(env: env) }.disabled(!can.tick)
            Button("Move to next free time") { CalendarSelectionActions.moveToNextFreeSlot(env: env) }.disabled(!can.book)
            Button("Duplicate") { CalendarSelectionActions.duplicate(env: env) }.disabled(!can.copy)
          } label: {
            MoreIcon()
          }
          .iconMenu()
          .help("More")
          .accessibilityLabel("More")
          IconButton("xmark", label: "Clear selection", size: 24) { selection.clear() }
        }
        .padding(.horizontal, 8).frame(height: 40)
        .floating(radius: 12)
        .fixedSize()
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .padding(.bottom, 16)
    .animation(DS.animation(Theme.Motion.surface), value: n > 0)
  }
}
