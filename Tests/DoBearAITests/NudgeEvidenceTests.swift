import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBearAI

/// Every recommendation states concrete evidence in two short sentences: what happened (planned time, minutes done or
/// the due date), then a free time that fits. All deterministic (AI off), in the app's own time and date formats.
final class NudgeEvidenceTests: XCTestCase {
  var cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.locale = Locale(identifier: "en_GB")
    return c
  }()
  /// 2026-11-18, a Wednesday. Default hours 09:00–18:00, 10 min buffer, 30 min freeze horizon.
  lazy var day = cal.date(from: DateComponents(year: 2026, month: 11, day: 18))!
  override func setUp() { TimeFormat.styleOverride = .twentyFour }
  override func tearDown() { TimeFormat.styleOverride = nil }
  func at(_ h: Int, _ m: Int = 0, dayOffset: Int = 0) -> Date {
    day.addingTimeInterval(Double(dayOffset * 86400 + h * 3600 + m * 60))
  }
  func nudge(_ kind: NudgeKind, _ d: AppData, now: Date, statuses: [UUID: GoalStatus] = [:], trajectories: [UUID: Trajectory] = [:]) -> Nudge? {
    NudgeRules.evaluate(NudgeContext(data: d, now: now, calendar: cal, goalStatuses: statuses, trajectories: trajectories))
      .first { $0.kind == kind }
  }

  /// Garden goal, a "Unit 7" milestone due 2 Dec, and its 2h study task.
  func garden() -> (AppData, Goal, TaskItem) {
    var d = AppData()
    let g = Goal(title: "Garden Design")
    let m = Milestone(goalId: g.id, title: "Unit 7 · Planting plans", dueDate: at(0, dayOffset: 14))
    let t = TaskItem(title: "Garden Design – Unit 7 · Planting plans", goalId: g.id, milestoneId: m.id, estimateMinutes: 120)
    d.goals = [g]
    d.milestones = [m]
    d.tasks = [t]
    return (d, g, t)
  }

  /// The Top Thing is offered the first free time, ahead of the other cards on the page.
  func testTopThingGetsTheFirstFreeTime() throws {
    var d = AppData()
    var top = TaskItem(title: "Top", estimateMinutes: 60, dueDate: at(9))
    top.topThingDay = day
    let other = TaskItem(title: "Other", estimateMinutes: 60, dueDate: at(9))
    d.tasks = [other, top]
    d.blocks = [Block(title: "Other", taskId: other.id, start: at(10), end: at(11)), Block(title: "Lecture", start: at(12), end: at(15))]
    let n = try XCTUnwrap(nudge(.untouchedTopThing, d, now: at(13, 30)))
    XCTAssertEqual(n.detail, "Your Top Thing. Not ticked off yet. Free today at 15:00.")
    XCTAssertEqual(n.slot?.start, at(15))
    let missed = try XCTUnwrap(nudge(.missedBlock, d, now: at(13, 30)))
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(missed.slot).start, at(16))
  }

  /// Last season's unfinished goals stop asking for an hour once the season is over.
  func testAFinishedSeasonsGoalAsksForNoTime() {
    var (d, g, _) = garden()
    let season = Season(title: "Autumn", start: at(0, dayOffset: -90), end: at(0, dayOffset: -6))
    d.seasons = [season]
    d.goals[0].seasonId = season.id
    XCTAssertNil(nudge(.goalBehind, d, now: at(10), statuses: [g.id: .offTrack]))
    d.seasons[0].end = at(0, dayOffset: 6)
    XCTAssertNotNil(nudge(.goalBehind, d, now: at(10), statuses: [g.id: .offTrack]))
  }

  func testMissedBlockStatesPlanOrMinutesDoneAndFreeTime() throws {
    var (d, g, t) = garden()
    var b = Block(title: t.title, taskId: t.id, goalId: g.id, start: at(9), end: at(11))
    b.moveCount = 3
    d.blocks = [b, Block(title: "Lecture", start: at(12), end: at(15))]
    let n = try XCTUnwrap(nudge(.missedBlock, d, now: at(11, 30)))
    XCTAssertEqual(n.title, "Did you finish Garden Design Unit 7?")
    XCTAssertEqual(
      n.detail,
      "Planned for 09:00. Free today at 15:00.")
    XCTAssertEqual(n.fact.plainText, "A block ended and isn’t ticked off. " + n.detail)
    XCTAssertFalse(n.fact.plainText.contains("Garden Design"))
    XCTAssertTrue(n.fact.text.contains("\"\(t.title)\""))

    // Worked on but not ticked off: minutes done vs planned.
    d.sessions = [FocusSession(title: "Garden", blockId: b.id, start: at(9), plannedMinutes: 120)]
    d.sessions[0].end = at(9, 45)
    let worked = try XCTUnwrap(nudge(.missedBlock, d, now: at(11, 30)))
    XCTAssertTrue(worked.detail.hasPrefix("You focused for 45 min of 2 h."), worked.detail)
  }

  func testLateStartStatesMinutesLeft() throws {
    var (d, g, t) = garden()
    d.blocks = [Block(title: t.title, taskId: t.id, goalId: g.id, start: at(14), end: at(16))]
    XCTAssertNil(nudge(.lateStart, d, now: at(14, 20)), "focus is optional, so nobody is chased for not starting it")
    d.settings.focus.taskStart = .focus
    let n = try XCTUnwrap(nudge(.lateStart, d, now: at(14, 20)))
    XCTAssertEqual(n.title, "Time for Garden Design Unit 7")
    XCTAssertEqual(n.actions.first, .underway, "work without the timer counts")
    XCTAssertEqual(n.detail, "Planned for 14:00. 1 h 40 min left before 16:00.")
    XCTAssertEqual(n.fact.plainText, "A block should be under way. " + n.detail)
  }

  func testOverdueTaskStatesDueDateAndFreeTime() throws {
    var d = AppData()
    let t = TaskItem(title: "Newsletter Post - Spring", estimateMinutes: 5, dueDate: at(0, dayOffset: -1))
    var old = Block(title: t.title, taskId: t.id, start: at(10, dayOffset: -1), end: at(10, 5, dayOffset: -1))
    old.moveCount = 5
    d.tasks = [t]
    d.blocks = [old]
    let n = try XCTUnwrap(nudge(.overdueTask, d, now: at(11)))
    XCTAssertEqual(n.title, "Schedule Newsletter Post - Spring")
    XCTAssertEqual(n.detail, "Due yesterday. Not scheduled. Free today at 11:00.")
    XCTAssertEqual(n.fact.plainText, "A task is past its due date and not planned. " + n.detail)
    XCTAssertFalse(n.fact.plainText.contains("Newsletter"))
  }

  func testGoalBehindStatesOnePaceNumberAndFreeTime() throws {
    var d = AppData()
    let season = Season(title: "Exams", start: at(0, dayOffset: -17), end: at(0, dayOffset: 13))
    var g = Goal(title: "Garden Design")
    g.seasonId = season.id
    d.seasons = [season]
    d.goals = [g]
    d.milestones = (0..<7).map { i in
      Milestone(goalId: g.id, title: i == 1 ? "Units 1–3 · Soil and light" : "Unit \(i + 3)", dueDate: at(0, dayOffset: i - 3), isDone: i == 0, order: i)
    }
    d.blocks = [Block(title: "Garden", goalId: g.id, start: at(9, dayOffset: 1), end: at(11, dayOffset: 1))]
    let pace = Analytics.trajectory(
      goal: g, season: season, milestones: d.milestones, blocks: d.blocks, week: cal.dateInterval(of: .weekOfYear, for: at(12))!,
      today: at(12), calendar: cal)
    XCTAssertEqual(Int((pace.expectedFraction * 100).rounded()), 43, "the one due today isn't late yet")
    let n = try XCTUnwrap(nudge(.goalBehind, d, now: at(12), statuses: [g.id: pace.status], trajectories: [g.id: pace]))
    XCTAssertEqual(n.title, "Book 1 h for Garden Design")
    XCTAssertEqual(
      n.detail,
      "29% behind plan. Free today at 12:00.")
    XCTAssertEqual(
      n.fact.plainText,
      "A goal is \(pace.status.word.lowercased()). 29% behind plan. Free today at 12:00.")
    XCTAssertFalse(n.fact.plainText.contains("Units 1–3"))
  }

  func testUntouchedTopThingStatesFreeTime() throws {
    var d = AppData()
    let g = Goal(title: "Maps & Navigation")
    let m = Milestone(goalId: g.id, title: "Unit 2 · Reading contours I", dueDate: at(0, dayOffset: 12))
    var t = TaskItem(title: "Maps & Navigation – Unit 2 · Reading contours I", goalId: g.id, milestoneId: m.id, estimateMinutes: 120)
    t.topThingDay = day
    d.goals = [g]
    d.milestones = [m]
    d.tasks = [t]
    let n = try XCTUnwrap(nudge(.untouchedTopThing, d, now: at(13)))
    XCTAssertEqual(n.title, "Start Maps & Navigation Unit 2")
    XCTAssertEqual(n.detail, "Your Top Thing. Not ticked off yet. Free today at 13:00.")
    XCTAssertEqual(n.fact.plainText, n.detail)
  }

  /// Busy-only calendar sharing: the gateway sends the plain evidence (numbers, no titles).
  func testGatewaySendsPlainEvidenceWhenTitlesAreWithheld() throws {
    var (d, g, t) = garden()
    d.settings.ai = AISettings(enabled: true, sharing: [.goals: .full, .tasks: .basic, .calendar: .basic])
    d.blocks = [Block(title: t.title, taskId: t.id, goalId: g.id, start: at(9), end: at(11))]
    let n = try XCTUnwrap(nudge(.missedBlock, d, now: at(11, 30)))
    var input = CoachInput(data: d)
    input.facts = [n.fact]
    let raw = ContextGateway.preview(skill: .nudge, input: input).rawPrompt
    XCTAssertTrue(raw.contains("A block ended and isn’t ticked off. Planned for 09:00."), raw)
    XCTAssertFalse(raw.contains("The block \\\"Garden Design"), "titled fact text is withheld under busy-only calendar sharing")
  }

  func testFormatting() {
    // The 12-hour setting reaches the evidence too.
    TimeFormat.styleOverride = .twelve
    var (d, g, t) = garden()
    d.blocks = [Block(title: t.title, taskId: t.id, goalId: g.id, start: at(9), end: at(11))]
    XCTAssertEqual(nudge(.missedBlock, d, now: at(11, 30))?.detail, "Planned for 9:00 AM. Free today at 11:30 AM.")
    // Hours and minutes, never a bare number of minutes.
    d.blocks = [Block(title: t.title, taskId: t.id, goalId: g.id, start: at(9), end: at(10, 30))]
    d.sessions = [FocusSession(title: "Garden", blockId: d.blocks[0].id, start: at(9), plannedMinutes: 90)]
    d.sessions[0].end = at(9, 45)
    XCTAssertEqual(nudge(.missedBlock, d, now: at(11))?.detail.hasPrefix("You focused for 45 min of 1 h 30 min."), true)
    XCTAssertEqual(NudgeEvidence.short("Conversational Italian – Units 1–3 · Basics"), "Conversational Italian Units 1–3")
  }

  /// Overnight hours (11:00–01:00): "Close the day" only around 01:00, never the next morning.
  func testDailySyncFollowsOvernightHours() {
    var d = AppData()
    d.settings.planner.hours = WorkHours(startMinute: 11 * 60, endMinute: 60)
    func fires(_ now: Date) -> Bool { nudge(.noDailySync, d, now: now) != nil }
    XCTAssertFalse(fires(at(9)))
    XCTAssertFalse(fires(at(23)))
    XCTAssertTrue(fires(at(0, 50)))
    XCTAssertTrue(fires(at(2)))
    XCTAssertFalse(fires(at(8)))
    // Last night's review, saved just after the hours ended, is not tonight's; tonight's own is.
    d.reflections = [Reflection(kind: .daily, date: at(1, 5).addingTimeInterval(-86400), text: "")]
    XCTAssertTrue(fires(at(0, 50)))
    d.reflections = [Reflection(kind: .daily, date: at(0, 45), text: "")]
    XCTAssertFalse(fires(at(0, 50)))
  }
}
