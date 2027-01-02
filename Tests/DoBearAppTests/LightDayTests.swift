import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear
@testable import DoBearAI

/// "You have 4 h free today": when the card shows, what its button books, and when it stays quiet.
@MainActor final class LightDayTests: XCTestCase {
  private var folder: URL!, env: AppEnvironment!, monday: Date!, gym: Goal!
  private var store: DataStore { env.store }
  private var coach: CoachProactive { .shared }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-light-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    monday = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21))!
    AppClock.override = at(2, 10)
    let season = Season(title: "Season 1", start: at(-14, 0), end: at(56, 0))
    gym = Goal(seasonId: season.id, title: "Strength programme", now: season.start)
    gym.weeklyHours = 3
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 9 * 60, endMinute: 18 * 60))
      d.settings.planner.answerPlanning()
      d.seasons = [season]; d.goals = [self.gym]
      // An hour done on Monday: 2 h still needed.
      d.blocks = [Block(title: "Strength programme", goalId: self.gym.id, start: self.at(0, 9), end: self.at(0, 10), completedAt: self.at(0, 10))]
    }
  }
  override func tearDown() async throws { store.propose(nil); AppClock.override = nil; env = nil; try? FileManager.default.removeItem(at: folder) }

  private func at(_ day: Int, _ hour: Double) -> Date {
    env.calendar.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: env.calendar.date(byAdding: .day, value: day, to: monday)!)!
  }
  private var card: Nudge? { coach.nudges(env).first { $0.kind == .lightDay } }
  private func book(_ title: String, _ from: Double, _ to: Double, day: Int = 2, goal: UUID? = nil) {
    store.mutate(undoable: false) { $0.blocks.append(Block(title: title, goalId: goal, start: self.at(day, from), end: self.at(day, to))) }
  }

  func testAShortGoalOffersToFillTodayAndLeavesRoom() throws {
    let nudge = try XCTUnwrap(card)
    let free = DayLoad(day: env.todayWorkDay, env: env).free
    XCTAssertEqual(nudge.title, "You have \(TimeFormat.duration(minutes: free)) free today", "the same figure as the Today card")
    XCTAssertEqual(nudge.detail, "Strength programme still needs 2 h this week.")
    XCTAssertFalse(coach.nudges(env).contains { $0.kind == .goalBehind && $0.goalID == gym.id }, "one card per goal")
    XCTAssertTrue(TodayNudges.items(env: env, proactive: coach, limit: 3).contains { $0.kind == .lightDay })

    let before = store.blocks
    coach.perform(.fillDay, nudge, env: env)
    let plan = try XCTUnwrap(store.pendingChangeSet), new = plan.ops.compactMap(\.after)
    XCTAssertEqual(store.blocks, before, "nothing is booked before Keep")
    XCTAssertNil(card, "quiet while the plan waits")
    XCTAssertEqual(new.reduce(0) { $0 + $1.minutes }, 120)
    XCTAssertTrue(new.allSatisfy { $0.goalId == gym.id && $0.start >= AppClock.now && $0.end <= at(2, 18) })

    store.propose(nil)
    XCTAssertNotNil(card, "Discard brings it back")
    coach.perform(.fillDay, card, env: env)
    XCTAssertTrue(env.accept(try XCTUnwrap(store.pendingChangeSet), kept: true))
    XCTAssertNil(card, "gone once kept")
  }

  func testWorkDueSoonCountsButALibraryOfErrandsDoesNot() throws {
    store.mutate(undoable: false) { d in
      d.goals = []
      d.tasks = (0..<5).map { TaskItem(title: "Someday \($0)", estimateMinutes: 30) }
    }
    XCTAssertNil(card, "free time alone is not a reason")
    store.mutate(undoable: false) { $0.tasks.append(TaskItem(title: "Send the invoice", estimateMinutes: 45, dueDate: self.at(3, 0))) }
    XCTAssertEqual(card?.detail, "Send the invoice is due tomorrow.")
    coach.perform(.fillDay, card, env: env)
    XCTAssertTrue(store.pendingChangeSet?.ops.contains { $0.after?.title == "Send the invoice" } == true)
  }

  private func titles() -> [String] { store.pendingChangeSet?.ops.compactMap(\.after).sorted { $0.start < $1.start }.map(\.title) ?? [] }

  func testLateErrandsAreNeverTheReasonButAreAddedWhenThereIsRoom() throws {
    let goals = store.data.goals
    store.mutate(undoable: false) { d in
      d.goals = []
      d.tasks = [TaskItem(title: "Expense report", estimateMinutes: 30, dueDate: self.at(-8, 9)),
                 TaskItem(title: "Last month’s form", estimateMinutes: 30, dueDate: self.at(-20, 9))]
    }
    XCTAssertNil(card, "late errands alone are not a reason")
    store.mutate(undoable: false) { $0.tasks.append(TaskItem(title: "Send the invoice", estimateMinutes: 45, dueDate: self.at(3, 0))) }
    XCTAssertEqual(card?.detail, "Send the invoice is due tomorrow.")
    coach.perform(.fillDay, try XCTUnwrap(card), env: env)
    XCTAssertEqual(Set(titles()), ["Send the invoice", "Expense report"], "over two weeks late stays on the list")
    store.propose(nil)

    store.mutate(undoable: false) { $0.goals = goals }
    coach.perform(.fillDay, try XCTUnwrap(card), env: env)
    XCTAssertTrue(titles().contains("Expense report") && titles().contains("Strength programme"))
    let new = store.pendingChangeSet!.ops.compactMap(\.after).sorted { $0.start < $1.start }
    for (a, b) in zip(new, new.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
  }

  func testLateErrandsNeverTakeTheTimeOfDueWorkOrGoals() throws {
    // Three of six open hours are done. Up to 80% may be used, so 1 h 45 min is left: all of it goes to the goal, none to the errand.
    book("Workshop", 10, 13)
    AppClock.override = at(2, 13)
    store.mutate(undoable: false) { d in
      d.blocks.append(Block(title: "Visit", kind: .hold, start: self.at(2, 16), end: self.at(2, 18)))
      d.blocks[1].completedAt = self.at(2, 13)
      d.tasks = [TaskItem(title: "Expense report", estimateMinutes: 60, dueDate: self.at(-8, 9))]
    }
    coach.perform(.fillDay, try XCTUnwrap(card), env: env)
    XCTAssertFalse(titles().contains("Expense report"))
    XCTAssertEqual(store.pendingChangeSet?.ops.compactMap(\.after).filter { $0.goalId == gym.id }.reduce(0) { $0 + $1.minutes }, 105)
  }

  func testOverdueCardsDoNotHideIt() {
    store.mutate(undoable: false) { d in d.tasks = (0..<6).map { TaskItem(title: "Late \($0)", estimateMinutes: 30, dueDate: self.at(-2, 0)) } }
    XCTAssertTrue(TodayNudges.items(env: env, proactive: coach, limit: 3).contains { $0.kind == .lightDay })
  }

  func testAFullListStillLeavesPartOfTheDayFree() throws {
    store.mutate(undoable: false) { d in d.tasks = (0..<12).map { TaskItem(title: "Part \($0)", goalId: self.gym.id, estimateMinutes: 60, dueDate: self.at(4, 0)) } }
    coach.perform(.fillDay, try XCTUnwrap(card), env: env)
    let plan = try XCTUnwrap(store.pendingChangeSet)
    let load = DayLoad(day: env.todayWorkDay, now: AppClock.now, preferences: store.settings.planner, blocks: plan.applied(to: store.blocks), events: [], calendar: env.calendar)
    XCTAssertGreaterThanOrEqual(load.free, 60)
    XCTAssertTrue(env.accept(plan, kept: true))
    XCTAssertNil(card)
  }

  func testQuietWhenItShouldBe() {
    XCTAssertNotNil(card)
    func quiet(_ what: String, _ change: (inout AppData) -> Void) {
      let saved = store.data
      store.mutate(undoable: false, change)
      XCTAssertNil(card, what)
      store.mutate(undoable: false) { $0 = saved }
      XCTAssertNotNil(card, "\(what): back again")
    }
    let today = at(2, 0)
    quiet("rest day") { $0.settings.planner.restDays = [today] }
    quiet("day off") { $0.settings.planner.workDays = [2, 3] }
    quiet("paused goal") { $0.goals[0].pausedAt = today }
    quiet("hours already booked ahead") { $0.blocks.append(Block(title: "Gym", goalId: self.gym.id, start: self.at(3, 9), end: self.at(3, 11))) }
    quiet("a day that is mostly booked") { $0.blocks.append(Block(title: "Workshop", start: self.at(2, 10), end: self.at(2, 15.75))) }
    for answer in LightDay.easedAnswers {
      quiet(answer) { $0.reflections.append(Reflection(kind: .weekly, date: self.at(-1, 18), text: "Fine\n\nWorkload · " + answer, now: self.at(-1, 18))) }
    }
    AppClock.override = at(2, 16.5)
    XCTAssertNil(card, "less than two hours left")
    AppClock.override = at(2, 20)
    XCTAssertNil(card, "after work")
  }

  func testRoutineDaysAndTheOffSwitch() throws {
    store.mutate(undoable: false) { $0.goals[0].weekRhythm = WeekRhythm(sessions: 3, minutes: 60, days: [2, 4, 6]) }
    coach.perform(.fillDay, try XCTUnwrap(card), env: env)
    XCTAssertEqual(store.pendingChangeSet?.ops.compactMap { $0.after?.minutes }, [60], "one full session on a set day")
    store.propose(nil)
    AppClock.override = at(3, 10)
    XCTAssertNil(card, "Thursday isn’t one of its days")
    AppClock.override = at(2, 10)
    let saved = coach.settings
    coach.settings.enabled = false
    XCTAssertNil(card)
    coach.settings = saved
  }

  func testCoachMayRewordItButNotItsFigures() throws {
    let nudge = try XCTUnwrap(card)
    XCTAssertTrue(ReminderCopy.permits(.lightDay, mode: .reflective))
    XCTAssertNil(ReminderCopy.verified("Strength programme still needs 5 h this week.", for: nudge))
    XCTAssertFalse(nudge.fact.plainText.contains("Strength"), "no titles when sharing is off")
  }
}
