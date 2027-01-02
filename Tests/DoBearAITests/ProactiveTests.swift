import DoBearCore
import XCTest

@testable import DoBearAI

final class ProactiveTests: XCTestCase {
  var cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }()
  /// 2026-11-18, a Wednesday.
  lazy var day = cal.date(from: DateComponents(year: 2026, month: 11, day: 18))!
  func at(_ h: Int, _ m: Int = 0, dayOffset: Int = 0) -> Date {
    day.addingTimeInterval(Double(dayOffset * 86400 + h * 3600 + m * 60))
  }
  func kinds(_ d: AppData, now: Date, events: [ExternalEvent] = [], statuses: [UUID: GoalStatus] = [:]) -> [NudgeKind] {
    NudgeRules.evaluate(NudgeContext(data: d, events: events, now: now, calendar: cal, goalStatuses: statuses)).map(\.kind)
  }

  func testMissedBlockFiresOnlyWhenUntouched() {
    var d = AppData()
    let b = Block(title: "Write", start: at(9), end: at(10))
    d.blocks = [b]
    XCTAssertTrue(kinds(d, now: at(10, 30)).contains(.missedBlock))
    d.sessions = [FocusSession(title: "Write", blockId: b.id, start: at(9), plannedMinutes: 60)]
    XCTAssertFalse(kinds(d, now: at(10, 30)).contains(.missedBlock), "a running session still counts")
    d.sessions[0].end = at(9, 40)
    XCTAssertTrue(kinds(d, now: at(10, 30)).contains(.missedBlock), "finished but not ticked off: offer a replan")
    d.blocks[0].completedAt = at(9, 40)
    XCTAssertFalse(kinds(d, now: at(10, 30)).contains(.missedBlock), "ticked off")
    d.blocks[0].completedAt = nil
    d.sessions = []
    XCTAssertFalse(kinds(d, now: at(9, 30)).contains(.missedBlock), "not missed before it ends")
  }

  /// Email, errands and calls are done without the focus timer.
  func testNothingAssumesTheFocusTimer() throws {
    var d = AppData()
    var t = TaskItem(title: "Reply to Sam")
    t.topThingDay = day
    d.tasks = [t]
    d.blocks = [Block(title: t.title, taskId: t.id, start: at(15), end: at(16))]
    XCTAssertFalse(kinds(d, now: at(14)).contains(.untouchedTopThing), "it has a time later today")
    XCTAssertFalse(kinds(d, now: at(16, 5)).contains(.missedBlock), "the Block ended card asks first")
    for now in [at(15, 20), at(16, 30)] {
      for n in NudgeRules.evaluate(NudgeContext(data: d, now: now, calendar: cal)) where n.blockID != nil {
        XCTAssertNotEqual(n.actions.first, .startFocus)
        XCTAssertFalse((n.title + n.detail + n.fact.text).contains("ot started"), n.detail)
      }
    }
    d.blocks[0].completedAt = at(15, 40)
    d.tasks[0].completedAt = at(15, 40)
    XCTAssertTrue(NudgeRules.evaluate(NudgeContext(data: d, now: at(16, 30), calendar: cal)).allSatisfy { $0.taskID == nil }, "ticking it is enough")
  }

  func testOverrunBlock() {
    var d = AppData()
    let b = Block(title: "Write", start: at(9), end: at(10))
    d.blocks = [b]
    d.sessions = [FocusSession(title: "Write", blockId: b.id, start: at(9), plannedMinutes: 60)]
    XCTAssertFalse(kinds(d, now: at(10, 5)).contains(.overrunBlock))
    XCTAssertTrue(kinds(d, now: at(10, 20)).contains(.overrunBlock))
  }

  func testGoalBehindAndOverbooked() {
    var d = AppData()
    let g = Goal(title: "Open the workshop")
    d.goals = [g]
    XCTAssertTrue(kinds(d, now: at(9), statuses: [g.id: .behind]).contains(.goalBehind))
    XCTAssertFalse(kinds(d, now: at(9), statuses: [g.id: .onPace]).contains(.goalBehind))
    d.blocks = [Block(title: "Big", start: at(14), end: at(18))]
    let meeting = ExternalEvent(id: "m", calendarId: "c", calendarTitle: "Work", title: "Sync", start: at(15), end: at(17), isAllDay: false, isPrivate: false)
    XCTAssertTrue(kinds(d, now: at(15), events: [meeting]).contains(.overbookedDay))
    XCTAssertFalse(kinds(d, now: at(9)).contains(.overbookedDay))
  }

  func testTopThingSyncStreakAndReschedules() {
    var d = AppData()
    var t = TaskItem(title: "Pitch deck")
    t.topThingDay = day
    d.tasks = [t]
    XCTAssertFalse(kinds(d, now: at(11)).contains(.untouchedTopThing))
    XCTAssertTrue(kinds(d, now: at(14)).contains(.untouchedTopThing))
    XCTAssertTrue(kinds(d, now: at(18)).contains(.noDailySync))
    d.reflections = [Reflection(kind: .daily, date: at(17, 50), text: "ok")]
    XCTAssertFalse(kinds(d, now: at(18)).contains(.noDailySync))
    d.sessions = [-1, -2].map { FocusSession(title: "f", start: at(9, dayOffset: $0), plannedMinutes: 25) }
    XCTAssertTrue(kinds(d, now: at(16, 30)).contains(.streakRisk))
    d.blocks = [-1, -2, -3].map { Block(title: "Pitch", taskId: t.id, start: at(9, dayOffset: $0), end: at(10, dayOffset: $0)) }
    XCTAssertTrue(kinds(d, now: at(8)).contains(.repeatedReschedules))
  }

  func testMeetingWithoutPrep() {
    var d = AppData()
    let e = ExternalEvent(id: "e1", calendarId: "c", calendarTitle: "Work", title: "Board", start: at(14), end: at(15), isAllDay: false, isPrivate: false)
    XCTAssertTrue(kinds(d, now: at(12), events: [e]).contains(.meetingWithoutPrep))
    d.blocks = [Block(title: "Prep Board", start: at(13, 30), end: at(13, 45))]
    XCTAssertFalse(kinds(d, now: at(12), events: [e]).contains(.meetingWithoutPrep))
  }

  func testLedgerQuietHoursCapAndDismiss() {
    var d = AppData()
    d.blocks = (0..<5).map { Block(title: "B\($0)", start: at(8 + $0), end: at(8 + $0, 30)) }
    let nudges = NudgeRules.evaluate(NudgeContext(data: d, now: at(13), calendar: cal))
    XCTAssertGreaterThanOrEqual(nudges.count, 3)
    var ledger = NudgeLedger()
    let settings = ProactiveSettings(maxPerDay: 2, quietStartMinute: 21 * 60, quietEndMinute: 8 * 60)
    let first = ledger.admit(nudges, settings: settings, now: at(13), calendar: cal)
    XCTAssertEqual(first.fresh.count, 2)
    let again = ledger.admit(nudges, settings: settings, now: at(13, 15), calendar: cal)
    XCTAssertEqual(again.fresh.count, 0, "never re-notify the same nudge")
    XCTAssertEqual(again.visible.count, 2)
    var quiet = NudgeLedger()
    XCTAssertTrue(quiet.admit(nudges, settings: settings, now: at(22), calendar: cal).fresh.isEmpty)
    quiet.dismissed.insert(nudges[0].id)
    XCTAssertFalse(quiet.admit(nudges, settings: settings, now: at(13), calendar: cal).visible.contains { $0.id == nudges[0].id })
  }

  // MARK: Gateway privacy

  private func shared(_ d: AppData, facts: [CoachFact], events: [ExternalEvent] = []) -> String {
    var input = CoachInput(data: d)
    input.facts = facts
    input.events = events
    return ContextGateway.preview(skill: .nudge, input: input).rawPrompt
  }

  func testNudgeFactsRespectPrivacy() {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, sharing: [.goals: .full, .tasks: .basic, .calendar: .basic], privateCalendarIds: ["secret"])
    let hidden = Goal(title: "Therapy", isPrivate: true)
    let open = Goal(title: "Open the workshop")
    d.goals = [hidden, open]
    let behind = NudgeRules.evaluate(NudgeContext(data: d, now: at(9), calendar: cal, goalStatuses: [hidden.id: .behind, open.id: .behind]))
    let raw = shared(d, facts: behind.map(\.fact))
    XCTAssertFalse(raw.contains("Therapy"))
    XCTAssertTrue(raw.contains("Open the workshop"))

    let privateMeeting = ExternalEvent(id: "p", calendarId: "secret", calendarTitle: "Me", title: "Doctor", start: at(11), end: at(12), isAllDay: false, isPrivate: false)
    let workMeeting = ExternalEvent(id: "w", calendarId: "work", calendarTitle: "Work", title: "Board review", start: at(11), end: at(12), isAllDay: false, isPrivate: false)
    let events = [privateMeeting, workMeeting]
    let prep = NudgeRules.evaluate(NudgeContext(data: d, events: events, now: at(10), calendar: cal)).filter { $0.kind == .meetingWithoutPrep }
    XCTAssertEqual(prep.count, 2)
    let raw2 = shared(d, facts: prep.map(\.fact), events: events)
    XCTAssertFalse(raw2.contains("Doctor"), "private calendars are never sent")
    XCTAssertFalse(raw2.contains("Board review"), "busy-only calendar strips titles")
    XCTAssertTrue(raw2.contains("A meeting at"))
  }

  func testFactsNeverSentWithAIOff() {
    var d = AppData()
    d.settings.ai.enabled = false
    let raw = shared(d, facts: [CoachFact(text: "Secret title", plainText: "untitled-fact")])
    XCTAssertFalse(raw.contains("Secret title"))
    XCTAssertFalse(raw.contains("untitled-fact"))
  }

  func testBreakDownGoalValidatesDrafts() throws {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true)
    let g = Goal(title: "Run 6 miles")
    d.goals = [g, Goal(title: "Other")]
    var input = CoachInput(data: d)
    input.selectedOnboardingGoal = g.id
    let preview = ContextGateway.preview(skill: .breakDownGoal, input: input)
    XCTAssertFalse(preview.rawPrompt.contains("Other"))
    let log = AIRequestLogEntry(skill: "x", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let reply = #"{"message":"Three steps.","milestones":[{"title":"First 3 miles","due":null,"tasks":[{"title":"Easy run","minutes":30}]}]}"#
    let result = try SkillValidator.decode(reply, preview: preview, log: log)
    XCTAssertEqual(result.milestones.first?.milestone.goalId, g.id)
    XCTAssertEqual(result.milestones.first?.tasks.first?.milestoneId, result.milestones.first?.id)
    XCTAssertThrowsError(try SkillValidator.decode(#"{"message":"x","milestones":[],"extra":1}"#, preview: preview, log: log))
  }

  /// Owner (2026-11-30): each suggestion assumes the earlier ones are accepted, so cards never offer the same time.
  func testSuggestionsClaimDifferentSlots() {
    var d = AppData()
    let goals = (1...4).map { Goal(title: "Goal \($0)") }
    d.goals = goals
    let nudges = NudgeRules.evaluate(
      NudgeContext(data: d, now: at(9), calendar: cal, goalStatuses: Dictionary(uniqueKeysWithValues: goals.map { ($0.id, .behind) })))
    let slots = nudges.filter { $0.kind == .goalBehind }.compactMap(\.slot)
    XCTAssertEqual(slots.count, 4)
    for (i, a) in slots.enumerated() {
      XCTAssertEqual(a.duration, 3600)
      for b in slots[(i + 1)...] { XCTAssertFalse(a.intersects(b) && a.end != b.start && b.end != a.start, "\(a) overlaps \(b)") }
    }
    let starts = Set(nudges.filter { $0.kind == .goalBehind }.map { $0.detail.components(separatedBy: "today ").last ?? "" })
    XCTAssertEqual(starts.count, 4, "each card quotes a different time")
  }

  // MARK: Integration pass (2026-12-17)

  func nudges(_ d: AppData, now: Date, statuses: [UUID: GoalStatus] = [:]) -> [Nudge] {
    NudgeRules.evaluate(NudgeContext(data: d, now: now, calendar: cal, goalStatuses: statuses))
  }

  func testGoalBehindSkipsKeepUpPausedAndFinishedOutcomes() {
    var d = AppData()
    var keep = Goal(title: "Sleep 7–8 hours")
    keep.kind = .keepUp
    var paused = Goal(title: "Side project")
    paused.kind = .project
    paused.pausedAt = at(8)
    var outcome = Goal(title: "Maths exam")
    outcome.kind = .outcome
    let exam = Milestone(goalId: outcome.id, title: "Paper 1", dueDate: at(9, dayOffset: -10), isPinned: true)
    d.goals = [keep, paused, outcome]
    d.milestones = [exam]
    let statuses: [UUID: GoalStatus] = [keep.id: .offTrack, paused.id: .behind, outcome.id: .behind]
    XCTAssertFalse(kinds(d, now: at(9), statuses: statuses).contains(.goalBehind))
    // Before the exam the outcome still gets its nudge, counting down to the exam.
    d.milestones[0].dueDate = at(9, dayOffset: 10)
    let behind = nudges(d, now: at(9), statuses: statuses).filter { $0.kind == .goalBehind }
    XCTAssertEqual(behind.map(\.goalID), [outcome.id])
    XCTAssertTrue(behind[0].detail.contains("Paper 1"), behind[0].detail)
  }

  func testIfThenPlanRidesOnItsTriggerNudge() {
    var d = AppData()
    let season = Season(title: "S", start: at(0, dayOffset: -10), end: at(0, dayOffset: 60))
    var g = Goal(seasonId: season.id, title: "Open the workshop")
    var plan = GoalObstacle(obstacle: "I skip a block", plan: "Do 30 min after lunch")
    plan.trigger = .missedBlock
    var manual = GoalObstacle(obstacle: "Tired", plan: "Walk first")
    manual.trigger = .manual
    g.obstacles = [plan, manual]
    d.seasons = [season]
    d.goals = [g]
    d.blocks = [Block(title: "Write", goalId: g.id, start: at(9), end: at(10))]
    let list = nudges(d, now: at(10, 30))
    XCTAssertFalse(list.contains { $0.kind == .ifThenPlan }, "no second card")
    let missed = try! XCTUnwrap(list.first { $0.kind == .missedBlock })
    XCTAssertTrue(missed.detail.hasSuffix("Your plan: Do 30 min after lunch."), missed.detail)
    XCTAssertFalse(missed.detail.contains("Walk first"), "manual plans don't trigger")
  }

  func testDirectActions() {
    var d = AppData()
    let t = TaskItem(title: "Write", estimateMinutes: 30)
    d.tasks = [t]
    d.blocks = [Block(title: "Write", taskId: t.id, start: at(9), end: at(10))]
    let missed = try! XCTUnwrap(nudges(d, now: at(10, 30)).first { $0.kind == .missedBlock })
    if missed.slot != nil {
      XCTAssertEqual(missed.actions, [.markDone, .bookSlot, .replan, .startFocus])
    } else {
      XCTAssertEqual(missed.actions, [.markDone, .replan, .startFocus])
    }
    // Built directly so the result doesn't depend on free time.
    let base = Nudge(id: "x", kind: .missedBlock, title: "", detail: "", actions: [.replan, .startFocus],
                     fact: CoachFact(text: "", plainText: ""), blockID: UUID(), taskID: UUID(), goalID: nil, weight: 1)
    var slotted = base
    slotted.slot = DateInterval(start: at(13), duration: 1800)
    XCTAssertEqual(NudgeRules.withDirectActions([slotted])[0].actions, [.bookSlot, .replan, .startFocus])
    XCTAssertEqual(NudgeRules.withDirectActions([base])[0].actions, [.replan, .startFocus], "no slot, no booking")
    let resched = Nudge(id: "r", kind: .repeatedReschedules, title: "", detail: "", actions: [.protectSlot, .startFocus],
                        fact: CoachFact(text: "", plainText: ""), blockID: nil, taskID: UUID(), goalID: nil, weight: 1)
    XCTAssertEqual(NudgeRules.withDirectActions([resched])[0].actions.first, .unstick)
    XCTAssertEqual(NudgeAction.openSync.title, "Daily review")
  }
}


extension ProactiveTests {
  func testMeetingPrepBeforeOverrun() {
    var d = AppData()
    let b = Block(title: "Write", start: at(9), end: at(10))
    d.blocks = [b]
    d.sessions = [FocusSession(title: "Write", blockId: b.id, start: at(9), plannedMinutes: 60)]
    let e = ExternalEvent(id: "e1", calendarId: "c", calendarTitle: "Work", title: "Board", start: at(11), end: at(12), isAllDay: false, isPrivate: false)
    let ordered = kinds(d, now: at(10, 20), events: [e])
    XCTAssertEqual(ordered.filter { $0 == .meetingWithoutPrep || $0 == .overrunBlock }, [.meetingWithoutPrep, .overrunBlock])
  }

  func testNineBatchesAndQuietTime() {
    let prefs = PlannerPreferences()
    var book = NudgeLedger()
    func note(_ id: Int, _ kind: NudgeKind) -> Nudge {
      Nudge(id: String(id), kind: kind, title: "Test", detail: "", actions: [], fact: CoachFact(text: "", plainText: ""),
            blockID: nil, taskID: nil, goalID: nil, weight: 0)
    }
    let ordinary = [note(1, .goalBehind), note(2, .missedHabit), note(3, .noDailySync)]
    XCTAssertTrue(book.batches(ordinary, preferences: prefs, now: at(8), calendar: cal).isEmpty)
    XCTAssertEqual(book.batches([note(4, .lateStart)], preferences: prefs, now: at(8), calendar: cal).count, 1)
    let result = book.batches(ordinary + (5...15).map { note($0, .missedBlock) }, preferences: prefs, now: at(10), calendar: cal)
    XCTAssertEqual(result.count, 8)
    XCTAssertEqual(result.first?.count, 3)
    XCTAssertTrue(book.batches([note(20, .lateStart)], preferences: prefs, now: at(11), calendar: cal).isEmpty)
  }
}
