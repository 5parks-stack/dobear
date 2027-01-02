import AppKit
import DoBearCore
import SwiftUI

/// Goal kinds: an outcome preparing (topics, exam, scores), one awaiting its result, one resolved, a project, a
/// stretch and a keep-up goal, plus the editor for an outcome. `--goal-kinds` renders only these. Invented data.
@MainActor enum GoalKindsDemo {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let now = AppClock.now
    let cal = Calendar.current
    func day(_ n: Int, _ h: Int = 9) -> Date { cal.date(bySettingHour: h, minute: 0, second: 0, of: cal.date(byAdding: .day, value: n, to: now)!)! }
    let season = env.displayedSeason?.id

    var cloud = Goal(title: "Cloud architect exam", colorIndex: 2, now: day(-20)); cloud.kind = .outcome; cloud.seasonId = season
    cloud.targetText = "80%"; cloud.prediction = "75%"; cloud.weeklyHours = 6
    var topics = [Milestone]()
    for (i, (t, c, ago)) in [("Networking", 4, 3), ("Security", 2, 18), ("Databases", 1, 30), ("Cost control", 3, 5), ("Storage", 5, 2)].enumerated() {
      var m = Milestone(goalId: cloud.id, title: t, order: i, now: day(-20)); m.confidence = c; m.lastReviewedAt = day(-ago); topics.append(m)
    }
    let paper1 = Milestone(goalId: cloud.id, title: "Paper 1", dueDate: day(16), isPinned: true, order: 10)
    let paper2 = Milestone(goalId: cloud.id, title: "Paper 2", dueDate: day(18), isPinned: true, order: 11)
    let scores = [("58/90", -18), ("64%", -10), ("71%", -3)].compactMap { GoalLogEntry.score($0.0, goalId: cloud.id, date: day($0.1)) }

    var dataLaw = Goal(title: "Data protection assessment", colorIndex: 4, now: day(-30)); dataLaw.kind = .outcome; dataLaw.seasonId = season
    dataLaw.targetText = "Merit"
    let assessment = Milestone(goalId: dataLaw.id, title: "Assessment", dueDate: day(-9), isPinned: true, order: 0)
    let leftover = TaskItem(title: "Map where customer data lives", goalId: dataLaw.id, estimateMinutes: 60, now: day(-12))
    let leftoverBlock = Block(title: "Map where customer data lives", taskId: leftover.id, goalId: dataLaw.id, start: day(2, 10), end: day(2, 11))

    var sales = Goal(title: "Sales certificate", colorIndex: 1, now: day(-40)); sales.kind = .outcome; sales.seasonId = season
    sales.targetText = "75%"; sales.prediction = "70%"
    sales.result = ScoreText.result("81%", target: "75%", date: day(-2)); sales.completedAt = day(-2)
    let testDay = Milestone(goalId: sales.id, title: "Test day", dueDate: day(-12), isPinned: true, order: 0)

    var launch = Goal(title: "Launch the booking page", colorIndex: 5, now: day(-25)); launch.kind = .project; launch.seasonId = season
    launch.weeklyHours = 5; launch.targetHours = 40
    let shipped = [GoalLogEntry(goalId: launch.id, kind: .shipped, date: day(-12), text: "Public shop pages"),
                   GoalLogEntry(goalId: launch.id, kind: .shipped, date: day(-4), text: "Online deposits")]
    var launchTask = TaskItem(title: "Cancellation page", goalId: launch.id, estimateMinutes: 120, now: day(-3)); launchTask.completedAt = day(-1, 12)
    var launchBlock = Block(title: "Cancellation page", taskId: launchTask.id, goalId: launch.id, start: day(-1, 10), end: day(-1, 12))
    launchBlock.completedAt = day(-1, 12)

    var talk = Goal(title: "Sell to barber chains", colorIndex: 6, now: day(-14)); talk.kind = .stretch; talk.seasonId = season; talk.targetValue = 2
    let steps = ["Email one chain", "Phone a chain’s owner", "Pitch in person"].enumerated().map { i, t in
      Milestone(goalId: talk.id, title: t, isDone: i == 0, order: i)
    }
    let attempts = [GoalLogEntry(goalId: talk.id, milestoneId: steps[0].id, kind: .attempt, date: day(-6), text: steps[0].title, outcome: .yes, before: 4, after: 2),
                    GoalLogEntry(goalId: talk.id, milestoneId: steps[1].id, kind: .attempt, date: day(-1), text: steps[1].title, outcome: .partly, before: 4, after: 3)]

    var sleep = Goal(title: "Sleep", colorIndex: 3, now: day(-60)); sleep.kind = .keepUp; sleep.seasonId = season
    sleep.unit = "h"; sleep.bandMin = 7; sleep.bandMax = 9
    let hours: [Double] = [7.5, 8, 6.5, 7.2, 8.1, 6.8, 7.4]
    let checks = hours.enumerated().map { i, v -> GoalLogEntry in
      GoalLogEntry(goalId: sleep.id, kind: .checkIn, date: day(-7 * (7 - i)), text: "\(v) h", value: v)
    }

    store.mutate(undoable: false) { d in
      d.goals += [cloud, dataLaw, sales, launch, talk, sleep]
      d.milestones += topics + [paper1, paper2, assessment, testDay] + steps
      d.tasks += [leftover, launchTask]
      d.blocks += [leftoverBlock, launchBlock]
      d.goalLogList += scores + shipped + attempts + checks
    }

    let size = CGSize(width: 1100, height: 1100)
    for (name, g) in [("outcome-preparing", cloud), ("outcome-awaiting", dataLaw), ("outcome-resolved", sales),
                      ("project", launch), ("stretch", talk), ("keep-up", sleep)] {
      try render("goal-kinds/\(name)", AnyView(GoalDetailView(goalId: g.id).frame(width: size.width, height: size.height)), size)
    }
    try render("goal-kinds/editor-outcome", AnyView(GoalEditor(goal: cloud)), CGSize(width: 620, height: 700))
    try render("goal-kinds/revision-plan", AnyView(RevisionPlanSheet(goal: cloud)), CGSize(width: 600, height: 520))
    try render("goal-kinds/goals-list", AnyView(GoalsView().frame(width: 1280, height: 900)), CGSize(width: 1280, height: 900))
  }
}
