import DoBearCore
import XCTest

@testable import DoBearPlanner

/// One test per number bug of the QA pass. `FiguresAgreeTests` checks the screens
/// against each other.
final class QAFixesNumbersTests: XCTestCase {
  private var cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.firstWeekday = 2
    return c
  }()
  private func at(_ month: Int, _ day: Int, _ hour: Double = 0, year: Int = 2026) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day))!.addingTimeInterval(hour * 3600)
  }
  private lazy var season = Season(title: "Season 2", start: at(11, 2), end: at(1, 25, year: 2027))
  /// Wednesday 23 December, 10:30.
  private lazy var now = at(12, 23, 10.5)
  private lazy var week = DateInterval(start: at(12, 21), end: at(12, 28))

  private func block(_ title: String, _ day: Int, _ from: Double, _ to: Double, task: TaskItem? = nil, goal: UUID? = nil, done: Bool = false,
                     kind: BlockKind = .task) -> Block {
    Block(title: title, taskId: task?.id, goalId: goal ?? task?.goalId, kind: kind, start: at(12, day, from), end: at(12, day, to),
          completedAt: done ? at(12, day, to) : nil)
  }
  private func session(_ day: Int, _ from: Double, _ to: Double, goal: UUID? = nil, task: UUID? = nil, block: UUID? = nil) -> FocusSession {
    var s = FocusSession(title: "Focus", blockId: block, taskId: task, goalId: goal, start: at(12, day, from), plannedMinutes: Int((to - from) * 60))
    s.end = at(12, day, to)
    return s
  }
  private func input(_ blocks: [Block], tasks: [TaskItem] = [], events: [ExternalEvent] = []) -> PlanningInput {
    var i = PlanningInput(interval: week, now: now, calendar: cal, preferences: PlannerPreferences(bufferMinutes: 0, freezeHorizonMinutes: 0))
    i.blocks = blocks
    i.tasks = tasks
    i.events = events
    return i
  }
  private func trajectory(_ goal: Goal, _ marks: [Milestone] = [], tasks: [TaskItem] = [], blocks: [Block] = [], sessions: [FocusSession] = []) -> Trajectory {
    Analytics.trajectory(goal: goal, season: season, milestones: marks, blocks: blocks, week: week, today: now, calendar: cal, sessions: sessions, tasks: tasks)
  }

  // Item 1
  func testASeasonEndsOnItsLastDay() {
    XCTAssertEqual(Season.lastDay(start: season.start, end: season.end, calendar: cal), at(1, 24, year: 2027))
    XCTAssertEqual(Season.lastDay(start: at(11, 2), end: at(11, 2), calendar: cal), at(11, 2), "never before the start")
  }

  // Item 5
  func testSupportHoursFollowTheTimeRule() {
    let goal = UUID()
    let ticked = TaskItem(title: "Read chapter 4", goalId: goal, estimateMinutes: 45, completedAt: at(12, 22, 12))
    let open = TaskItem(title: "Card payments", goalId: goal, estimateMinutes: 60)
    let focus = session(21, 14, 14.5, task: open.id)
    let hours = SupportHours.hours(goal: goal, blocks: [], sessions: [focus], tasks: [ticked, open], week: week)
    XCTAssertEqual(hours, 1.25, accuracy: 1e-6, "a ticked task without a block, and focus linked only to a task")
    var g = Goal(id: goal, title: "Exam")
    g.weeklyHours = 5
    XCTAssertEqual(trajectory(g, tasks: [ticked, open], sessions: [focus]).doneHours, hours, accuracy: 1e-9)
    let burn = GoalPage.burnUp(goal: g, season: season, milestones: [], tasks: [ticked, open], blocks: [], sessions: [focus], today: now, calendar: cal)
    XCTAssertEqual(burn.doneHours, hours, accuracy: 1e-6)
  }

  // Item 6
  func testOverlappingTimeCountsOnce() {
    let exam = UUID(), other = UUID()
    let mock = TaskItem(title: "Mock exam 2", goalId: exam, estimateMinutes: 90, completedAt: at(12, 22, 15))
    let done = block("Mock exam 2", 22, 13.5, 15, task: mock, done: true)
    // 1:30 to 3:25 beside the block's 1:30 to 3:00: only the last 25 minutes are new.
    let focus = session(22, 13.5, 13.5 + 115.0 / 60, goal: exam)
    func hours(_ goal: UUID?, _ blocks: [Block], _ sessions: [FocusSession]) -> Double {
      Analytics.creditedHours(goal: goal, blocks: blocks, sessions: sessions, tasks: [mock], in: week)
    }
    XCTAssertEqual(hours(exam, [done], [focus]), 115.0 / 60, accuracy: 1e-6)
    // The same minutes never count for two goals either, so goals add up to the total.
    let elsewhere = session(22, 14, 15.5, goal: other)
    XCTAssertEqual(hours(other, [done], [elsewhere]), 0.5, accuracy: 1e-6)
    XCTAssertEqual(hours(nil, [done], [elsewhere]), hours(exam, [done], [elsewhere]) + hours(other, [done], [elsewhere]), accuracy: 1e-9)
    // Two finished blocks and two sessions over each other.
    let a = block("A", 21, 9, 10, goal: other, done: true), b = block("B", 21, 9.5, 11, goal: other, done: true)
    XCTAssertEqual(hours(other, [a, b], [session(21, 10, 11.5, goal: other), session(21, 11, 12, goal: other)]), 3, accuracy: 1e-6)
    XCTAssertEqual(hours(other, [block("Hold", 21, 9, 12, goal: other, done: true, kind: .protected)], []), 0, "reservations are not work")
    // Starting together: the shorter block keeps its time, and the order of the records doesn’t matter.
    let short = block("Short", 21, 9, 10, goal: exam, done: true), long = block("Long", 21, 9, 11, goal: other, done: true)
    for pair in [[short, long], [long, short]] {
      XCTAssertEqual(Analytics.creditedHours(goal: exam, blocks: pair, sessions: [], tasks: [], in: week), 1, accuracy: 1e-6)
      XCTAssertEqual(Analytics.creditedHours(goal: other, blocks: pair, sessions: [], tasks: [], in: week), 1, accuracy: 1e-6)
    }
    // Focus on an open task inside another goal’s finished block belongs to the task.
    let open = TaskItem(title: "Payments", goalId: exam, estimateMinutes: 60)
    let inside = session(21, 9.5, 10, task: open.id)
    XCTAssertEqual(Analytics.creditedHours(goal: nil, blocks: [long], sessions: [inside], tasks: [open], in: week), 2, accuracy: 1e-6)
    XCTAssertEqual(Analytics.creditedHours(goal: exam, blocks: [long], sessions: [inside], tasks: [open], in: week), 0.5, accuracy: 1e-6)
  }

  // Item 7
  func testADayIsOverOnlyWhenItsWorkDoesNotFit() {
    func over(_ blocks: [Block], events: [ExternalEvent] = [], tasks: [TaskItem] = []) -> Int {
      Analytics.capacity(day: now, input: input(blocks, tasks: tasks, events: events)).overbookedMinutes
    }
    let gym = block("Gym", 23, 6, 7), reading = block("Read", 23, 21, 21.75)
    XCTAssertEqual(over([gym, reading]), 0, "work outside work hours on a day with room")
    let full = ExternalEvent(id: "e", calendarId: "c", calendarTitle: "Work", title: "Offsite", start: at(12, 23, 0), end: at(12, 23, 20),
                             isAllDay: false, isPrivate: false)
    XCTAssertEqual(over([reading], events: [full]), 45, "no room left for it")
    XCTAssertEqual(over([block("A", 23, 10, 12), block("B", 23, 11, 13)]), 60, "a clash is over whatever else is free")
    var habit = TaskItem(title: "Read before bed")
    habit.habitId = UUID()
    XCTAssertEqual(over([block("Read before bed", 23, 21, 21.75, task: habit)], events: [full], tasks: [habit]), 0, "habits never are")
  }

  // Item 8
  func testNothingPlannedForLaterTodayIsOverdueOrRolledOver() {
    let running = TaskItem(title: "Fix the bug", dueDate: at(12, 23, 9.5)), later = TaskItem(title: "Pricing page", dueDate: at(12, 23, 15))
    var habit = TaskItem(title: "No phone", dueDate: at(12, 23, 7))
    habit.habitId = UUID()
    let missed = TaskItem(title: "Cold calls", dueDate: at(12, 23, 8)), late = TaskItem(title: "Company return", dueDate: at(12, 20))
    let tasks = [running, later, habit, missed, late]
    var moved = block("Pricing page", 23, 15, 16.5, task: later)
    moved.moveCount = 2
    let blocks = [block("Fix the bug", 23, 9.5, 11, task: running), moved, block("No phone", 23, 7, 8, task: habit), block("Cold calls", 23, 8, 9, task: missed)]
    let overdue = Analytics.insights(input: input(blocks, tasks: tasks)).filter { $0.kind == .overdue }.map(\.recordID)
    XCTAssertEqual(overdue, [late.id])
    let day = DateInterval(start: at(12, 23), end: at(12, 24))
    let summary = WeeklyReview.summary(tasks: tasks, blocks: blocks, milestones: [], period: day, now: now, calendar: cal)
    XCTAssertEqual(summary.slipped.map(\.id), [missed.id], "only the block that is really over")
  }

  // Item 11
  func testFocusTimeLeavesOutBreaksAndCountsOverlapOnce() {
    var pomodoro = session(22, 13.5, 13.5 + 115.0 / 60)
    var config = PomodoroConfig.classic
    config.roundsCompleted = 4
    pomodoro.pomodoro = config
    XCTAssertEqual(TimeCredit.focusHours([pomodoro], in: week), 100.0 / 60, accuracy: 1e-6, "four rounds of 25 minutes")
    var ticked = session(22, 9, 10)
    ticked.credited = true
    XCTAssertEqual(TimeCredit.focusHours([ticked], in: week), 0, "ticking a block isn’t focus")
    XCTAssertEqual(TimeCredit.focusHours([session(21, 9, 10), session(21, 9.5, 10.5)], in: week), 1.5, accuracy: 1e-6)
    // A session over midnight is shared between the two days.
    let overnight = session(21, 23, 25)
    let days = [21, 22].map { TimeCredit.focusHours([overnight], in: DateInterval(start: at(12, $0), end: at(12, $0 + 1))) }
    XCTAssertEqual(days[0], 1, accuracy: 1e-6)
    XCTAssertEqual(days[1], 1, accuracy: 1e-6)
  }

  // Item 12
  func testOnlyFinishedBlocksCountTowardsCompletion() {
    let task = TaskItem(title: "T")
    let blocks = [block("Gym", 23, 6, 7, task: task, done: true), block("Running", 23, 9.5, 11, task: task), block("Later", 23, 15, 16, task: task)]
    let day = DateInterval(start: at(12, 23), end: at(12, 24))
    XCTAssertEqual(WeeklyReview.completion(blocks, in: day, now: now).fraction, 1)
    XCTAssertEqual(WeeklyReview.completion(blocks, in: day, now: at(12, 23, 12)).fraction, 0.5, "it counts once its time is over")
    XCTAssertNil(WeeklyReview.completion([blocks[2]], in: day, now: now).fraction)
    let midnight = Block(title: "Next day", taskId: task.id, start: at(12, 24), end: at(12, 24, 1), completedAt: at(12, 24, 1))
    XCTAssertEqual(WeeklyReview.completion([midnight], in: day, now: at(12, 25)).total, 0, "the end of the day is the next day")
  }

  // Item 13
  func testRecapHoursAreTheGoalPageTotal() {
    let goal = Goal(seasonId: season.id, title: "Customers")
    let calls = TaskItem(title: "Calls", goalId: goal.id, estimateMinutes: 120, completedAt: at(12, 22, 11)), open = TaskItem(title: "Payments", goalId: goal.id, estimateMinutes: 60)
    let blocks = [block("Calls", 22, 9, 11, task: calls, done: true)], sessions = [session(21, 14, 15, task: open.id)]
    let recap = Analytics.recap(season: season, sessions: sessions, goals: [goal], blocks: blocks, tasks: [calls, open], calendar: cal)
    XCTAssertEqual(recap.minutesByGoal[goal.id] ?? 0, 180, accuracy: 1e-6)
    let burn = GoalPage.burnUp(goal: goal, season: season, milestones: [], tasks: [calls, open], blocks: blocks, sessions: sessions, today: now, calendar: cal)
    XCTAssertEqual(burn.doneHours, 3, accuracy: 1e-6)
    XCTAssertEqual(recap.focusedHours, 1, accuracy: 1e-6, "focus is only what was really focused")
  }

  // Item 14
  func testRecapSaysTheHoursOnce() {
    for kind in GoalKind.allCases {
      var goal = Goal(title: "G")
      goal.kind = kind
      var decided = goal
      decided.result = GoalResult(text: "82%", hit: true, date: now)
      for g in kind == .outcome ? [goal, decided] : [goal] {
        let line = GoalKindRules.recapLine(goal: g, season: DateInterval(start: season.start, end: season.end), log: [], hours: 2.5, fraction: 0.5)
        let below = GoalKindRules.recapHoursBelow(goal: g, hours: 2.5)
        let times = [line, below ?? ""].joined(separator: "\n").components(separatedBy: TimeFormat.duration(hours: 2.5)).count - 1
        XCTAssertEqual(times, 1, "\(kind): \(line) / \(below ?? "nothing")")
      }
    }
  }

  // Item 15
  func testWeeklyGoalsDrawASeasonLineThatNeverFalls() {
    var goal = Goal(seasonId: season.id, title: "Side project", now: season.start)
    goal.kind = .project
    goal.weeklyHours = 2
    let blocks = [2, 9, 21, 22].map { block("Build", $0, 9, 11, goal: goal.id, done: true) }
    let span = DateInterval(start: season.start, end: season.end)
    func points(_ now: Date) -> [InsightCharts.ProgressPoint] {
      InsightCharts.progress(goal: goal, season: season, span: span, milestones: [], tasks: [], blocks: blocks, sessions: [], now: now, calendar: cal)
    }
    let all = points(now), actual = all.compactMap(\.actual), expected = all.map(\.expected)
    XCTAssertEqual(expected, expected.sorted())
    XCTAssertEqual(actual, actual.sorted())
    XCTAssertEqual(expected.last ?? 0, 1, accuracy: 0.01, "all of it is due by the end")
    XCTAssertEqual(actual.last ?? 0, 8.0 / 24, accuracy: 1e-6, "8 h of 12 weeks at 2 h")
    // Dated milestones already give such a goal a season line.
    XCTAssertNil(GoalKindRules.weeklyAmount(goal: goal, milestones: [Milestone(goalId: goal.id, title: "Launch", dueDate: at(1, 10, year: 2027))]))
  }

  func testTheProgressChartEndsAtTheGoalsOwnNumber() {
    var goal = Goal(seasonId: season.id, title: "Write", now: season.start)
    goal.progressMeasure = .hours
    goal.targetHours = 20
    let other = UUID(), call = TaskItem(title: "Call", goalId: other, estimateMinutes: 60)
    let callBlock = block("Call", 21, 13, 14, task: call)
    // Shared time: with another goal's block, and with focus on another goal's task that is known only through its block.
    let blocks = [block("Write", 21, 9, 12, goal: goal.id, done: true), block("Other", 21, 8, 10, goal: other, done: true), callBlock]
    let sessions = [session(21, 13, 15, goal: goal.id), session(21, 13, 13.5, block: callBlock.id)]
    let points = InsightCharts.progress(goal: goal, season: season, span: DateInterval(start: season.start, end: season.end), milestones: [], tasks: [call],
                                        blocks: blocks, sessions: sessions, now: now, calendar: cal)
    let t = trajectory(goal, tasks: [call], blocks: blocks, sessions: sessions)
    XCTAssertEqual(t.totalHours, 3.5, accuracy: 1e-6)
    XCTAssertEqual(points.last { $0.actual != nil }?.actual ?? 0, t.progressFraction, accuracy: 1e-9)
  }

  // Item 18
  func testACountedGoalGoesByItsCount() {
    var goal = Goal(seasonId: season.id, title: "Asleep by 22:30", targetValue: 60, unit: "nights", progressValue: 39, now: season.start)
    goal.progressMeasure = .count
    let tasks = (0..<7).map { TaskItem(title: "Night \($0)", goalId: goal.id, completedAt: $0 < 5 ? at(12, 10) : nil) }
    let t = trajectory(goal, tasks: tasks)
    XCTAssertEqual(t.progressFraction, 0.65, accuracy: 1e-9, "39 of 60, not 5 tasks of 7")
    XCTAssertEqual(t.gapPoints, 65 - Percent.whole(t.expectedFraction), "pace comes from the same number")
    goal.progressValue = 0
    XCTAssertEqual(trajectory(goal, tasks: tasks).progressFraction, 5.0 / 7, accuracy: 1e-9, "nobody counts by hand: tasks still move it")
  }

  // Item 23
  func testOneRoundingRuleForPercentages() {
    XCTAssertEqual(Percent.text(0.625), "63%")
    XCTAssertEqual(Percent.text(0.624), "62%")
    XCTAssertEqual(Percent.text(.nan), "0%")
    XCTAssertEqual(GoalKindRules.recapLine(goal: Goal(title: "G"), season: week, log: [], hours: 1, fraction: 0.625), "1 h · 63%")
    XCTAssertEqual(Analytics.paceText(progress: 0.625, expected: 0.6), "3% ahead of plan", "the gap between the two figures shown")
  }

  // Items 31 and 36
  func testAProjectHeadline() {
    var goal = Goal(seasonId: season.id, title: "Customers", now: season.start)
    goal.kind = .project
    goal.weeklyHours = 8
    let marks = [(1, true), (28, false), (30, false)].map { Milestone(goalId: goal.id, title: "M\($0.0)", dueDate: at(12, $0.0), isDone: $0.1) }
    let one = trajectory(goal, marks)
    XCTAssertEqual(one.headline, "1 of 1 milestone due by now is done, 0 min of 8 h this week".replacingOccurrences(of: "0 min of 8 h", with: TimeFormat.progress(doneHours: 0, plannedHours: 8)))
    XCTAssertEqual(one.pageHeadline, "1 of 1 milestone due by now is done", "the goal page shows the hours elsewhere")
    var two = marks
    two[1].dueDate = at(12, 2)
    XCTAssertEqual(trajectory(goal, two).pageHeadline, "1 of 2 milestones due by now are done")
    XCTAssertEqual(trajectory(goal).pageHeadline, "0 h of 24 h in 3 weeks", "what its status is judged on; this week's hours are shown elsewhere")
  }

  /// A season started late in the week has its first sessions still ahead: nothing has been missed yet.
  func testSessionsStillToComeAreNotLosingGround() {
    let goal = Goal(seasonId: season.id, title: "Read")
    func qualifier(at day: Int, _ blocks: [Block]) -> Trajectory.Qualifier? {
      let begun = Season(title: "S", start: at(12, day), end: at(1, 25, year: 2027))
      let monday = cal.dateInterval(of: .weekOfYear, for: at(12, day))!
      return Analytics.trajectory(goal: goal, season: begun, milestones: [], blocks: blocks, week: monday, today: at(12, day, 12), calendar: cal,
                                  sessions: [], tasks: []).qualifier
    }
    let missed = Block(title: "Read", goalId: goal.id, start: at(12, 18, 9), end: at(12, 18, 11))
    let ahead = Block(title: "Read", goalId: goal.id, start: at(12, 18, 15), end: at(12, 18, 17))
    XCTAssertNil(qualifier(at: 18, [ahead]))
    XCTAssertEqual(qualifier(at: 18, [missed]), .slipping)
  }
}
