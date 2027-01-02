import DoBearCore
import XCTest

@testable import DoBearPlanner

final class InsightChartsTests: XCTestCase {
  private var cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    c.locale = Locale(identifier: "en_GB")
    c.firstWeekday = 2
    return c
  }()
  private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
  }
  private func session(_ start: Date, _ minutes: Int, task: UUID? = nil, goal: UUID? = nil) -> FocusSession {
    var s = FocusSession(title: "Focus", taskId: task, goalId: goal, start: start, plannedMinutes: minutes)
    s.end = start.addingTimeInterval(Double(minutes) * 60)
    return s
  }

  /// The Planned line stops where planning stops: weeks to come with nothing booked are not a fall to zero.
  func testPlannedLineNeverPlotsAFakeZero() {
    let now = at(2026, 10, 15, 12)
    let month = ChartRange.month.interval(containing: now, season: nil, calendar: cal)
    let weeks = InsightCharts.buckets(.month, in: month, calendar: cal)
    let past = Block(title: "Work", start: at(2026, 10, 6, 9), end: at(2026, 10, 6, 11))
    let next = Block(title: "Work", start: at(2026, 10, 20, 9), end: at(2026, 10, 20, 12))
    let points = InsightCharts.plannedVsDone(weeks, blocks: [past, next], tasks: [], sessions: [])
    let planned = InsightCharts.plannedLine(points, now: now), done = InsightCharts.doneLine(points, now: now)
    XCTAssertEqual(planned.last?.plannedHours, 3, "next week is booked, so the line reaches it")
    XCTAssertLessThan(planned.count, points.count, "and stops there")
    XCTAssertTrue(planned.filter { $0.id > now }.allSatisfy { $0.plannedHours > 0 })
    XCTAssertTrue(planned.contains { $0.id <= now && $0.plannedHours == 0 }, "a past week with nothing planned is a real zero")
    XCTAssertTrue(done.allSatisfy { $0.id <= now })
    let empty = InsightCharts.plannedVsDone(weeks, blocks: [past], tasks: [], sessions: [])
    XCTAssertTrue(InsightCharts.plannedLine(empty, now: now).allSatisfy { $0.id <= now })
  }

  func testRangesAndBuckets() {
    let day = at(2026, 10, 21, 15)  // Wednesday; the clocks go back on the 25th
    let week = ChartRange.week.interval(containing: day, season: nil, calendar: cal)
    let days = InsightCharts.buckets(.week, in: week, calendar: cal)
    XCTAssertEqual(days.count, 7)
    XCTAssertEqual(days.last?.interval.duration, 25 * 3600, "the long day stays one day")
    let month = ChartRange.month.interval(containing: day, season: nil, calendar: cal)
    let weeks = InsightCharts.buckets(.month, in: month, calendar: cal)
    XCTAssertEqual(weeks.map(\.id), [at(2026, 10, 1), at(2026, 10, 5), at(2026, 10, 12), at(2026, 10, 19), at(2026, 10, 26)])
    XCTAssertEqual(weeks.last?.interval.end, at(2026, 11, 1))
    let season = Season(title: "S", start: at(2026, 9, 30), end: at(2026, 12, 20))
    XCTAssertEqual(ChartRange.season.interval(containing: day, season: season, calendar: cal), DateInterval(start: season.start, end: season.end))
    XCTAssertEqual(InsightCharts.buckets(.season, in: ChartRange.season.interval(containing: day, season: nil, calendar: cal), calendar: cal).count, 12)
  }

  func testPlannedVsDoneFollowsCreditAndSkipsReservations() {
    let day = at(2026, 10, 20)
    var done = Block(title: "A", start: at(2026, 10, 20, 9), end: at(2026, 10, 20, 11)); done.completedAt = done.end
    let open = Block(title: "B", start: at(2026, 10, 20, 23), end: at(2026, 10, 21, 1))
    var hold = Block(title: "H", start: at(2026, 10, 20, 12), end: at(2026, 10, 20, 14)); hold.kind = .hold
    var gone = done; gone.id = UUID(); gone.deletedAt = day
    let buckets = InsightCharts.buckets(.week, in: ChartRange.week.interval(containing: day, season: nil, calendar: cal), calendar: cal)
    let points = InsightCharts.plannedVsDone(buckets, blocks: [done, open, hold, gone], tasks: [], sessions: [])
    XCTAssertEqual(points.map(\.plannedHours), [0, 3, 1, 0, 0, 0, 0])
    XCTAssertEqual(points.map(\.doneHours), [0, 2, 0, 0, 0, 0, 0])
  }

  func testSharesAddUp() {
    let a = UUID(), b = UUID(), c = UUID()
    func row(_ g: UUID, _ day: Int, _ h: Double) -> InsightStats.GoalWeek { .init(goalId: g, weekStart: at(2026, 10, day), plannedHours: 9, actualHours: h) }
    let shares = InsightCharts.shares([row(a, 5, 1), row(b, 5, 2), row(a, 12, 0), row(b, 12, 4), row(c, 5, 0)])
    XCTAssertEqual(shares.map(\.goalId), [b, a])
    XCTAssertEqual(shares.map(\.hours), [6, 1])
    XCTAssertEqual(shares.reduce(0) { $0 + $1.share }, 1, accuracy: 1e-9)
    XCTAssertTrue(InsightCharts.shares([row(c, 5, 0)]).isEmpty)
  }

  private func progress(_ goal: Goal, _ marks: [Milestone], tasks: [TaskItem] = [], now: Date, range: ChartRange = .season) -> [InsightCharts.ProgressPoint] {
    let season = Season(title: "S", start: at(2026, 10, 5), end: at(2026, 11, 30))
    return InsightCharts.progress(goal: goal, season: season, span: range.interval(containing: now, season: season, calendar: cal), milestones: marks,
                                  tasks: tasks, blocks: [], sessions: [], now: now, calendar: cal)
  }

  func testProgressRewindsAndEndsAtTodaysNumber() {
    let goal = Goal(title: "G"), now = at(2026, 11, 2, 12)
    var marks = (0..<4).map { Milestone(goalId: goal.id, title: "M\($0)", order: $0) }
    marks[0].isDone = true; marks[0].completedAt = at(2026, 10, 14)
    marks[1].isDone = true; marks[1].completedAt = at(2026, 10, 29)
    let points = progress(goal, marks, now: now)
    XCTAssertEqual(points.first?.actual, 0)
    XCTAssertEqual(points.last { $0.date < at(2026, 10, 27) }?.actual ?? -1, 0.25, accuracy: 1e-9)
    let today = Analytics.trajectory(goal: goal, season: Season(title: "S", start: at(2026, 10, 5), end: at(2026, 11, 30)), milestones: marks, blocks: [],
                                     week: cal.dateInterval(of: .weekOfYear, for: now)!, today: now, calendar: cal)
    let last = points.last { $0.actual != nil }
    XCTAssertEqual(last?.date, now)
    XCTAssertEqual(last?.actual, today.progressFraction)
    XCTAssertEqual(last?.expected, today.expectedFraction)
    XCTAssertEqual(points.last?.expected ?? 0, 1, accuracy: 0.03, "the dashed line runs on to the end")
    XCTAssertEqual(points.map(\.expected), points.map(\.expected).sorted())
  }

  func testTypedCountsDoNotInventAHistory() {
    let goal = Goal(title: "G", targetValue: 10, progressValue: 4)
    let points = progress(goal, [], now: at(2026, 11, 2, 12))
    XCTAssertEqual(points.compactMap(\.actual), [0, 0.4])
    XCTAssertTrue(progress(goal, [], now: at(2026, 9, 1, 12), range: .week).isEmpty, "before the season")
  }

  func testEstimatesNeedAFinishAnEstimateAndFocus() {
    let span = DateInterval(start: at(2026, 10, 1), end: at(2026, 11, 1))
    func task(_ title: String, done: Date?) -> TaskItem { var t = TaskItem(title: title, estimateMinutes: 60); t.completedAt = done; return t }
    let good = task("Good", done: at(2026, 10, 20)), open = task("Open", done: nil), before = task("Before", done: at(2026, 9, 20)), ticked = task("Ticked", done: at(2026, 10, 20))
    let block = Block(title: "Good", taskId: good.id, start: at(2026, 10, 20, 9), end: at(2026, 10, 20, 10))
    var viaBlock = session(at(2026, 10, 20, 9), 30); viaBlock.blockId = block.id
    let sessions = [session(at(2026, 10, 19, 9), 45, task: good.id), viaBlock, session(at(2026, 10, 19, 11), 30, task: open.id), session(at(2026, 9, 19, 9), 30, task: before.id)]
    let points = InsightCharts.estimates(tasks: [good, open, before, ticked], blocks: [block], sessions: sessions, span: span)
    XCTAssertEqual(points.map(\.title), ["Good"])
    XCTAssertEqual(points.first?.estimatedMinutes, 60)
    XCTAssertEqual(points.first?.actualMinutes, 75)
  }

  func testFocusHoursStayInsideTheRange() {
    let span = DateInterval(start: at(2026, 10, 19), end: at(2026, 10, 26))
    var credited = session(at(2026, 10, 20, 9), 60); credited.credited = true
    let cells = InsightCharts.focusHours(sessions: [session(at(2026, 10, 20, 9, 30), 60), session(at(2026, 10, 27, 9), 60), session(at(2026, 10, 12, 9), 60), credited], span: span, calendar: cal)
    XCTAssertEqual(cells.map(\.hour), [9, 10])
    XCTAssertEqual(cells.map(\.weekday), [1, 1])
    XCTAssertEqual(cells.map(\.minutes), [30, 30])
  }

  func testCSV() {
    let goal = Goal(title: "Write, \"edit\"\nand ship")
    XCTAssertEqual(ChartCSV.hoursPerGoal([.init(goalId: goal.id, weekStart: at(2026, 10, 5), plannedHours: 3, actualHours: 1.5)], goals: [goal], calendar: cal),
                   "Week starting,Goal,Hours\r\n2026-10-05,\"Write, \"\"edit\"\"\nand ship\",1.50\r\n")
    let bucket = InsightCharts.Bucket(interval: DateInterval(start: at(2026, 10, 5), end: at(2026, 10, 6)))
    XCTAssertEqual(ChartCSV.plannedVsDone([.init(bucket: bucket, plannedHours: 2, doneHours: 1.234)], calendar: cal),
                   "From,Planned hours,Done hours\r\n2026-10-05,2.00,1.23\r\n")
    XCTAssertEqual(ChartCSV.progress([.init(date: at(2026, 10, 5), actual: 0.5, expected: 0.25), .init(date: at(2026, 10, 6), actual: nil, expected: 0.3)], goal: Goal(title: "G"), calendar: cal),
                   "Date,Goal,Progress %,Expected %\r\n2026-10-05,G,50.00,25.00\r\n2026-10-06,G,,30.00\r\n")
    XCTAssertEqual(ChartCSV.focusHours([.init(weekday: 0, hour: 9, minutes: 30, score: nil)], calendar: cal), "Weekday,Hour,Focus minutes\r\nMonday,09:00,30.00\r\n")
    XCTAssertEqual(ChartCSV.estimates([.init(id: UUID(), title: "T", goalId: nil, finished: at(2026, 10, 5), estimatedMinutes: 60, actualMinutes: 75)], goals: [], calendar: cal),
                   "Finished,Task,Goal,Estimated minutes,Actual minutes\r\n2026-10-05,T,,60,75.00\r\n")
  }

  /// A year of work: 8 tasks, blocks and sessions a day. Each builder has to stay well inside a frame or two of a click.
  func testAYearOfDataIsQuick() {
    let goals = (0..<6).map { Goal(title: "G\($0)") }, start = at(2026, 1, 5)
    var tasks = [TaskItem](), blocks = [Block](), sessions = [FocusSession]()
    for d in 0..<365 { for k in 0..<8 {
      let from = start.addingTimeInterval(Double(d) * 86_400 + Double(8 + k) * 3600), goal = goals[(d + k) % 6].id
      var t = TaskItem(title: "T", goalId: goal, estimateMinutes: 60); t.completedAt = from.addingTimeInterval(3000)
      var b = Block(title: "T", taskId: t.id, goalId: goal, start: from, end: from.addingTimeInterval(3600)); b.completedAt = t.completedAt
      tasks.append(t); blocks.append(b); sessions.append(session(from, 50, task: t.id, goal: goal))
    } }
    let season = Season(title: "S", start: at(2026, 9, 1), end: at(2026, 12, 31)), now = at(2026, 12, 30)
    let span = ChartRange.season.interval(containing: now, season: season, calendar: cal)
    let t0 = Date()
    XCTAssertFalse(InsightCharts.plannedVsDone(InsightCharts.buckets(.season, in: span, calendar: cal), blocks: blocks, tasks: tasks, sessions: sessions).isEmpty)
    let t1 = Date()
    XCTAssertFalse(InsightCharts.progress(goal: goals[0], season: season, span: span, milestones: [], tasks: tasks, blocks: blocks, sessions: sessions, now: now, calendar: cal).isEmpty)
    let t2 = Date()
    XCTAssertFalse(InsightCharts.estimates(tasks: tasks, blocks: blocks, sessions: sessions, span: span).isEmpty)
    XCTAssertFalse(InsightCharts.focusHours(sessions: sessions, span: span, calendar: cal).isEmpty)
    let t3 = Date()
    print(String(format: "charts, a year of data: plan %.0f ms, progress %.0f ms, rest %.0f ms", t1.timeIntervalSince(t0) * 1000, t2.timeIntervalSince(t1) * 1000, t3.timeIntervalSince(t2) * 1000))
    XCTAssertLessThan(t3.timeIntervalSince(t0), 5)
  }
}

extension InsightChartsTests {
  func testNewYearHeatmapSplitsSessionsAtBothEdges() {
    let span = DateInterval(start: at(2027, 1, 1), end: at(2027, 1, 2))
    let sessions = [session(at(2026, 12, 31, 23, 45), 45), session(at(2027, 1, 1, 23, 45), 60)]
    let cells = InsightCharts.focusHours(sessions: sessions, span: span, calendar: cal)
    XCTAssertEqual(cells.reduce(0) { $0 + $1.minutes }, TimeCredit.focusHours(sessions, in: span) * 60)
    XCTAssertEqual(cells.first { $0.hour == 0 }?.minutes, 30)
    XCTAssertEqual(cells.first { $0.hour == 23 }?.minutes, 15)
  }
}

extension InsightChartsTests {
  func testOverlappingFocusCountsOnceInEachChart() {
    let span = DateInterval(start: at(2027, 1, 1), end: at(2027, 1, 2))
    var later = session(at(2027, 1, 1, 10, 30), 60)
    later.pausedSeconds = 1800
    let sessions = [later, session(at(2027, 1, 1, 10), 60)]
    let season = Season(title: "January", start: span.start, end: span.end)
    let recap = Analytics.recap(season: season, sessions: sessions, calendar: cal)
    let cells = InsightCharts.focusHours(sessions: sessions, span: span, calendar: cal)
    XCTAssertEqual(recap.focusedHours * 60, 75)
    XCTAssertEqual(recap.minutesByHour.reduce(0, +), 75)
    XCTAssertEqual(recap.heatmap.flatMap { $0 }.reduce(0, +), 75)
    XCTAssertEqual(cells.reduce(0) { $0 + $1.minutes }, 75)
    XCTAssertEqual(BearClock.secondsByHour(sessions, through: span.end, calendar: cal).reduce(0, +), 4500)
  }
}
