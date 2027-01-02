import XCTest
import DoBearCore
import DoBearPlanner
@testable import DoBearAI

final class TaskDraftingTests: XCTestCase {
  // MARK: Title / note split

  func testLongTitleMovesExplanationToNote() {
    let raw = "Do the daily 5-minute workout right after a fixed anchor, such as morning coffee"
    let s = TaskText.split(raw)
    XCTAssertLessThanOrEqual(s.title.split(separator: " ").count, 6)
    XCTAssertEqual(s.title, "Do the daily 5-minute workout")
    XCTAssertTrue(s.note.contains("fixed anchor, such as morning coffee"))
  }

  func testShortTitleUnchangedAndNoteKept() {
    let s = TaskText.split("Daily 5-min workout", note: "Right after coffee")
    XCTAssertEqual(s.title, "Daily 5-min workout")
    XCTAssertEqual(s.note, "Right after coffee")
    XCTAssertEqual(TaskText.split("Fix sign-in").note, "")
  }

  func testSplitCutsAtColonAndDropsTrailingStopwords() {
    XCTAssertEqual(TaskText.split("Draft a simple gym plan: 2 upper and 2 lower sessions").title, "Draft a simple gym plan")
    XCTAssertEqual(TaskText.split("Pick 4 fixed gym days and times and block them").title, "Pick 4 fixed gym days")
  }

  // MARK: Duration parsing

  func testDurationParsing() {
    XCTAssertEqual(TaskText.minutes(in: "Do the 5-minute workout"), 5)
    XCTAssertEqual(TaskText.minutes(in: "Read 30 min"), 30)
    XCTAssertEqual(TaskText.minutes(in: "Call 99999999999999999999999 min"), 600)
    XCTAssertEqual(TaskText.minutes(in: "Deep work 1h"), 60)
    XCTAssertEqual(TaskText.minutes(in: "Study 1.5 hours"), 90)
    XCTAssertEqual(TaskText.minutes(in: "Long run 1h 30m"), 90)
    XCTAssertEqual(TaskText.minutes(in: "Run a 10-minute review"), 10)
    XCTAssertNil(TaskText.minutes(in: "Complete this week's 4 gym sessions"))
    XCTAssertNil(TaskText.minutes(in: "Pick 4 fixed gym days"))
  }

  func testEstimateFallsBackToTitle() {
    XCTAssertEqual(TaskText.estimate(title: "Daily 5-min workout", proposed: nil), 5)
    XCTAssertEqual(TaskText.estimate(title: "Daily 5-min workout", proposed: 2), 5)
    XCTAssertEqual(TaskText.estimate(title: "Write invite", proposed: 20), 20)
    XCTAssertEqual(TaskText.estimate(title: "Write invite"), 30)
  }

  // MARK: Season draft validation

  func testMilestoneTasksCarryNoteAndMinutes() throws {
    let json = #"{"milestones":[{"title":"Habit started","tasks":[{"title":"Do the daily 5-minute workout right after a fixed anchor, such as morning","note":null,"minutes":5},{"title":"Daily 5-min workout","note":"After coffee","minutes":null}]}]}"#
    guard case .milestones(let m) = try SeasonSkills.validate(Data(json.utf8), skill: .draftMilestones) else { return XCTFail() }
    XCTAssertEqual(m[0].tasks[0].title, "Do the daily 5-minute workout")
    XCTAssertEqual(m[0].tasks[0].minutes, 5)
    XCTAssertFalse(m[0].tasks[0].note.isEmpty)
    XCTAssertEqual(m[0].tasks[1].minutes, 5)
    XCTAssertEqual(m[0].tasks[1].note, "After coffee")
    XCTAssertTrue(SeasonSkills.instructions(.draftMilestones).contains("\"note\""))
  }

  // MARK: First-week planner

  func input(hours: WorkHours = WorkHours(startMinute: 9 * 60, endMinute: 90)) -> PlanningInput {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
    var prefs = PlannerPreferences(); prefs.hours = hours; prefs.workDays = Set(1...7)
    let start = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    return PlanningInput(interval: DateInterval(start: start, duration: 7 * 86400), now: start, calendar: cal, preferences: prefs)
  }

  func testPlannerNeverOverlapsAndRespectsCaps() {
    let goals = (0..<3).map { _ in UUID() }
    let tasks = (0..<50).map { i in TaskItem(title: "Task \(i)", goalId: goals[i % 3], estimateMinutes: [5, 45, 90, 30][i % 4]) }
    var inp = input()
    let busy = Block(title: "Busy", start: inp.interval.start.addingTimeInterval(9.5 * 3600), end: inp.interval.start.addingTimeInterval(11 * 3600))
    inp.blocks = [busy]
    let limits = FirstWeekPlanner.Limits()
    let plan = FirstWeekPlanner.plan(input: inp, tasks: tasks, limits: limits)
    let blocks = plan.ops.compactMap(\.after)
    XCTAssertFalse(blocks.isEmpty)
    XCTAssertLessThanOrEqual(blocks.count, limits.maxTasks)
    let buffer = Double(inp.preferences.bufferMinutes) * 60
    for (i, a) in blocks.enumerated() {
      XCTAssertFalse(a.start < busy.end + buffer && a.end > busy.start - buffer, "overlaps existing block")
      for b in blocks[(i + 1)...] { XCTAssertFalse(a.start < b.end && a.end > b.start, "overlap") }
    }
    // Inside free time (work hours).
    let free = FreeTime.intervals(input: inp)
    for b in blocks { XCTAssertTrue(free.contains { $0.start <= b.start && $0.end >= b.end }) }
    // Daily cap and per-goal cap.
    let byDay = Dictionary(grouping: blocks) { inp.calendar.startOfDay(for: $0.start) }
    for (_, list) in byDay {
      XCTAssertLessThanOrEqual(list.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }, limits.dailyMinutes)
      XCTAssertLessThanOrEqual(list.count, limits.perDay)
    }
    for g in goals { XCTAssertLessThanOrEqual(blocks.filter { $0.goalId == g }.count, limits.perGoal) }
    // Block length follows the estimate, including 5 minutes.
    XCTAssertTrue(blocks.contains { $0.end.timeIntervalSince($0.start) == 300 })
  }

  func testWithoutOverlapsDropsClashes() {
    let s = Date(timeIntervalSince1970: 0)
    let a = Block(title: "A", start: s, end: s + 3600), b = Block(title: "B", start: s + 1800, end: s + 5400)
    let c = Block(title: "C", start: s + 7200, end: s + 9000)
    let plan = ChangeSet(source: .ai, title: "", ops: [a, b, c].map { ChangeOp(kind: .add, before: nil, after: $0, reason: "") })
    XCTAssertEqual(FirstWeekPlanner.withoutOverlaps(plan, busy: []).ops.compactMap(\.after?.title), ["A", "C"])
    XCTAssertEqual(FirstWeekPlanner.withoutOverlaps(plan, busy: [DateInterval(start: s + 7000, duration: 600)]).ops.count, 1)
  }

  /// Setup's first week follows each goal's hours a week: key tasks first, then goal sessions, spread over the days.
  func testHoursPlanFillsEachGoalsWeeklyHours() {
    let cfa = UUID(), dance = UUID()
    let tasks = [TaskItem(title: "Ethics readings", goalId: cfa, estimateMinutes: 180), TaskItem(title: "Quant set", goalId: cfa, estimateMinutes: 120)]
    let inp = input(hours: WorkHours(startMinute: 9 * 60, endMinute: 22 * 60))
    let plan = FirstWeekPlanner.planHours(input: inp, budgets: [
      .init(goalId: cfa, title: "Pass CFA Level I", minutes: 24 * 60, tasks: tasks),
      .init(goalId: dance, title: "Dance show", minutes: 6 * 60, tasks: []),
    ])
    let blocks = plan.ops.compactMap(\.after)
    func minutes(_ g: UUID) -> Int { blocks.filter { $0.goalId == g }.reduce(0) { $0 + $1.minutes } }
    XCTAssertGreaterThanOrEqual(minutes(cfa), 24 * 60 - 25)
    XCTAssertLessThanOrEqual(minutes(cfa), 24 * 60 + 25)
    XCTAssertGreaterThanOrEqual(minutes(dance), 6 * 60 - 25)
    // Key tasks are placed whole; sessions fill the rest.
    XCTAssertEqual(blocks.first { $0.taskId == tasks[0].id }?.minutes, 180)
    XCTAssertTrue(blocks.contains { $0.goalId == dance && $0.taskId == nil })
    // No overlaps, all inside free time, spread over most of the week.
    let free = FreeTime.intervals(input: inp)
    for (i, a) in blocks.enumerated() {
      XCTAssertTrue(free.contains { $0.start <= a.start && $0.end >= a.end })
      for b in blocks[(i + 1)...] { XCTAssertFalse(a.start < b.end && a.end > b.start, "overlap") }
    }
    XCTAssertGreaterThanOrEqual(Set(blocks.map { inp.calendar.startOfDay(for: $0.start) }).count, 6)
    XCTAssertEqual(FirstWeekPlanner.freeMinutes(input: inp) > 30 * 60, true)
  }

  func testHoursPlanStopsWhenTheWeekIsFull() {
    let g = UUID()
    let inp = input(hours: WorkHours(startMinute: 9 * 60, endMinute: 11 * 60))
    let plan = FirstWeekPlanner.planHours(input: inp, budgets: [.init(goalId: g, title: "Big goal", minutes: 40 * 60, tasks: [])])
    let total = plan.ops.compactMap(\.after).reduce(0) { $0 + $1.minutes }
    XCTAssertLessThanOrEqual(total, FirstWeekPlanner.freeMinutes(input: inp))
    XCTAssertGreaterThan(total, 0)
  }
  func testSeparateSessionsIgnoreBundledEstimateAndRespectDays() {
    let g = UUID()
    let inp = input(hours: WorkHours(startMinute: 540, endMinute: 1080))
    let bundle = TaskItem(title: "All sessions", goalId: g, estimateMinutes: 180)
    let plan = FirstWeekPlanner.planHours(input: inp, budgets: [
      .init(goalId: UUID(), title: "Flexible", minutes: 600, tasks: []),
      .init(goalId: g, title: "Workout", minutes: 180, tasks: [bundle], sessions: 3, days: [2,4,6])
    ])
    let blocks = plan.ops.compactMap(\.after)
    let sessions = blocks.filter { $0.goalId == g }
    XCTAssertEqual(sessions.map { inp.calendar.component(.weekday, from: $0.start) }, [2,4,6])
    XCTAssertTrue(sessions.allSatisfy { $0.minutes == 60 && $0.taskId == nil })
    for (a,b) in zip(blocks, blocks.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
    XCTAssertTrue(FirstWeekPlanner.isWorkout("Work out consistently"))
  }

  func testNoStackingWhenOnlyOneDayFits() {
    let inp = input(hours: WorkHours(startMinute: 540, endMinute: 1080))
    let plan = FirstWeekPlanner.planHours(input: inp, budgets: [
      .init(goalId: UUID(), title: "Practice", minutes: 135, tasks: [], sessions: 3, days: [2])
    ])
    XCTAssertEqual(plan.ops.compactMap(\.after).map(\.minutes), [45])
  }
  func testFixedDayAndExistingSessionHavePriority() {
    var inp = input(hours: WorkHours(startMinute: 540, endMinute: 605))
    let fixed = UUID(), open = UUID()
    let first = inp.interval.start.addingTimeInterval(9 * 3600)
    inp.blocks = [Block(title: "Already booked", goalId: fixed, start: first, end: first.addingTimeInterval(3600))]
    let plan = FirstWeekPlanner.planHours(input: inp, budgets: [
      .init(goalId: open, title: "Any day", minutes: 60, tasks: [], sessions: 1),
      .init(goalId: fixed, title: "Fixed", minutes: 120, tasks: [], sessions: 2, days: [2,3])
    ])
    let blocks = plan.ops.compactMap(\.after)
    XCTAssertEqual(blocks.map(\.goalId), [fixed, open])
    XCTAssertEqual(blocks.map { inp.calendar.component(.weekday, from: $0.start) }, [3,4])
  }
  func testFitIncreasesDecreasesAndDistributesRemainder() {
    let weights = [180, 120, 60]
    XCTAssertEqual(FirstWeekPlanner.fit(minutes: 720, weights: weights), [360,240,120])
    XCTAssertEqual(FirstWeekPlanner.fit(minutes: 180, weights: weights), [90,60,30])
    XCTAssertEqual(FirstWeekPlanner.fit(minutes: 613, weights: weights)?.reduce(0,+), 610)
    XCTAssertNil(FirstWeekPlanner.fit(minutes: 80, weights: weights))
  }

  /// Long work hours must not push a workout to bedtime; a night shift keeps its own rhythm.
  func testLaterSessionsStopAtEarlyEvening() {
    for (start, end, hour) in [(480, 1500, 18), (480, 1020, 14), (1020, 1500, 23)] {
      var inp = input(hours: WorkHours(startMinute: start, endMinute: end))
      inp.preferences.workDays = [2]
      let plan = FirstWeekPlanner.planHours(input: inp, budgets: [
        .init(goalId: UUID(), title: "Gym", minutes: 60, tasks: [], sessions: 1, timing: .late)
      ], mealGaps: false)
      XCTAssertEqual(plan.ops.compactMap(\.after).map { inp.calendar.component(.hour, from: $0.start) }, [hour], "\(start) to \(end)")
    }
  }

  func testFocusWindowLaterSessionsAndMealGaps() {
    var inp = input(hours: WorkHours(startMinute: 480, endMinute: 1320))
    inp.preferences.workDays = [2]
    inp.preferences.deepWorkStartMinute = 600
    inp.preferences.deepWorkEndMinute = 720
    let focus = UUID(), other = UUID()
    let plan = FirstWeekPlanner.planHours(input: inp, budgets: [
      .init(goalId: focus, title: "Primary", minutes: 90, tasks: []),
      .init(goalId: other, title: "Activity", minutes: 45, tasks: [], sessions: 1, timing: .late)
    ])
    let blocks = plan.ops.compactMap(\.after)
    XCTAssertEqual(blocks.map(\.goalId), [focus, other])
    XCTAssertEqual(blocks.map { inp.calendar.component(.hour, from: $0.start) }, [10,18])
    XCTAssertEqual(FirstWeekPlanner.freeMinutes(input: inp, mealGaps: false) - FirstWeekPlanner.freeMinutes(input: inp), 90)
    let full = FirstWeekPlanner.planHours(input: inp, budgets: [.init(goalId: focus, title: "Primary", minutes: 900, tasks: [])])
    let slots = full.ops.compactMap(\.after)
    XCTAssertTrue(slots.contains { $0.start >= inp.interval.start.addingTimeInterval(20 * 3600 - 900) })
    for slot in slots {
      for minute in Defaults.meals.map(\.minute) {
        let start = inp.interval.start.addingTimeInterval(Double(minute * 60))
        XCTAssertTrue(slot.end <= start || slot.start >= start.addingTimeInterval(2700))
      }
    }
  }
}

extension TaskDraftingTests {
  func testFirstWeekUsesScopedTimeAndRechecksOnSave() throws {
    var p = input(hours: .init(startMinute: 540, endMinute: 1020))
    let g = UUID(), m = UUID()
    let t = TaskItem(title: "Draft", goalId: g, milestoneId: m, estimateMinutes: 60)
    p.tasks = [t]
    let start = p.interval.start.addingTimeInterval(2 * 86400 + 14 * 3600)
    var window = Block(title: "Reserved", goalId: g, kind: .protected, start: start, end: start + 3600)
    window.protectedMilestoneId = m
    p.blocks = [window]
    let budgets = [FirstWeekPlanner.GoalBudget(goalId: g, title: "Project", minutes: 120, tasks: [t])]
    let plan = FirstWeekPlanner.planHours(input: p, budgets: budgets)
    let block = try XCTUnwrap(plan.ops.compactMap(\.after).first { $0.taskId == t.id })
    XCTAssertEqual(block.start, start)
    XCTAssertEqual(FirstWeekPlanner.freeMinutes(input: p, budgets: budgets), FirstWeekPlanner.freeMinutes(input: p) + 60)
    XCTAssertEqual(FirstWeekPlanner.validated(plan, input: p).ops.count, 2)
    p.blocks[0].protectedMilestoneId = UUID()
    XCTAssertEqual(FirstWeekPlanner.validated(plan, input: p).ops.compactMap(\.after).map(\.taskId), [nil])
    p.blocks = [window, Block(title: "Hold", kind: .hold, start: start, end: start + 300)]
    XCTAssertEqual(FirstWeekPlanner.validated(plan, input: p).ops.count, 1)
  }

  func testSessionReservationCountsOnlyWhenFilledAndRespectsDays() {
    var p = input(hours: .init(startMinute: 540, endMinute: 1020))
    let g = UUID()
    let start = p.interval.start.addingTimeInterval(2 * 86400 + 14 * 3600)
    var w = Block(title: "Reserved", goalId: g, kind: .protected, start: start, end: start + 3600)
    w.protectedGoalId = g
    p.blocks = [w]
    let budget = FirstWeekPlanner.GoalBudget(goalId: g, title: "Practice", minutes: 120, tasks: [], sessions: 2, days: [2,4,6])
    let plan = FirstWeekPlanner.planHours(input: p, budgets: [budget])
    let blocks = plan.ops.compactMap(\.after)
    XCTAssertEqual(blocks.count, 2)
    XCTAssertTrue(blocks.contains { $0.start == start })
    XCTAssertEqual(Set(blocks.map { p.calendar.startOfDay(for: $0.start) }).count, 2)
    XCTAssertEqual(FirstWeekPlanner.validated(plan, input: p).ops.count, 2)
    var other = budget
    other.days = [2,6]
    XCTAssertFalse(FirstWeekPlanner.planHours(input: p, budgets: [other]).ops.contains { $0.after?.start == start })
  }

  func testFirstWeekReleaseAndStrictTaskScope() {
    var p = input(hours: .init(startMinute: 540, endMinute: 600))
    p.interval = DateInterval(start: p.interval.start, duration: 86400)
    let start = p.interval.start + 9 * 3600
    let t = TaskItem(title: "Reserved", goalId: UUID(), estimateMinutes: 60)
    var w = Block(title: "Reserved", kind: .protected, start: start, end: start + 3600)
    w.protectedTaskId = t.id
    let other = FirstWeekPlanner.GoalBudget(goalId: UUID(), title: "Other", minutes: 60, tasks: [])
    p.blocks = [w]
    XCTAssertTrue(FirstWeekPlanner.planHours(input: p, budgets: [other]).isEmpty)
    p.blocks[0].releasesUnusedTime = true
    let release = FirstWeekPlanner.planHours(input: p, budgets: [other])
    XCTAssertEqual(release.ops.count, 1)
    p.tasks = [t]
    XCTAssertTrue(FirstWeekPlanner.validated(release, input: p).isEmpty)
    let match = FirstWeekPlanner.GoalBudget(goalId: t.goalId!, title: "Project", minutes: 60, tasks: [t])
    XCTAssertEqual(FirstWeekPlanner.planHours(input: p, budgets: [other, match]).ops.compactMap(\.after).map(\.taskId), [t.id])
  }
}
