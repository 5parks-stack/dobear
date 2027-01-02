import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Drop targets (round 7c)

extension View {
  /// Dropping a calendar block here unschedules it (one undoable ChangeSet); its task returns to the inbox.
  /// `targeted` is true while a block hovers, for the caller's own highlight (inbox card, Tasks list).
  func unscheduleDropTarget(targeted: Binding<Bool>, returned: ((UUID) -> Void)? = nil) -> some View {
    modifier(UnscheduleDrop(targeted: targeted, returned: returned))
  }
  /// Dropping a task (inbox, Tasks, smart lists, Top Thing) on Today's schedule books it at the next free quarter hour.
  func scheduleTodayDropTarget() -> some View { modifier(ScheduleTodayDrop()) }
}

private struct UnscheduleDrop: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @Binding var targeted: Bool
  let returned: ((UUID) -> Void)?
  func body(content: Content) -> some View {
    content
      .dropDestination(for: String.self) { payload, _ in
        guard let p = payload.first, p.hasPrefix("block:"), let id = UUID(uuidString: String(p.dropFirst(6))),
          let block = store.block(id)
        else { return false }
        withAnimation(DS.animation(Theme.Motion.list)) { BlockActions.unschedule(block, env: env) }
        if let taskID = block.taskId, store.block(id) == nil { returned?(taskID) }
        CalendarDrag.shared.end()
        return true
      } isTargeted: { targeted = $0 && CalendarDrag.shared.payload?.hasPrefix("block:") != false }
  }
}

struct ScheduleTodayDrop: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var targeted = false
  func body(content: Content) -> some View {
    content
      .background {
        if targeted {
          RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            .strokeBorder(Theme.ink2, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).padding(-6)
        }
      }
      .dropDestination(for: String.self) { payload, _ in
        if let missed = Self.missedBlock(payload.first, store: store) {
          withAnimation(DS.animation(Theme.Motion.list)) { Self.rebook(missed, env: env) }
          CalendarDrag.shared.end()
          return true
        }
        guard let p = payload.first, let drag = TaskDragPayload.parse(p), let task = store.task(drag.taskId)
        else { return false }
        let id = drag.taskId
        let start = Self.nextSlot(env: env, store: store)
        if let partId = drag.partId {
          let ok = withAnimation(DS.animation(Theme.Motion.list)) {
            PartDropFlow.schedule(task: task, partId: partId, start: start, env: env)
          }
          CalendarDrag.shared.end()
          return ok
        }
        withAnimation(DS.animation(Theme.Motion.list)) {
          env.apply(
            .add, before: nil,
            after: Block(
              title: task.title, taskId: id, goalId: task.goalId, start: start,
              end: start.addingTimeInterval(Double(max(5, min(240, TaskRules.remainingMinutes(task)))) * 60)),
            reason: "Schedule task")
        }
        CalendarDrag.shared.end()
        return true
      } isTargeted: {
        let payload = CalendarDrag.shared.payload
        targeted = $0 && (payload?.hasPrefix("task:") != false || Self.missedBlock(payload, store: store) != nil)
      }
  }
  /// A dragged booking whose time has gone by unticked.
  @MainActor static func missedBlock(_ payload: String?, store: DataStore) -> Block? {
    guard let payload, payload.hasPrefix("block:"), let block = UUID(uuidString: String(payload.dropFirst(6))).flatMap({ store.block($0) }),
          block.completedAt == nil, block.end <= AppClock.now else { return nil }
    return block
  }
  @MainActor static func rebook(_ old: Block, env: AppEnvironment) {
    var new = old
    new.start = nextSlot(env: env, store: env.store)
    new.end = new.start.addingTimeInterval(old.duration)
    env.apply(.move, before: old, after: new, reason: "Move block")
  }
  /// The next quarter hour from now, pushed past any block or meeting already running.
  @MainActor static func nextSlot(env: AppEnvironment, store: DataStore) -> Date {
    let now = AppClock.now
    let q = (now.timeIntervalSinceReferenceDate / 900).rounded(.up) * 900
    var start = Date(timeIntervalSinceReferenceDate: q)
    let day = env.calendar.dateInterval(of: .day, for: now)!
    // Meetings too: a task dropped on Today is never booked on top of the one that is on.
    let taken = store.blocks(in: day).map { ($0.start, $0.end) }
      + env.events.filter { $0.occupiesTime && !$0.isAllDay && !$0.isBlockMirror }.map { ($0.start, $0.end) }
    for (from, to) in taken.sorted(by: { $0.0 < $1.0 }) where from <= start && to > start { start = to }
    return start
  }
}

// MARK: - Habit heatmap (calendar right pane)

/// Compact 12-week consistency heatmap: all habits combined, or one habit.
struct HabitHeatmapCard: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @AppStorage("calendar.heatmapHabit") private var habitID = ""
  @Environment(\.inspectorEmbedded) private var embedded
  static let weeks = 12
  var body: some View {
    let habits = store.habits
    if !habits.isEmpty {
      let one = habits.first { $0.id.uuidString == habitID }
      let shown = one.map { [$0] } ?? habits
      let autos = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, env.habitAuto($0)) })
      let days =
        one.map {
          HabitStats.grid($0, auto: autos[$0.id] ?? [:], weeks: Self.weeks, today: env.todayWorkDay, calendar: env.calendar)
        }
        ?? HabitStats.combinedGrid(shown, auto: autos, weeks: Self.weeks, today: env.todayWorkDay, calendar: env.calendar)
      Card {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            if !embedded { Text("Habits").font(Theme.Font.uiStrong) }
            Spacer()
            Menu(one?.title ?? "All") {
              Button("All") { habitID = "" }
              Divider()
              ForEach(habits) { h in Button(h.title) { habitID = h.id.uuidString } }
            }
            .menuStyle(.button).buttonStyle(.ds(.ghost, size: .small)).fixedSize()
          }
          ConsistencyGrid(
            days: days, color: one.map { Theme.goal($0.colorIndex).solid } ?? Theme.ok, calendar: env.calendar,
            cell: 13, showLabels: false)
        }
      }
    }
  }
}

/// Schedules one part dropped on the calendar (`PartDrop.plan`): the block and, when the part had no time, its new 30m
/// estimate are one undo step (the change set's snapshot is taken before both).
@MainActor enum PartDropFlow {
  @discardableResult
  static func schedule(task: TaskItem, partId: UUID, start: Date, env: AppEnvironment) -> Bool {
    let store = env.store
    guard let plan = PartDrop.plan(task: task, partId: partId, start: start, blocks: store.data.blocks, now: AppClock.now)
    else { return false }
    if plan.op.kind == .move, plan.op.before?.start == plan.op.after?.start, !plan.taskChanged { return true }
    let touched = store.apply(ChangeSet(source: .user, title: plan.op.reason, ops: [plan.op]))
    if plan.taskChanged {
      store.mutate(undoable: false) { d in
        if let i = d.tasks.firstIndex(where: { $0.id == plan.task.id }) {
          var t = plan.task
          t.updatedAt = AppClock.now
          d.tasks[i] = t
        }
      }
    }
    env.mirror(touched)
    return true
  }
}
