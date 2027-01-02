import DoBearCore
import XCTest

@testable import DoBearPlanner

/// Bugs from the visual QA pass: one shared figure per fact, and half-open periods.
final class QAFixesScreensTests: XCTestCase {
  private var cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    c.firstWeekday = 2
    return c
  }()
  /// December 2026; the 23rd is a Wednesday, the 28th the next Monday.
  private func d(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
  }
  private func block(_ title: String, _ start: Date, _ end: Date, goal: UUID? = nil, done: Bool = false, kind: BlockKind = .task) -> Block {
    Block(title: title, goalId: goal, kind: kind, start: start, end: end, completedAt: done ? end : nil)
  }
  private func event(_ start: Date, _ end: Date) -> ExternalEvent {
    ExternalEvent(id: UUID().uuidString, calendarId: "w", calendarTitle: "Work", title: "Sync", start: start, end: end, isAllDay: false, isPrivate: false)
  }

  // MARK: Items 2 and 3

  func testAPeriodLeavesOutItsEnd() {
    let month = cal.dateInterval(of: .month, for: d(23))!
    XCTAssertTrue(month.includes(d(1)))
    XCTAssertTrue(month.includes(d(31, 23, 59)))
    XCTAssertFalse(month.includes(month.end), "1 January isn't in December")
  }

  func testMidnightNextMondayIsNextWeek() {
    let now = d(23, 10, 30)
    XCTAssertFalse(DateRange.thisWeek.contains(d(28), now: now, calendar: cal))
    XCTAssertTrue(DateRange.nextWeek.contains(d(28), now: now, calendar: cal))
    XCTAssertTrue(DateRange.thisWeek.contains(d(21), now: now, calendar: cal))
    XCTAssertFalse(DateRange.nextWeek.contains(cal.date(byAdding: .day, value: 14, to: d(21))!, now: now, calendar: cal))
  }

  func testTimeAtMidnightNextMondayIsNotSpentThisWeek() {
    let next = block("Next week", d(28), d(28, 1), done: true)
    let week = cal.dateInterval(of: .weekOfYear, for: d(23))!
    XCTAssertTrue(AreaStats.spent(goals: [], tasks: [], blocks: [next], sessions: [], in: week).isEmpty)
  }

  // MARK: Item 4

  func testTaskListsLeaveOutHabitTasksAndKeepBothStates() {
    var habit = TaskItem(title: "Gym", dueDate: d(24))
    habit.habitId = UUID()
    let open = TaskItem(title: "Call the bank", dueDate: d(24))
    let done = TaskItem(title: "Send the numbers", dueDate: d(24), completedAt: d(22))
    var data = AppData()
    data.tasks = [habit, open, done]
    let items = SearchIndex.build(data: data, events: [])
    let list = SearchIndex.taskList("is:open due:this-week", items: items, goals: [], now: d(23, 10), calendar: cal)
    XCTAssertEqual(Set(list.compactMap(\.refId)), [open.id, done.id], "the list also has a Completed section")
    XCTAssertEqual(list.filter { !$0.done }.count, 1, "the sidebar count")
    XCTAssertEqual(SearchIndex.search("type:task gym", items: items, goals: [], now: d(23, 10), calendar: cal).count, 1, "⌘K still finds it")
  }

  // MARK: Items 9 and 10

  func testTheRunningBlockIsNow() throws {
    let blocks = [block("Later", d(23, 15), d(23, 16)), block("Bug", d(23, 9, 30), d(23, 11)),
                  block("Hold", d(23, 9), d(23, 12), kind: .hold), block("Done", d(23, 8), d(23, 12), done: true)]
    let now = try XCTUnwrap(UpNext.find(blocks, now: d(23, 10, 30), dayEnd: d(24)))
    XCTAssertEqual(now.block.title, "Bug")
    XCTAssertEqual(now.title, "Now")
    XCTAssertEqual(now.line, "Now, until " + TimeFormat.time(d(23, 11)))
    let next = try XCTUnwrap(UpNext.find(blocks, now: d(23, 11), dayEnd: d(24)))
    XCTAssertEqual(next.title, "Up next")
    XCTAssertEqual(next.line, "Next at " + TimeFormat.time(d(23, 15)))
    XCTAssertNil(UpNext.find([block("Tomorrow", d(24, 9), d(24, 10))], now: d(23, 18), dayEnd: d(24)), "today only")
  }

  func testDayLoadCountsOnlyWorkHours() {
    let work = DateInterval(start: d(23, 9), end: d(23, 18))
    let load = DayLoad(work: work, blocks: [
      block("Gym", d(23, 6), d(23, 7), done: true), block("Bug", d(23, 9, 30), d(23, 11)),
      block("Early", d(23, 8), d(23, 9, 30), done: true), block("Hold", d(23, 17), d(23, 18), kind: .hold),
    ], events: [event(d(23, 12), d(23, 12, 45))], meals: [DateInterval(start: d(23, 12, 45), end: d(23, 13, 30))])
    XCTAssertEqual(load.open, 540 - 60 - 45 - 45)
    XCTAssertEqual(load.done, 30)
    XCTAssertEqual(load.planned, 90)
    XCTAssertEqual(load.free, load.open - 120)
  }

  /// Open time is done + planned + passed + free, whatever overlaps and whatever the time is.
  func testDayLoadAlwaysAddsUp() {
    let work = DateInterval(start: d(23, 9), end: d(23, 18))
    // A meeting over a planned block, two planned blocks over each other, work inside a protected window.
    let blocks = [block("Done", d(23, 9), d(23, 10), done: true), block("A", d(23, 11), d(23, 13)), block("B", d(23, 12), d(23, 14)),
                  block("Window", d(23, 15), d(23, 17), kind: .protected), block("In it", d(23, 15), d(23, 16))]
    let events = [event(d(23, 11, 30), d(23, 12, 30)), event(d(23, 12), d(23, 12, 45))]
    let whole = DayLoad(work: work, blocks: blocks, events: events)
    XCTAssertEqual([whole.open, whole.done, whole.planned, whole.passed, whole.free], [465, 60, 225, 0, 180])
    for minute in stride(from: 8 * 60, through: 19 * 60, by: 7) {
      let load = DayLoad(work: work, blocks: blocks, events: events, now: d(23, 0).addingTimeInterval(Double(minute) * 60))
      XCTAssertEqual(load.done + load.planned + load.passed + load.free, load.open)
      XCTAssertEqual([load.open, load.done, load.planned], [whole.open, whole.done, whole.planned], "only free time runs out")
      XCTAssertEqual(load.passed + load.free, whole.free)
      XCTAssertEqual(load.free, Int((load.gaps.reduce(0) { $0 + $1.duration } / 60).rounded()))
      XCTAssertGreaterThanOrEqual(load.free, 0)
    }
    XCTAssertEqual(DayLoad(work: work, blocks: [], events: [], now: d(23, 17, 30)).free, 30, "8 h free at half past five is no use to anyone")
    XCTAssertTrue(DayLoad(work: nil, blocks: blocks, events: events).isDayOff)
    let packed = DayLoad(work: work, blocks: [block("All day", d(23, 8), d(23, 20)), block("Again", d(23, 9), d(23, 18))], events: events)
    XCTAssertEqual([packed.free, packed.planned], [0, 465])
  }

  /// Every label against the number it stands for, at each edge.
  func testStatusWordsFollowTheNumbers() {
    for percent in 0...100 {
      let progress = Double(percent) / 100, gap = percent - 50
      let status = Analytics.status(progress: progress, expected: 0.5, pace: nil, weekElapsed: 0).status
      XCTAssertEqual(status, gap > 10 ? .ahead : gap >= -10 ? .onPace : gap >= -25 ? .behind : .offTrack, "\(percent)% against 50%")
      var t = Trajectory(progressFraction: progress, expectedFraction: 0.5, plannedHours: 0, doneHours: 0, status: status, explanation: "")
      XCTAssertEqual(t.reason, status == .onPace ? "On track" : gap > 0 ? "\(gap)% ahead of plan" : "\(-gap)% behind plan")
      XCTAssertEqual(t.isBehind, gap < -10)
      t.judgedByRange = true
      XCTAssertEqual(t.label, gap >= -10 ? "In range" : "Out of range")
    }
  }

  func testKeepUpGoalsSayWhetherTheyAreInRange() {
    var goal = Goal(title: "Sleep", now: d(1))
    goal.kind = .keepUp; goal.bandMin = 7; goal.bandMax = 8
    func label(_ values: Double...) -> String {
      let log = values.enumerated().map { GoalLogEntry(goalId: goal.id, kind: .checkIn, date: d(2 + $0.offset), value: $0.element) }
      return GoalKindRules.keepUp(goal: goal, log: log, planned: 0, done: 0).label
    }
    XCTAssertEqual(label(7), "In range"); XCTAssertEqual(label(8), "In range"); XCTAssertEqual(label(5, 7.5), "In range")
    XCTAssertEqual(label(6.9), "Out of range"); XCTAssertEqual(label(8.1), "Out of range"); XCTAssertEqual(label(5, 6), "Out of range")
    XCTAssertEqual(label(), "Not started")
    goal.bandMin = 8; goal.bandMax = 7
    XCTAssertEqual(label(7.5), "In range", "typed the wrong way round")
  }

  /// Doing everything that was due is never behind, whatever the weights, and a milestone isn't late on its due day.
  func testMilestonePaceUsesTheSameWeightsAsProgress() {
    let goal = Goal(title: "Launch", now: d(1))
    var small = Milestone(goalId: goal.id, title: "Small", dueDate: d(10)), big = Milestone(goalId: goal.id, title: "Big", dueDate: d(28))
    small.weight = 10; big.weight = 90
    let season = Season(title: "S", start: d(1), end: d(31))
    func t(_ day: Int, _ marks: [Milestone], _ g: Goal? = nil) -> Trajectory {
      Analytics.trajectory(goal: g ?? goal, season: season, milestones: marks, blocks: [], week: DateInterval(start: d(20), duration: 7 * 86400), today: d(day, 12), calendar: cal)
    }
    XCTAssertEqual(t(10, [small, big]).expectedFraction, 0, accuracy: 1e-9, "due today isn't late")
    XCTAssertEqual(t(11, [small, big]).expectedFraction, 0.1, accuracy: 1e-9)
    small.isDone = true; small.completedAt = d(9)
    XCTAssertEqual(t(20, [small, big]).label, "On track", "10% done and 10% due")
    // Undated milestones are paced by time, not left out of one side.
    let undated = [Milestone(goalId: goal.id, title: "U1"), Milestone(goalId: goal.id, title: "U2")]
    small.weight = nil; big.weight = nil
    let mixed = t(11, [small, big] + undated)
    XCTAssertEqual(mixed.expectedFraction, 0.25 + 0.5 * 11 / 30, accuracy: 1e-9)
    // A counted goal goes by time, whatever its milestones' dates.
    var counted = goal
    counted.progressMeasure = .count; counted.targetValue = 60; counted.progressValue = 30
    XCTAssertEqual(t(15, [big], counted).label, "On track")
  }

  func testAProjectSaysWhatItsStatusIsJudgedOn() {
    var goal = Goal(title: "Build", now: d(1))
    goal.kind = .project; goal.weeklyHours = 5
    let blocks = [block("Build", d(22, 9), d(22, 14), goal: goal.id, done: true)]
    let t = Analytics.trajectory(goal: goal, season: Season(title: "S", start: d(1), end: d(31)), milestones: [], blocks: blocks,
                                 week: DateInterval(start: d(21), duration: 7 * 86400), today: d(23, 12), calendar: cal)
    XCTAssertEqual(t.label, "At risk")
    XCTAssertTrue(t.reason.contains("5 h of 15 h in 3 weeks"), t.reason)
  }

  // MARK: Item 17

  func testAreaIsOverOnlyPastItsFullTarget() {
    XCTAssertEqual(AreaStats.status(actual: 2.53, target: 5, elapsedFraction: 0.35), .on)
    XCTAssertEqual(AreaStats.status(actual: 6, target: 5, elapsedFraction: 0.35), .over)
    XCTAssertEqual(AreaStats.status(actual: 0, target: 1, elapsedFraction: 0.35), .under)
    XCTAssertEqual(AreaStats.status(actual: 4, target: 5), .under)
  }

  // MARK: Item 25

  func testAPillsBandCountsWhatItCovers() {
    let spans: [(top: Double, bottom: Double)] = [(100, 200), (385, 500), (450, 500)]
    XCTAssertEqual(CalendarSelectionMath.offscreen(spans: spans, visibleTop: 0, visibleBottom: 400, strip: 24).later, 2)
    XCTAssertEqual(CalendarSelectionMath.offscreen(spans: [(385, 500)], visibleTop: 0, visibleBottom: 400, strip: 24).later, 0, "no pill, no band")
  }

  // MARK: Item 34

  func testResultRowsAddUpToTheTotal() {
    XCTAssertEqual(MinuteShares.split([2600, 180, 130, 90]), [43, 3, 2, 2])
    XCTAssertEqual(MinuteShares.split([2600, 180, 130, 90]).reduce(0, +), 50)
    XCTAssertEqual(MinuteShares.split([0, 0]), [0, 0])
    XCTAssertEqual(MinuteShares.split([59, 59, 59]).reduce(0, +), 2)
  }

  // MARK: Items 32 and 39

  func testAppNamesAreReadable() {
    for id in FocusPreferences.defaultPrivateApps { XCTAssertFalse(AppNames.fallback(id).contains("."), id) }
    XCTAssertEqual(AppNames.fallback("com.maker.editor"), "Editor")
    XCTAssertEqual(AppNames.fallback("Notes"), "Notes")
  }

  func testJournalAnswersAreSeparated() {
    var entry = Reflection(kind: .weekly, date: d(20))
    entry.answers = ["moved": "Four new customers", "next": "Pricing page", "stuck": ""]
    var data = AppData()
    data.reflections = [entry]
    XCTAssertEqual(SearchIndex.build(data: data, events: []).first?.title, "Four new customers · Pricing page")
  }

  // MARK: Areas and goals share one list of done time

  func testAreasAddUpToTheSameHoursAsGoals() {
    let area = LifeArea.defaults[0]
    var goal = Goal(title: "Exam", now: d(1)); goal.areaId = area.id
    var exam = block("Mock exam", d(22, 13, 30), d(22, 15), done: true); exam.goalId = goal.id
    // Linked only to the goal, over the finished block: 1:30 to 3:25 is 1 h 55 min once, not 3 h 25 min.
    var session = FocusSession(title: "Mock exam", start: d(22, 13, 30), plannedMinutes: 115)
    session.end = d(22, 15, 25); session.goalId = goal.id
    let week = cal.dateInterval(of: .weekOfYear, for: d(23))!
    let total = AreaStats.totals(areas: [area], goals: [goal], tasks: [], blocks: [exam], sessions: [session], interval: week)
    let goals = InsightStats.plannedVsActual(goals: [goal], tasks: [], blocks: [exam], sessions: [session], weeks: [week])
    XCTAssertEqual(total.first?.actual ?? 0, 115.0 / 60, accuracy: 0.001)
    XCTAssertEqual(total.first?.actual ?? 0, goals[0].actualHours, accuracy: 0.001)
    XCTAssertEqual(total.first?.planned, goals[0].plannedHours)
  }

  func testDoneTimeAcrossMidnightIsSplitBetweenDays() {
    let late = block("Late", d(22, 23), d(23, 1), done: true)
    let week = cal.dateInterval(of: .weekOfYear, for: d(23))!
    let days = AreaStats.buckets(goals: [], tasks: [], blocks: [late], sessions: [], interval: week, granularity: .day, calendar: cal)
    XCTAssertEqual(days.map(\.bucket), [d(22), d(23)])
    XCTAssertEqual(days.map(\.hours), [1, 1])
  }
}
