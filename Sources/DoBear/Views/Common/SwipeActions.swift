import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Row swipe actions (Reminders-style, trackpad two-finger horizontal swipe)

/// One revealed button. `leading[0]` / `trailing[0]` sit at the row edge and fire on a full swipe.
struct SwipeAction: Identifiable {
  let id: String
  let title: String
  let symbol: String
  let tint: Color
  /// When set, the button opens this popover (given a `done` callback) instead of acting at once.
  var popover: ((@escaping () -> Void) -> AnyView)? = nil
  var action: () -> Void = {}
}

/// Live swipe state of one row; observed only by that row.
@MainActor final class SwipeRowModel: ObservableObject {
  @Published var offset: CGFloat = 0
  /// Past the full-swipe distance: the edge action grows to fill the revealed area.
  @Published var armed = false
  var width: CGFloat = 320
  var leading: [SwipeAction] = []
  var trailing: [SwipeAction] = []
  var hovering = false
  var overActions = false
  var popoverOpen = false
  static let buttonWidth: CGFloat = 74
  var leadingWidth: CGFloat { CGFloat(leading.count) * Self.buttonWidth }
  var trailingWidth: CGFloat { CGFloat(trailing.count) * Self.buttonWidth }
  var fullDistance: CGFloat { max(max(leadingWidth, trailingWidth) + 70, width * 0.55) }
}

/// One app-wide scroll-wheel monitor that routes a horizontal trackpad swipe to the hovered row.
@MainActor final class SwipeCoordinator {
  static let shared = SwipeCoordinator()
  weak var hovered: SwipeRowModel?
  private weak var target: SwipeRowModel?
  private(set) weak var open: SwipeRowModel?
  private enum Axis { case undecided, horizontal, vertical }
  private var axis = Axis.vertical
  private var accum = CGSize.zero
  private var raw: CGFloat = 0
  /// The last gesture was a swipe: swallow its momentum events too.
  private var swallowMomentum = false
  private var monitors: [Any] = []

  static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !DS.motionEnabled }
  static func animation(_ a: Animation) -> Animation? { reduceMotion ? nil : a }

  func install() {
    guard monitors.isEmpty else { return }
    if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in self?.scroll(e) ?? e }) {
      monitors.append(m)
    }
    if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in self?.mouseDown(e) ?? e }) {
      monitors.append(m)
    }
    if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
      guard let self, e.keyCode == 53, let open = self.open, !open.popoverOpen else { return e }
      self.close(open)
      return nil
    }) {
      monitors.append(m)
    }
  }

  private func scroll(_ e: NSEvent) -> NSEvent? {
    guard e.hasPreciseScrollingDeltas else { return e }
    if !e.momentumPhase.isEmpty { return swallowMomentum ? nil : e }
    if e.phase.contains(.began) || e.phase.contains(.mayBegin) {
      axis = .undecided
      accum = .zero
      swallowMomentum = false
      target = hovered
      if let open, open !== target { close(open) }
      raw = target?.offset ?? 0
      if e.phase.contains(.mayBegin) { return e }
    }
    guard let row = target else { return e }
    if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
      defer { target = nil }
      guard axis == .horizontal else { return e }
      swallowMomentum = true
      settle(row)
      return e
    }
    let finger = e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX
    switch axis {
    case .vertical: return e
    case .undecided:
      accum.width += finger
      accum.height += e.scrollingDeltaY
      guard abs(accum.width) + abs(accum.height) >= 3 else { return e }
      let canGo = accum.width > 0 ? (!row.leading.isEmpty || row.offset < 0) : (!row.trailing.isEmpty || row.offset > 0)
      guard SwipeMath.isHorizontal(dx: Double(accum.width), dy: Double(accum.height)), canGo else {
        axis = .vertical
        return e
      }
      axis = .horizontal
      track(row, by: accum.width)
      return nil
    case .horizontal:
      track(row, by: finger)
      return nil
    }
  }

  private func track(_ row: SwipeRowModel, by delta: CGFloat) {
    raw += delta
    let limit = raw > 0 ? (row.leading.isEmpty ? 0 : row.width * 0.92) : (row.trailing.isEmpty ? 0 : row.width * 0.92)
    let next = CGFloat(SwipeMath.rubberBand(Double(raw), limit: Double(limit)))
    row.offset = next
    let armed = abs(next) >= row.fullDistance && (next > 0 ? !row.leading.isEmpty : !row.trailing.isEmpty)
    if armed != row.armed {
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
      withAnimation(Self.animation(Theme.Motion.snappy)) { row.armed = armed }
    }
  }

  private func settle(_ row: SwipeRowModel) {
    let outcome = SwipeMath.outcome(
      offset: Double(row.offset), leadingWidth: Double(row.leadingWidth), trailingWidth: Double(row.trailingWidth),
      full: Double(row.fullDistance))
    switch outcome {
    case .close: close(row)
    case .openLeading, .openTrailing:
      withAnimation(Self.animation(Theme.Motion.spring)) {
        row.offset = outcome == .openLeading ? row.leadingWidth : -row.trailingWidth
        row.armed = false
      }
      open = row
    case .fullLeading, .fullTrailing:
      let action = outcome == .fullLeading ? row.leading.first : row.trailing.first
      withAnimation(Self.animation(Theme.Motion.snappy)) { row.offset = outcome == .fullLeading ? row.width : -row.width }
      open = nil
      DispatchQueue.main.asyncAfter(deadline: .now() + (Self.reduceMotion ? 0 : 0.16)) {
        if let action, action.popover == nil { action.action() }
        self.close(row)
      }
    }
  }

  func close(_ row: SwipeRowModel, animated: Bool = true) {
    if open === row { open = nil }
    withAnimation(animated ? Self.animation(Theme.Motion.spring) : nil) {
      row.offset = 0
      row.armed = false
    }
  }

  func opened(_ row: SwipeRowModel) { open = row }

  /// Click-away closes the open row. A click on its buttons goes through; a click on its content only closes.
  private func mouseDown(_ e: NSEvent) -> NSEvent? {
    guard let open, !open.popoverOpen else { return e }
    if open.hovering && open.overActions { return e }
    close(open)
    return open.hovering ? nil : e
  }
}

/// Slides the row with a two-finger horizontal swipe and reveals its actions underneath.
struct SwipeActionsModifier: ViewModifier {
  let leading: [SwipeAction]
  let trailing: [SwipeAction]
  @StateObject private var model = SwipeRowModel()

  func body(content: Content) -> some View {
    let _ = configure()
    content
      .offset(x: model.offset)
      .background(alignment: .leading) { if model.offset > 0.5 { buttons(leading, edge: .leading) } }
      .background(alignment: .trailing) { if model.offset < -0.5 { buttons(trailing, edge: .trailing) } }
      .clipped()
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.width = max(120, $0) }
      .onHover { inside in
        model.hovering = inside
        if inside {
          SwipeCoordinator.shared.hovered = model
        } else if SwipeCoordinator.shared.hovered === model {
          SwipeCoordinator.shared.hovered = nil
        }
      }
      .onAppear { SwipeCoordinator.shared.install() }
      .onDisappear {
        if SwipeCoordinator.shared.hovered === model { SwipeCoordinator.shared.hovered = nil }
      }
  }

  /// Keeps the model's actions current without publishing (closures capture the latest task).
  private func configure() {
    model.leading = leading
    model.trailing = trailing
  }

  private func buttons(_ actions: [SwipeAction], edge: HorizontalEdge) -> some View {
    let revealed = abs(model.offset)
    let ordered = edge == .leading ? actions : actions.reversed()
    let edgeId = actions.first?.id
    return HStack(spacing: 0) {
      ForEach(ordered) { a in
        let share: CGFloat =
          model.armed ? (a.id == edgeId ? revealed : 0) : revealed / CGFloat(max(1, actions.count))
        SwipeButton(action: a, model: model)
          .frame(width: max(0, share))
          .clipped()
      }
    }
    .frame(width: revealed)
    .frame(maxHeight: .infinity)
    .onHover { model.overActions = $0 }
  }
}

private struct SwipeButton: View {
  let action: SwipeAction
  @ObservedObject var model: SwipeRowModel
  @State private var showing = false
  var body: some View {
    Button {
      if action.popover != nil {
        showing = true
        model.popoverOpen = true
      } else {
        action.action()
        SwipeCoordinator.shared.close(model)
      }
    } label: {
      VStack(spacing: 3) {
        Image(systemName: action.symbol).font(.system(size: 13, weight: .semibold))
        Text(action.title).font(Theme.Font.captionStrong).lineLimit(1).fixedSize()
      }
      .foregroundStyle(.white)
      .frame(width: SwipeRowModel.buttonWidth)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(action.tint)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(action.title)
    .popover(
      isPresented: Binding(
        get: { showing },
        set: { open in
          showing = open
          if !open {
            model.popoverOpen = false
            SwipeCoordinator.shared.close(model)
          }
        }),
      arrowEdge: .bottom
    ) {
      if let popover = action.popover {
        popover { showing = false; model.popoverOpen = false; SwipeCoordinator.shared.close(model) }
          .doBearAppearance()
      }
    }
  }
}

extension View {
  func swipeActions(leading: [SwipeAction] = [], trailing: [SwipeAction] = []) -> some View {
    modifier(SwipeActionsModifier(leading: leading, trailing: trailing))
  }
  /// Task rows: swipe right to complete; swipe left for Delete (full swipe), Date and Top Thing.
  func taskSwipeActions(_ task: TaskItem) -> some View { modifier(TaskSwipe(task: task)) }
}

/// The standard task-row swipe actions.
struct TaskSwipe: ViewModifier {
  let task: TaskItem
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  func body(content: Content) -> some View {
    let task = task
    let store = store
    let env = env
    var trailing = [
      SwipeAction(id: "delete", title: "Delete", symbol: "trash", tint: Theme.bad) {
        withAnimation(DS.animation(Theme.Motion.list)) { store.trash(task.id, in: \.tasks, what: "Task") }
      },
      SwipeAction(
        id: "date", title: task.dueDate == nil ? "Date" : "Reschedule", symbol: "calendar", tint: Theme.warn,
        popover: { done in AnyView(TaskDatePicker(task: task, done: done).environmentObject(store)) }),
    ]
    if !task.isDone {
      let isTop = task.topThingDay.map(TopThingLogic.today(env).includes) == true
      trailing.append(
        SwipeAction(id: "top", title: isTop ? "Clear" : "Top Thing", symbol: isTop ? "star.slash" : "star", tint: Theme.topThingRing) {
          TopThingLogic.set(isTop ? nil : task.id, env: env)
        })
    }
    return content.swipeActions(
      leading: [
        SwipeAction(id: "done", title: task.isDone ? "Reopen" : "Done", symbol: task.isDone ? "arrow.uturn.backward" : "checkmark", tint: Theme.ok) {
          Actions.toggle(task, store: store)
        }
      ],
      trailing: trailing)
  }
}

/// Swipe › Date: quick days and a calendar.
struct TaskDatePicker: View {
  let task: TaskItem
  let done: () -> Void
  @EnvironmentObject var store: DataStore
  var body: some View {
    let cal = AppCalendar.current
    let today = AppCalendar.today(now: AppClock.now)
    VStack(alignment: .leading, spacing: 1) {
      row("Today", "sun.max") { set(today) }
      row("Tomorrow", "sunrise") { set(cal.date(byAdding: .day, value: 1, to: today)) }
      row("Next week", "calendar") { set(cal.date(byAdding: .day, value: 7, to: today)) }
      if task.dueDate != nil { row("No date", "xmark") { set(nil) } }
      Hairline().padding(.vertical, 4)
      // Set by a click only: showing the task's own day must not count as picking it.
      DatePicker("", selection: Binding(get: { task.dueDate ?? today }, set: { set(cal.startOfDay(for: $0)) }), displayedComponents: .date)
        .datePickerStyle(.graphical).labelsHidden()
    }
    .padding(8)
    .frame(width: 240)
  }
  private func row(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted).frame(width: 16)
        Text(title).font(Theme.Font.ui).foregroundStyle(Theme.ink)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8).frame(height: 28)
      .contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(radius: 6))
  }
  private func set(_ day: Date?) {
    var t = store.task(task.id) ?? task
    guard t.dueDate != day else { return done() }
    t.dueDate = day
    TaskFlow.save([t], store: store)
    done()
  }
}

// MARK: - Hover-scoped scroll wheel

private final class ScrollHoverBox { var hovering = false }

/// Calls `handler` for scroll-wheel events while the pointer is over the view; returning true consumes the event.
struct ScrollWheelHover: ViewModifier {
  let handler: (NSEvent) -> Bool
  @State private var box = ScrollHoverBox()
  @State private var monitor: Any?
  func body(content: Content) -> some View {
    content
      .onHover { box.hovering = $0 }
      .onAppear {
        guard monitor == nil else { return }
        let box = box
        let handler = handler
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
          guard box.hovering else { return e }
          return handler(e) ? nil : e
        }
      }
      .onDisappear {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        box.hovering = false
      }
  }
}

extension View {
  func onScrollWheelHover(_ handler: @escaping (NSEvent) -> Bool) -> some View { modifier(ScrollWheelHover(handler: handler)) }
}

/// Two-finger horizontal swipe → one page step per gesture (calendar header: previous / next period).
final class PageSwipeTracker {
  private var accum = CGSize.zero
  private var fired = false
  private var horizontal: Bool?
  /// Returns true when the event belongs to a horizontal swipe (consumed). `page` gets +1 (fingers left) or -1.
  func handle(_ e: NSEvent, page: (Int) -> Void) -> Bool {
    guard e.hasPreciseScrollingDeltas else { return false }
    if !e.momentumPhase.isEmpty { return horizontal == true }
    if e.phase.contains(.began) || e.phase.contains(.mayBegin) {
      accum = .zero
      fired = false
      horizontal = nil
    }
    let finger = e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX
    accum.width += finger
    accum.height += e.scrollingDeltaY
    if horizontal == nil, abs(accum.width) + abs(accum.height) >= 4 {
      horizontal = SwipeMath.isHorizontal(dx: Double(accum.width), dy: Double(accum.height))
    }
    guard horizontal == true else { return false }
    if !fired, abs(accum.width) > 60 {
      fired = true
      page(accum.width < 0 ? 1 : -1)
    }
    return true
  }
}
