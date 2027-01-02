import DoBearCore
import DoBearPlanner
import SwiftUI

/// Protected windows: "Protected · Early build time 8–10" filled first by the rule planner with that goal's tasks.
/// `--protected` renders only these.
@MainActor enum ProtectedDemo {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let cal = env.calendar
    let today = cal.startOfDay(for: AppClock.now)
    var day = cal.date(byAdding: .day, value: 1, to: today)!
    while !store.settings.planner.workDays.contains(cal.component(.weekday, from: day)) { day = cal.date(byAdding: .day, value: 1, to: day)! }
    let goal = Goal(seasonId: env.displayedSeason?.id, title: "Early build time", colorIndex: 5, priority: .worth)
    var window = Block(title: "Protected · Early build time", kind: .protected,
                       start: cal.date(bySettingHour: 8, minute: 0, second: 0, of: day)!,
                       end: cal.date(bySettingHour: 10, minute: 0, second: 0, of: day)!)
    window.protectedGoalId = goal.id
    window.goalId = goal.id
    let tasks = [TaskItem(title: "Write ten cold emails", goalId: goal.id, estimateMinutes: 30),
                 TaskItem(title: "Plan the day on paper", goalId: goal.id, estimateMinutes: 20),
                 TaskItem(title: "Fix one customer bug", goalId: goal.id, estimateMinutes: 45)]
    store.mutate(undoable: false) { d in
      d.settings.planner.hours.startMinute = 8 * 60
      d.goals.append(goal)
      d.tasks += tasks
      // Clear the window so the demo shows only what the planner put there.
      d.blocks.removeAll { $0.start < window.end && $0.end > window.start }
      d.blocks.append(window)
    }
    var input = env.input(DateInterval(start: day, duration: 86400), taskIDs: Set(tasks.map(\.id)))
    input.preferences.bufferMinutes = 0
    let plan = Planner.planWeek(input: input).changeSet
    let inside = plan.ops.compactMap(\.after).filter { $0.start >= window.start && $0.end <= window.end }
    // Check: every task of the goal landed inside the window.
    precondition(Set(inside.compactMap(\.taskId)) == Set(tasks.map(\.id)), "protected demo: tasks not placed in window")
    store.mutate(undoable: false) { $0.blocks += plan.ops.compactMap(\.after) }
    env.screen = .week
    env.period = .day
    env.selectedDate = day
    try render("protected-day", AnyView(RootView()), CGSize(width: 1360, height: 850))

    // Drag-to-create: a released 1:00–2:30 selection with its "create here" menu (drawn inline; popovers
    // are separate windows the harness can't capture).
    GridSelection.inlineMenu = true
    GridSelection.preset = DateInterval(start: cal.date(bySettingHour: 13, minute: 0, second: 0, of: day)!,
                                        end: cal.date(bySettingHour: 14, minute: 30, second: 0, of: day)!)
    try render("calendar-drag-create", AnyView(RootView()), CGSize(width: 1360, height: 850))
    GridSelection.preset = nil
    GridSelection.inlineMenu = false

    // The sheet scoped to a task, as "Make protected" on a task block opens it.
    let seed = ProtectedSeed(start: cal.date(bySettingHour: 13, minute: 0, second: 0, of: day)!, end: cal.date(bySettingHour: 14, minute: 30, second: 0, of: day)!,
                             goalId: goal.id, taskId: tasks[2].id)
    try render("protected-sheet-task", AnyView(ProtectedTimeSheet(seed: seed)), CGSize(width: 420, height: 470))
  }
}
