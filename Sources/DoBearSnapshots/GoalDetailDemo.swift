import DoBearCore
import SwiftUI

/// Goal detail sheet for long content: a count-measured goal with a long title, milestone 1 done
/// (all four tasks ticked), dated and weighted milestones, inside 1100×720 and 1440×900 windows.
/// `--goal-detail` renders only these.
@MainActor enum GoalDetailDemo {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let now = AppClock.now
    var goal = Goal(title: "Train more often – three early gym sessions a week and one longer session at the weekend", targetValue: 30)
    goal.progressMeasure = .count; goal.unit = "session"; goal.seasonId = env.displayedSeason?.id
    let titles = ["Set up the routine (week 1)", "Find a rhythm: 10 sessions logged (end of week 3)",
                  "Go further: 20 sessions logged (end of week 5)", "The full block: 30 sessions logged (end of week 6)"]
    let marks = titles.enumerated().map { i, t in
      Milestone(goalId: goal.id, title: t, dueDate: Calendar.current.date(byAdding: .day, value: 7 * (i + 1), to: now), isDone: i == 0, order: i)
    }
    var tasks: [TaskItem] = []
    for (i, m) in marks.enumerated() {
      for j in 0..<3 {
        var t = TaskItem(title: "Step \(j + 1) for milestone \(i + 1): lift the planned sets and log them the same day", goalId: goal.id, milestoneId: m.id)
        if i == 0 { t.completedAt = now }
        tasks.append(t)
      }
    }
    store.mutate(undoable: false) { data in
      data.goals.append(goal); data.milestones += marks; data.tasks += tasks
    }
    // Sheet size AppKit gives the adaptive frame: ideal 920×680, capped by the window.
    for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
      let sheet = CGSize(width: min(920, size.width - 40), height: min(680, size.height - 40))
      let view = ZStack {
        Theme.canvas
        Color.black.opacity(0.35)
        GoalDetailView(goalId: goal.id).frame(width: sheet.width, height: sheet.height)
          .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
          .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      }
      try render("goal-detail-count-\(Int(size.width))x\(Int(size.height))", AnyView(view), size)
    }
    // Narrow case: the stacked single column.
    try render("goal-detail-count-narrow", AnyView(GoalDetailView(goalId: goal.id).frame(width: 620, height: 720)), CGSize(width: 620, height: 720))
  }
}
