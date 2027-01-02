import DoBearCore
import DoBearPlanner
import SwiftUI

/// Round 10: rest day. The week with a marked rest day ("Rest" in its header) and a pending rest-day
/// proposal in the standard bar, plus the bar on its own. `--rest-day` renders only these.
@MainActor enum R10RestDayDemo {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let cal = env.calendar
    let week = cal.dateInterval(of: .weekOfYear, for: AppClock.now)!
    // Mark the first work day with blocks as rest, then propose clearing the next one.
    let days = (0..<7).map { cal.date(byAdding: .day, value: $0, to: week.start)! }
    let today = cal.startOfDay(for: AppClock.now)
    let busy = days.filter { d in d > today && store.blocks.contains { cal.isDate($0.start, inSameDayAs: d) && $0.completedAt == nil && !$0.isPinned } }
    let target = busy.last ?? days[4]
    store.mutate(undoable: false) { $0.settings.planner.restDays = [days[0]] }
    let plan = RestDay.propose(day: target, input: env.input(DateInterval(start: target, end: cal.date(byAdding: .day, value: 8, to: target)!)))
    var set = plan.changeSet
    store.propose(set)
    env.screen = .week
    env.period = .week
    env.selectedDate = target
    try render("r10-rest-day-week", AnyView(RootView()), CGSize(width: 1360, height: 850))
    set = store.pendingChangeSet ?? set
    try render("r10-rest-day-bar", AnyView(ChangeReview(proposal: set, docked: true).frame(width: 720)), CGSize(width: 760, height: 90))
    store.propose(nil)
  }
}
