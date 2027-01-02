import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Anytime today
//
// The bottom of Today's Schedule card: today's tasks that have no time (due today, no block). Dropping a task here
// makes it due today without booking a slot (`TaskRules.doTodayAnytime`, one undoable edit that Reminders sync sees).
// A task that still has open blocks (or a block dragged from the calendar) is unscheduled too, so it actually shows
// here. Compact mode is a single "N anytime" line with a popover.

struct AnytimeTodaySection: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  let tasks: [TaskItem]
  /// One-line summary ("N anytime") instead of rows.
  var compact = false
  /// Rows shown in full mode (the rest are in the popover).
  var maxRows = Self.maxRows
  @State private var dropping = false
  @State private var listOpen = false

  static let maxRows = 3
  static let headerHeight: CGFloat = 34
  static let rowHeight: CGFloat = 32
  /// Height of the section (including its top hairline) in either mode.
  static func height(count: Int, compact: Bool, maxRows: Int = maxRows) -> CGFloat {
    compact ? headerHeight + 1 : headerHeight + 1 + CGFloat(min(count, maxRows)) * rowHeight
  }

  var body: some View {
    let shown = compact ? 0 : min(maxRows, tasks.count)
    VStack(alignment: .leading, spacing: 0) {
      Hairline().padding(.horizontal, 18)
      HStack(spacing: 8) {
        Text("Anytime today").font(Theme.Font.uiStrong).foregroundStyle(Theme.ink2)
        Spacer(minLength: 6)
        if tasks.count > shown {
          Button(compact ? "\(tasks.count) anytime" : "\(tasks.count - shown) more") { listOpen = true }
            .buttonStyle(.ds(.secondary))
            .popover(isPresented: $listOpen, arrowEdge: .trailing) { list }
            // The anchor goes away when the rest fits again: clear the flag, or the popover reopens by itself.
            .onDisappear { listOpen = false }
        } else if tasks.isEmpty {
          Text("Drop a task here").font(Theme.Font.ui).foregroundStyle(Theme.faint)
        }
      }
      .padding(.horizontal, 18).frame(height: Self.headerHeight)
      ForEach(tasks.prefix(shown)) { task in
        InboxRow(task: task, lineLimit: 1).frame(height: Self.rowHeight).padding(.horizontal, 16)
      }
    }
    .contentShape(Rectangle())
    .overlay {
      if dropping {
        RoundedRectangle(cornerRadius: Theme.Radius.card - 4, style: .continuous)
          .strokeBorder(Theme.ink2, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
          .background(
            Theme.surface2.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.Radius.card - 4, style: .continuous)
          )
          .overlay {
            Label("Do today", systemImage: "sun.max")
              .font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
              .padding(.horizontal, 10).frame(height: 26)
              .background(Theme.surface, in: Capsule())
          }
          .padding(.horizontal, 8).padding(.vertical, 2)
          .transition(.opacity)
          .allowsHitTesting(false)
      }
    }
    .animation(DS.animation(Theme.Motion.spring), value: dropping)
    // Inner target: wins over the Schedule card's "book the next free slot" drop for this area only.
    .dropDestination(for: String.self) { payload, _ in
      guard let p = payload.first, let task = Self.task(for: p, store: store) else { return false }
      CalendarDrag.shared.end()
      let change: (task: TaskItem?, unscheduled: [Block])?
      if let partId = TaskDragPayload.parse(p)?.partId {
        change = PartDrop.anytime(
          task: task, partId: partId, blocks: store.data.blocks, day: env.todayWorkDay, calendar: env.calendar, now: AppClock.now)
      } else {
        change = TaskRules.doTodayAnytime(
          task, blocks: store.data.blocks, day: env.todayWorkDay, calendar: env.calendar, now: AppClock.now)
      }
      guard let change else { return true }
      withAnimation(DS.animation(Theme.Motion.list)) { Self.apply(change, store: store, env: env) }
      return true
    } isTargeted: { dropping = $0 && Self.accepts(CalendarDrag.shared.payload) }
    .closesOnTaskDrag($listOpen)
  }

  /// Tasks (inbox, lists, Top Thing) and calendar blocks of a task. Unlinked blocks and events are rejected.
  static func accepts(_ payload: String?) -> Bool {
    guard let payload else { return true }
    return payload.hasPrefix("task:") || payload.hasPrefix("block:")
  }
  private static func task(for payload: String, store: DataStore) -> TaskItem? {
    if payload.hasPrefix("task:") { return TaskDragPayload.parse(payload).flatMap { store.task($0.taskId) } }
    guard payload.hasPrefix("block:"), let id = UUID(uuidString: String(payload.dropFirst(6))),
      let block = store.block(id), !block.kind.isReservation, let taskId = block.taskId
    else { return nil }
    return store.task(taskId)
  }
  /// Due today and unscheduled in one undo step; the calendar mirror drops the removed blocks' events, and
  /// Reminders picks up the new due date on its next sync (the task's `updatedAt` changes).
  private static func apply(_ change: (task: TaskItem?, unscheduled: [Block]), store: DataStore, env: AppEnvironment) {
    var cascade: [MilestoneRules.Change] = []
    let now = AppClock.now
    store.mutate { d in
      if var t = change.task, let i = d.tasks.firstIndex(where: { $0.id == t.id }) { t.updatedAt = now; d.tasks[i] = t }
      for b in change.unscheduled { if let i = d.blocks.firstIndex(where: { $0.id == b.id }) { d.blocks[i] = b } }
      cascade = MilestoneAutoCompleter.cascade(&d, now: now)
    }
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
    if !change.unscheduled.isEmpty { env.mirror(change.unscheduled) }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Anytime today").font(TodayType.card)
        Text("\(tasks.count)").font(Theme.Font.number(11, .medium)).foregroundStyle(Theme.muted)
        Spacer()
      }
      .padding(.horizontal, 16).frame(height: 44)
      Hairline()
      ScrollView {
        VStack(spacing: 0) {
          ForEach(tasks) { task in InboxRow(task: task, lineLimit: 1).overlay(alignment: .bottom) { Hairline() } }
        }
        .padding(.horizontal, 16)
      }
      .frame(maxHeight: 360)
    }
    .frame(width: 340)
    .fixedSize(horizontal: false, vertical: true)
  }
}

extension View {
  /// Closes a popover as soon as a task drag starts, so the drop targets under it can be reached.
  func closesOnTaskDrag(_ open: Binding<Bool>) -> some View {
    onReceive(CalendarDrag.shared.$payload) { p in
      guard open.wrappedValue, p?.hasPrefix("task:") == true else { return }
      // Next turn of the run loop: the drag session is already owned by AppKit by then.
      DispatchQueue.main.async { open.wrappedValue = false }
    }
  }
}
