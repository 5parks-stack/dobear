import DoBearPlanner
import DoBearCore
import SwiftUI
import XCTest
@testable import DoBear

/// Exercise the controls in an off-screen window with a temporary planner.
@MainActor final class SixthJourneyTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var window: NSWindow!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 600, height: 740),
                      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    window.close()
    AppClock.override = nil
    window = nil
    env.store.saveNow()
    env = nil
    try FileManager.default.removeItem(at: folder)
  }

  private func show(_ view: some View) {
    let host = NSHostingView(rootView: view.environmentObject(env.store).environmentObject(env))
    window.contentView = host
    window.setContentSize(host.fittingSize)
    window.orderBack(nil)
    settle()
  }

  private func settle() {
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
  }

  private var store: DataStore { env.store }
  private func day(_ offset: Int, _ hour: Int = 0) -> Date {
    let cal = env.calendar
    let start = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: hour))!
    return cal.date(byAdding: .day, value: offset, to: start)!
  }

  private func plan(_ date: Date) throws {
    let before = store.blocks
    env.present(env.planner.plan(.week(date), .pick))
    XCTAssertEqual(store.blocks, before)
    let proposal = try XCTUnwrap(store.pendingChangeSet)
    env.accept(proposal, kept: true)
    XCTAssertGreaterThan(store.blocks.count, before.count)
  }

  func testFirstWeek() throws { try firstWeek(skip: false) }
  func testSkippedSetup() throws { try firstWeek(skip: true) }

  private func firstWeek(skip: Bool) throws {
    AppClock.override = day(3, 7)
    let flow = OnboardingFlow()
    flow.attach(env)
    if skip {
      flow.setUpLater()
      XCTAssertTrue(store.data.seasons.isEmpty)
    } else {
      flow.journey.start = day(3)
      flow.commitSeason()
      XCTAssertEqual(store.data.seasons.first?.start, day(3))
    }
    store.mutate { data in
      for i in 0..<20 {
        data.tasks.append(TaskItem(title: "Work \(i)", estimateMinutes: 30, dueDate: day(3 + i % 7), now: day(3)))
      }
    }
    try plan(day(3))
    for i in 3...9 {
      AppClock.override = day(i, 19)
      let range = DateInterval(start: day(i), end: day(i + 1))
      if let id = store.blocks(in: range).first?.taskId, let task = store.tasks.first(where: { $0.id == id }) {
        Actions.toggle(task, store: store)
        XCTAssertNotNil(store.tasks.first { $0.id == id }?.completedAt)
      }
      let before = store.blocks
      env.present(env.replanDayPlan())
      XCTAssertEqual(store.blocks, before)
      if let p = store.pendingChangeSet { env.accept(p, kept: true) }
      show(DailyReviewView())
      let digest = ReviewDigest(env: env, store: store, period: range, weekly: false)
      XCTAssertEqual(digest.days.count, 1)
      XCTAssertEqual(digest.plannedHours, Figures.plannedHours(store.blocks(in: range), in: range))
    }
    show(WeeklyReviewView())
    let week = ReviewDigest(env: env, store: store, period: DateInterval(start: day(3), end: day(10)), weekly: true)
    XCTAssertEqual(week.days.count, 7)
    store.upsert(TaskItem(title: "Next", estimateMinutes: 40, dueDate: day(11)), in: \.tasks)
    try plan(day(10))
  }

  /// The weekly review asks for check-ins on goals still being kept up, not on one left in a season long over.
  func testAFinishedSeasonsKeepUpGoalIsNotAskedAbout() {
    let old = Season(title: "Autumn", start: day(-90), end: day(-10)), now = Season(title: "Winter", start: day(-3), end: day(80))
    let goals = [old, now].map { season in
      var g = Goal(seasonId: season.id, title: season.title)
      g.kind = .keepUp
      return g
    }
    store.mutate { $0.seasons = [old, now]; $0.goals = goals }
    AppClock.override = day(5, 18)
    let asked = GoalKindReviewCard.goals(store: store, period: DateInterval(start: day(0), end: day(7)), calendar: env.calendar)
    XCTAssertEqual(asked.map(\.title), ["Winter"])
  }

  /// The exam leaves Today's pinned list once its goal is archived or has its result, and comes back with an undo.
  func testAFinishedGoalsExamLeavesToday() {
    var goal = Goal(title: "French")
    goal.kind = .outcome
    let exam = Milestone(goalId: goal.id, title: "Paper 1", dueDate: day(-2), isPinned: true)
    store.mutate { $0.goals = [goal]; $0.milestones = [exam] }
    AppClock.override = day(1, 9)
    XCTAssertEqual(PinnedMilestonesCard.items(store).count, 1)
    GoalKindFlow.setResult(GoalResult(text: "82%", noResult: false, date: day(1)), goal: goal.id, store: store)
    XCTAssertEqual(PinnedMilestonesCard.items(store).count, 0)
    store.undo()
    XCTAssertEqual(PinnedMilestonesCard.items(store).count, 1)
    store.mutate { $0.goals[0].archived = true }
    XCTAssertEqual(PinnedMilestonesCard.items(store).count, 0)
  }

  func testNewYear() throws {
    AppClock.override = day(-1, 18)
    let flow = OnboardingFlow()
    flow.attach(env)
    flow.journey.start = day(0)
    flow.commitSeason()
    let season = try XCTUnwrap(store.data.seasons.first)
    let habit = Habit(title: "Read", schedule: .daily, now: day(0))
    store.mutate { $0.habits = [habit] }
    store.upsert(Goal(seasonId: season.id, title: "Learn"), in: \.goals)
    for i in -1...7 {
      AppClock.override = day(i, 18)
      XCTAssertEqual(season.dayNumber(on: AppClock.now), i + 1)
      if i >= 0 { Actions.toggleHabitToday(habit, env: env) }
      let range = env.calendar.dateInterval(of: .weekOfYear, for: AppClock.now)!
      XCTAssertEqual(range.start, day(i < 3 ? -4 : 3))
      let digest = ReviewDigest(env: env, store: store, period: range, weekly: true)
      XCTAssertEqual(digest.days.first?.date, range.start)
      XCTAssertEqual(digest.habits.count, 1)
      if [-1, 0, 2, 3].contains(i) { show(WeeklyReviewView()) }
    }
  }

  func testExam() throws {
    AppClock.override = day(3, 7)
    let season = Season(title: "Winter", start: day(0), end: day(70))
    var goal = Goal(seasonId: season.id, title: "Physics")
    goal.kind = .outcome
    let topic = Milestone(goalId: goal.id, title: "Light")
    let exam = Milestone(goalId: goal.id, title: "Paper", dueDate: day(9, 10), isPinned: true)
    let paper = TaskItem(title: "Past paper", goalId: goal.id, estimateMinutes: 60, dueDate: day(6))
    store.mutate { d in
      d.seasons = [season]; d.goals = [goal]; d.milestones = [topic, exam]; d.tasks = [paper]
    }
    show(GoalEditor(goal: goal))
    XCTAssertEqual(OutcomeTimeline.topics(goal: goal.id, milestones: store.milestones), [topic])
    try plan(day(3))
    XCTAssertTrue(store.blocks.contains { $0.taskId == paper.id })
    GoalKindFlow.update(milestone: exam.id, store: store) { $0.dueDate = day(12, 10) }
    AppClock.override = day(10)
    XCTAssertEqual(OutcomeTimeline.nextExam(goal: goal, milestones: store.milestones, now: AppClock.now)?.dueDate, day(12, 10))
    AppClock.override = day(22)
    XCTAssertNil(OutcomeTimeline.nextExam(goal: goal, milestones: store.milestones, now: AppClock.now))
    GoalKindFlow.update(milestone: exam.id, store: store) {
      $0.result = GoalResult(text: "82", percent: 82, date: AppClock.now)
      $0.isDone = true
    }
    show(GoalDetailView(goalId: goal.id).frame(width: 850, height: 760))
    XCTAssertEqual(OutcomeTimeline.exams(goal: goal.id, milestones: store.milestones).first?.result?.percent, 82)
  }

  func testShifts() throws {
    AppClock.override = day(3, 7)
    let cal = env.calendar
    var p = PlannerPreferences(workDays: [2,3,5,6,7], hours: WorkHours(startMinute: 1200, endMinute: 120))
    p.weekdayHours = [3: WorkHours(startMinute: 600, endMinute: 900)]
    p.restDays = [day(7)]
    p.lateHoursCountForPreviousDay = true
    p.meals = try JSONDecoder().decode([MealBreak].self, from: Data(#"[{"title":"Break","minute":30,"minutes":30},{"title":"Lunch","minute":720,"minutes":30}]"#.utf8))
    store.updateSettings { $0.planner = p }
    store.mutate { d in
      d.tasks = (0..<80).map { TaskItem(title: "Shift \($0)", estimateMinutes: 30, now: day(2)) }
    }
    try plan(day(3))
    let meals = p.protectedMeals(in: DateInterval(start: day(3), end: day(10)), calendar: cal)
    XCTAssertEqual(meals.count, 4)
    for b in store.blocks {
      XCTAssertTrue(p.isWorkTime(b.start, calendar: cal))
      XCTAssertTrue(p.isWorkTime(b.end.addingTimeInterval(-1), calendar: cal))
      XCTAssertFalse(meals.contains { $0.1.start < b.end && $0.1.end > b.start })
    }
    AppClock.override = day(4, 1)
    show(DailyReviewView())
    XCTAssertEqual(env.currentWorkDay, p.workDay(for: day(3), calendar: cal))
    XCTAssertEqual(env.currentWorkDay.end, day(4, 2))
  }

  func testBacklog() throws {
    AppClock.override = day(3, 8)
    let tasks = (0..<60).map { TaskItem(title: "Late \($0)", estimateMinutes: 25, dueDate: day(2), now: day(-5)) }
    store.mutate { d in d.tasks = tasks }
    AppClock.override = day(10, 8)
    env.selectedDate = AppClock.now
    env.replan()
    XCTAssertTrue(store.blocks.isEmpty)
    if let p = store.pendingChangeSet { env.accept(p, kept: true) }
    if store.blocks.isEmpty { try plan(day(10)) }
    show(WeeklyReviewView())
    let ids = Set(store.blocks.map(\.id))
    for (i,t) in tasks.prefix(40).enumerated() {
      store.delete(t.id, in: \.tasks)
      XCTAssertEqual(store.tasks.count, 59 - i)
      XCTAssertFalse(store.blocks.contains { $0.taskId == t.id })
    }
    for i in 1...40 {
      store.undo()
      XCTAssertEqual(store.tasks.count, 20 + i)
    }
    XCTAssertEqual(Set(store.blocks.map(\.id)), ids)
  }
}
