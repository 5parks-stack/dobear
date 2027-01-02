import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// The same figure is the same number on every screen. One demo week (Wednesday 23 December 2026, 10:30, week 8 of a
/// 12-week season), read through the functions each screen uses, and checked against totals worked out by hand.
@MainActor final class FiguresAgreeTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }
  private var cal: Calendar { env.calendar }
  private var monday = Date()
  private var season: Season!
  private var customers: Goal!, exam: Goal!, gym: Goal!, sleep: Goal!

  private func at(_ day: Int, _ hour: Double) -> Date {
    cal.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: cal.date(byAdding: .day, value: day, to: monday)!)!
  }
  private var now: Date { at(2, 10.5) }
  private var week: DateInterval { cal.dateInterval(of: .weekOfYear, for: now)! }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-figures-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    monday = cal.date(from: DateComponents(year: 2026, month: 12, day: 21))!
    AppClock.override = now
    seed()
    env.selectedDate = now
  }
  override func tearDown() async throws {
    AppClock.override = nil
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }

  private func seed() {
    let start = at(-49, 0)
    season = Season(title: "Season 2", start: start, end: at(35, 0))
    customers = Goal(seasonId: season.id, title: "Get the first 50 paying customers", now: start)
    customers.kind = .project; customers.weeklyHours = 8
    exam = Goal(seasonId: season.id, title: "Pass the cloud architect exam", now: start)
    exam.kind = .outcome; exam.weeklyHours = 5
    gym = Goal(seasonId: season.id, title: "Finish a 12-week strength programme", targetValue: 48, unit: "sessions", progressValue: 30, now: start)
    gym.progressMeasure = .count
    sleep = Goal(seasonId: season.id, title: "Asleep by 22:30", targetValue: 60, unit: "nights", progressValue: 39, now: start)
    sleep.progressMeasure = .count
    var tasks = [TaskItem](), blocks = [Block](), sessions = [FocusSession]()
    // (day, start, hours, title, goal, done)
    let plan: [(Int, Double, Double, String, Goal, Bool)] = [
      (-15, 9, 3, "First sales page", customers, true),
      (0, 9, 1.5, "Networking questions", exam, true), (0, 17, 1, "Gym: upper body", gym, true),
      (1, 9, 2, "Cold call 20 barbershops", customers, true), (1, 13.5, 1.5, "Mock exam 2", exam, true),
      (1, 21, 0.75, "Plan tomorrow", sleep, false),  // missed
      (2, 6, 1, "Gym: legs", gym, true), (2, 9.5, 1.5, "Fix the double-booking bug", customers, false),  // running now
      (2, 15, 1.5, "Rebuild the pricing page", customers, false), (2, 21, 0.75, "Read, phone in the kitchen", sleep, false),
      (4, 9, 1.5, "Mock exam 3", exam, false),
    ]
    for (day, from, hours, title, goal, done) in plan {
      let end = at(day, from + hours)
      let task = TaskItem(title: title, goalId: goal.id, estimateMinutes: Int(hours * 60), dueDate: at(day, from), completedAt: done ? end : nil)
      tasks.append(task)
      blocks.append(Block(title: title, taskId: task.id, goalId: goal.id, start: at(day, from), end: end, completedAt: task.completedAt))
    }
    // Ticked without a block: 45 minutes for the exam. Five of the sleep goal's seven tasks are done.
    tasks.append(TaskItem(title: "Flash cards", goalId: exam.id, estimateMinutes: 45, completedAt: at(1, 18)))
    for i in 0..<5 { tasks.append(TaskItem(title: "Wind down \(i)", goalId: sleep.id, estimateMinutes: 15, completedAt: at(-20 + i, 22))) }
    tasks.append(TaskItem(title: "File the company return", dueDate: at(-1, 0)))
    let payments = TaskItem(title: "Set up card payments", goalId: customers.id, estimateMinutes: 60, dueDate: at(4, 16))
    tasks.append(payments)
    // Tasks a habit makes, one of them behind.
    for day in [-1, 2, 3] {
      var task = TaskItem(title: "No phone for the first hour", estimateMinutes: 10, dueDate: at(day, 7))
      task.habitId = UUID()
      tasks.append(task)
    }
    // Four pomodoro rounds beside the mock exam (goal only), and 40 minutes linked only to an open task.
    var pomodoro = FocusSession(title: "Mock exam 2", goalId: exam.id, start: at(1, 13.5), plannedMinutes: 115)
    var config = PomodoroConfig.classic
    config.roundsCompleted = 4
    pomodoro.pomodoro = config
    pomodoro.end = pomodoro.start.addingTimeInterval(115 * 60)
    var setup = FocusSession(title: "Set up card payments", taskId: payments.id, start: at(0, 14), plannedMinutes: 40)
    setup.end = setup.start.addingTimeInterval(40 * 60)
    sessions = [pomodoro, setup]
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.seasons = [self.season]
      d.goals = [self.customers, self.exam, self.gym, self.sleep]
      d.tasks = tasks; d.blocks = blocks; d.sessions = sessions
    }
    env.events = [ExternalEvent(id: "m", calendarId: "work", calendarTitle: "Work", title: "Co-founder sync", start: at(2, 12), end: at(2, 12.75),
                                isAllDay: false, isPrivate: false)]
  }

  private func digest(day: Int) -> ReviewDigest {
    ReviewDigest(env: env, store: store, period: DateInterval(start: at(day, 0), end: at(day + 1, 0)), weekly: false)
  }
  private var weekly: ReviewDigest { ReviewDigest(env: env, store: store, period: week, weekly: true) }
  private func duration(_ hours: Double) -> String { TimeFormat.duration(hours: hours) }

  /// Done this week, by hand. Exam: 1.5 h + 1.5 h + 45 min + the 25 minutes of the pomodoro session after the mock exam,
  /// at its share of work time (100 of 115 minutes).
  private var hoursThisWeek: [UUID: Double] {
    [customers.id: 2 + 40.0 / 60, exam.id: 3.75 + 25.0 / 60 * 100 / 115, gym.id: 2, sleep.id: 0]
  }

  /// "Blocks done 6 of 13" covers the whole week, and the lists under it name each task once.
  func testTheWeeklyReviewCountsEveryBlockAndListsEachTaskOnce() {
    let d = weekly, all = store.blocks(in: week).filter { !$0.isDeleted && !$0.kind.isReservation }
    XCTAssertGreaterThan(d.aheadCount, 0)
    XCTAssertEqual(d.summary.completed.total + d.aheadCount, all.count)
    let habits = Set(store.tasks.filter { $0.habitId != nil }.map(\.id))
    let open = d.slipped.map(\.id) + d.later.compactMap(\.taskId).filter { !habits.contains($0) }
    XCTAssertEqual(open.count, Set(open).count)
  }

  // Items 5 and 6: Goals, goal page, Insights, support areas.
  func testHoursThisWeekPerGoal() throws {
    let rows = InsightPlanComparison(goals: store.goals, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions, weeks: [week], now: now).rows
    for goal in store.goals {
      let expected = try XCTUnwrap(hoursThisWeek[goal.id]), t = env.trajectory(goal)
      XCTAssertEqual(t.doneHours, expected, accuracy: 1e-4, "Goals and goal page: \(goal.title)")
      XCTAssertEqual(rows.first { $0.goalId == goal.id }?.actualHours ?? -1, expected, accuracy: 1e-4, "Insights: \(goal.title)")
      XCTAssertEqual(SupportHours.hours(goal: goal.id, blocks: store.blocks, sessions: store.sessions, tasks: store.tasks, week: week), expected,
                     accuracy: 1e-4, "Support area: \(goal.title)")
    }
  }

  // Item 6: the goals add up to the weekly review and the planned vs done chart.
  func testDoneAndPlannedTotalsForTheWeek() {
    let total = hoursThisWeek.values.reduce(0, +), review = weekly
    XCTAssertEqual(review.doneHours, total, accuracy: 1e-4)
    XCTAssertEqual((0..<7).reduce(0) { $0 + digest(day: $1).doneHours }, total, accuracy: 1e-4, "seven daily reviews")
    let points = InsightCharts.plannedVsDone(InsightCharts.buckets(.week, in: week, calendar: cal), blocks: store.blocks, tasks: store.tasks, sessions: store.sessions)
    XCTAssertEqual(points.reduce(0) { $0 + $1.doneHours }, total, accuracy: 1e-4)
    XCTAssertEqual(points.reduce(0) { $0 + $1.plannedHours }, 13, accuracy: 1e-4)
    XCTAssertEqual(review.plannedHours, 13, accuracy: 1e-4)
    XCTAssertEqual(store.goals.reduce(0) { $0 + env.trajectory($1).plannedHours }, 13, accuracy: 1e-4)
  }

  // The daily review: work still to come today is on its Not done list, once per task, and habits stay out of it.
  func testDailyReviewListsWorkStillToCome() throws {
    let today = Int(floor(now.timeIntervalSince(at(0, 0)) / 86400)), start = now.addingTimeInterval(600)
    let task = TaskItem(title: "Two sittings", estimateMinutes: 20)
    var habit = TaskItem(title: "Stretch", estimateMinutes: 5)
    habit.habitId = UUID()
    let before = digest(day: today).later.count
    store.mutate(undoable: false) { d in
      d.tasks += [task, habit]
      for (t, offset) in [(task, 0.0), (task, 900), (habit, 1800), (task, 86400)] {
        d.blocks.append(Block(title: t.title, taskId: t.id, start: start + offset, end: start + offset + 600))
      }
    }
    let day = digest(day: today)
    XCTAssertEqual(day.later.count, before + 1)
    XCTAssertEqual(day.later.filter { $0.taskId == task.id }.map(\.start), [start])
    XCTAssertEqual(day.nextBooked[task.id], start + 86400)
  }

  // Item 11: weekly and daily review, season recap.
  func testFocusTime() throws {
    let expected = 140.0 / 60  // 100 minutes of rounds without the breaks, and 40 minutes
    XCTAssertEqual(weekly.focusHours, expected, accuracy: 1e-4)
    XCTAssertEqual((0..<7).reduce(0) { $0 + digest(day: $1).focusHours }, expected, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(env.recapStats()).focusedHours, expected, accuracy: 1e-4)
    XCTAssertEqual(TimeCredit.focusHours(store.sessions, in: week), expected, accuracy: 1e-4)
    let cells = InsightCharts.focusHours(sessions: store.sessions, span: week, calendar: cal)
    XCTAssertEqual(cells.reduce(0) { $0 + $1.minutes }, 140, accuracy: 0.01, "Insights, focus by hour")
  }

  // Item 12: daily review, weekly review, completion by weekday, the weekly review's own total.
  func testCompletion() throws {
    XCTAssertEqual(digest(day: 2).completion, 1, "today: the gym is done and the running block doesn’t count yet")
    XCTAssertEqual(try XCTUnwrap(weekly.completion), 5.0 / 6, accuracy: 1e-9)
    let shared = WeeklyReview.completion(store.blocks, in: week, now: now)
    XCTAssertEqual([shared.done, shared.total], [5, 6])
    XCTAssertEqual(shared.detail(soFar: true), "5 of 6 blocks so far")
    XCTAssertEqual(shared.detail(soFar: false), "5 of 6 blocks")
    XCTAssertNil(WeeklyReview.completion([], now: now).detail(soFar: true))
    XCTAssertEqual(weekly.completionDetail, "5 of 6 blocks" + (now < week.end ? " so far" : ""), "the weekly review shows what its percentage counts")
    let days = InsightStats.completionByWeekday(blocks: store.blocks, since: week.start, now: now, calendar: cal)
    XCTAssertEqual(days.reduce(0) { $0 + $1.done }, 5)
    XCTAssertEqual(days.reduce(0) { $0 + $1.total }, 6)
  }

  // Item 13: goal page and season recap.
  func testHoursThisSeasonPerGoal() throws {
    let recap = try XCTUnwrap(env.recapStats())
    for goal in store.goals {
      let earlier = goal.id == customers.id ? 3.0 : goal.id == sleep.id ? 1.25 : 0
      let expected = try XCTUnwrap(hoursThisWeek[goal.id]) + earlier
      let burn = GoalPage.burnUp(goal: goal, season: season, milestones: store.milestones, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions,
                                 today: now, calendar: cal)
      XCTAssertEqual(burn.doneHours, expected, accuracy: 1e-4, "Goal page: \(goal.title)")
      XCTAssertEqual((recap.minutesByGoal[goal.id] ?? 0) / 60, expected, accuracy: 1e-4, "Season recap: \(goal.title)")
      XCTAssertEqual(env.trajectory(goal).totalHours, expected, accuracy: 1e-4, "All time: \(goal.title)")
    }
  }

  // Items 18 and 23: Goals, weekly review, forecast, progress chart, season recap.
  func testProgressPercentages() throws {
    for (goal, percent) in [(sleep!, "65%"), (gym!, "63%")] {
      let t = env.trajectory(goal)
      XCTAssertEqual(Percent.text(t.progressFraction), percent, goal.title)
      let line = try XCTUnwrap(weekly.goals.first { $0.goal.id == goal.id })
      XCTAssertEqual(line.progress.fraction, t.progressFraction)
      let recap = GoalKindRules.recapLine(goal: goal, season: DateInterval(start: season.start, end: season.end), log: [], hours: 1, fraction: t.progressFraction)
      XCTAssertTrue(recap.hasSuffix(percent), recap)
      let forecast = InsightStats.forecast(goal: goal, season: season, milestones: [], today: now, calendar: cal)
      XCTAssertEqual(Percent.text(forecast.actual.last?.fraction ?? 0), percent, "Insights forecast")
      let chart = InsightCharts.progress(goal: goal, season: season, span: DateInterval(start: season.start, end: season.end), milestones: [], tasks: store.tasks,
                                         blocks: store.blocks, sessions: store.sessions, now: now, calendar: cal)
      XCTAssertEqual(Percent.text(chart.last { $0.actual != nil }?.actual ?? 0), percent, "Insights chart")
      XCTAssertEqual(t.gapPoints, Percent.whole(t.progressFraction) - Percent.whole(t.expectedFraction), "the gap is the difference of the two figures shown")
    }
  }

  // Item 23: these screens print every percentage through `Percent`, never with their own rounding.
  func testGoalScreensRoundInOnePlace() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
    for path in ["DoBear/Views/Goals/GoalsView.swift", "DoBear/Views/Goals/GoalDetailView.swift", "DoBear/Views/Goals/GoalAnalyticsCard.swift",
                 "DoBear/Views/Reviews/ReviewsPlaceholders.swift", "DoBear/Views/Season/SeasonRecap.swift", "DoBearPlanner/SeasonCarryOver.swift"] {
      let text = try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
      XCTAssertNil(text.range(of: #"\* ?100\b|%\.0f"#, options: .regularExpression), "\(path) rounds a percentage itself")
    }
  }

  // Items 7, 8 and 10: Today, the menu bar, the daily review and the overdue list.
  func testTodaysLoadAndTheDailyReview() {
    let load = DayLoad(day: env.todayWorkDay, env: env), today = digest(day: 2)
    let hours = store.settings.planner.hours(on: now, calendar: cal).window(on: at(2, 0), calendar: cal)
    XCTAssertEqual(load.done + load.planned, Int((Figures.plannedHours(store.blocks, in: hours) * 60).rounded()), "Today plans the same blocks as the reviews")
    XCTAssertEqual(load.done + load.planned + load.passed + load.free, load.open)
    XCTAssertEqual(load.open, Int(hours.duration / 60) - 45 - env.store.settings.planner.protectedMeals(in: hours, calendar: env.calendar, events: env.events, blocks: env.store.blocks).reduce(0) { $0 + Int($1.1.duration / 60) })
    XCTAssertGreaterThan(load.free, 0)
    var input = env.plannerInput
    input.interval = DateInterval(start: at(2, 0), end: at(3, 0))
    let insights = Analytics.insights(input: input).map(\.text)
    XCTAssertFalse(insights.contains { $0.contains(" over.") }, "no “Wednesday is 1 h 45 min over” with free time left: \(insights)")
    XCTAssertEqual(today.slipped, [], "nothing planned for later today has rolled over")
    XCTAssertEqual(weekly.slipped.map(\.title), ["Plan tomorrow"])
  }

  // Item 4, and overdue: sidebar counts, the lists they open, the Tasks rail and the review.
  func testSidebarCountsMatchTheirLists() {
    let habitTasks = Set(store.tasks.filter { $0.habitId != nil }.map(\.id))
    XCTAssertFalse(habitTasks.isEmpty)
    for list in store.settings.smartListsOrDefault {
      let rows = SearchIndex.taskList(list.query, items: SearchData.items(env), goals: store.goals, now: now, calendar: cal).filter { !$0.done }
      XCTAssertEqual(SearchData.count(list.query, env: env), rows.count, list.name)
      for id in habitTasks { XCTAssertFalse(rows.contains { "\($0.id)".contains(id.uuidString) }, "\(list.name) shows a habit’s task") }
    }
    let overdue = store.tasks.filter { !$0.isDone && $0.habitId == nil && TaskRules.isOverdue($0, workDay: env.todayWorkDay, calendar: cal) }
    XCTAssertEqual(Set(overdue.map(\.title)), ["Plan tomorrow", "File the company return"])
    XCTAssertEqual(SearchData.count("is:overdue", env: env), overdue.count, "sidebar")
    XCTAssertEqual(TaskBuckets.current(env).overdue, Set(overdue.map(\.id)), "Tasks rail")
    let flagged = Analytics.insights(input: env.plannerInput).filter { $0.kind == .overdue }.compactMap(\.recordID)
    XCTAssertEqual(Set(flagged), Set(overdue.map(\.id)), "reviews and Coach")
  }

  // A booking that went by unticked is in Overdue until it is ticked, moved or booked again.
  func testMissedBookingsAreOverdueUntilDealtWith() {
    let lecture = TaskItem(title: "Economics lecture")
    let slot = Block(title: lecture.title, taskId: lecture.id, start: at(2, 12), end: at(2, 13))
    AppClock.override = at(2, 12.5)
    store.mutate(undoable: false) { d in d.tasks.append(lecture); d.blocks.append(slot) }
    func listed(_ yes: Bool, _ label: String) {
      XCTAssertEqual(TaskBuckets.current(env).overdue.contains(lecture.id), yes, label + ": Tasks")
      let rows = SearchIndex.taskList("is:overdue", items: SearchData.items(env), goals: store.goals, now: env.searchNow, calendar: cal, clock: AppClock.now)
      XCTAssertEqual(rows.contains { $0.refId == lecture.id }, yes, label + ": sidebar")
      XCTAssertEqual(SearchData.count("is:overdue", env: env), TaskBuckets.current(env).overdue.count, label + ": counts")
    }
    listed(false, "during it")
    AppClock.override = at(2, 13)
    listed(true, "once it ends")
    XCTAssertEqual(TaskBuckets.current(env).missed[lecture.id]?.id, slot.id)
    let session = FocusSession(title: lecture.title, taskId: lecture.id, start: at(2, 12.9), plannedMinutes: 25)
    store.mutate(undoable: false) { $0.sessions.append(session) }
    listed(false, "still working on it")
    store.mutate(undoable: false) { d in d.sessions.removeAll { $0.id == session.id } }
    let again = Block(title: lecture.title, taskId: lecture.id, start: at(3, 9), end: at(3, 10))
    store.mutate(undoable: false) { $0.blocks.append(again) }
    listed(false, "booked again")
    store.mutate(undoable: false) { d in d.blocks.removeAll { $0.id == again.id } }
    listed(true, "nothing booked")
    Actions.setDone(true, task: store.task(lecture.id)!, store: store)
    listed(false, "ticked")
  }

  // 00:06 with work until 01:00 is still Wednesday's work day on Today, so Wednesday's task isn't overdue anywhere yet.
  func testJustAfterMidnightNothingTurnsOverdueEarly() {
    let wednesday = TaskItem(title: "Send the invoice", dueDate: at(2, 17)), thursday = TaskItem(title: "Call the bank", dueDate: at(3, 9))
    store.mutate(undoable: false) { d in
      d.settings.planner.hours = WorkHours(startMinute: 11 * 60, endMinute: 60)
      d.settings.planner.lateHoursCountForPreviousDay = true
      d.tasks += [wednesday, thursday]
    }
    func check(_ time: Date, late: Bool, _ label: String) {
      AppClock.override = time
      let overdue = Set(store.tasks.filter { !$0.isDone && $0.habitId == nil && TaskRules.isOverdue($0, workDay: env.todayWorkDay, calendar: cal) }.map(\.id))
      let buckets = TaskBuckets.current(env)
      XCTAssertEqual(overdue.contains(wednesday.id), late, label)
      let missed = TaskRules.missed(blocks: store.blocks, sessions: store.sessions, now: time)
      let listed = overdue.union(store.tasks.filter { !$0.isDone && $0.habitId == nil && missed[$0.id] != nil }.map(\.id))
      XCTAssertEqual(buckets.overdue, listed, "\(label): Tasks rail")
      XCTAssertEqual(SearchData.count("is:overdue", env: env), listed.count, "\(label): sidebar")
      XCTAssertEqual(listed.contains(wednesday.id), late, "\(label): not a day early")
      XCTAssertEqual(buckets.today.contains(wednesday.id), !late, "\(label): Today list")
      XCTAssertEqual(buckets.upcoming.contains(thursday.id), !late, "\(label): Upcoming list")
    }
    check(at(2, 23), late: false, "23:00")
    check(at(3, 0.1), late: false, "00:06")
    check(at(3, 11.5), late: true, "11:30")
  }

  // Setup is where notifications are asked for; launch, reminders and nudges only read the answer.
  func testOnlySetupAndTurnOnAskForNotifications() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/DoBear")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
    let asking = try files.filter { $0.pathExtension == "swift" }.filter {
      try String(contentsOf: $0, encoding: .utf8).contains("requestAuthorization(options:")
    }.map(\.lastPathComponent)
    XCTAssertEqual(asking, ["NotificationAccess.swift"])
    XCTAssertEqual(NotificationAccess.state(nil), .notDetermined)
    XCTAssertEqual(NotificationAccess.state(.denied), .denied)
    XCTAssertEqual(NotificationAccess.state(.authorized), .granted)
  }
}

extension FiguresAgreeTests {
  func testJournalCountsFocusAfterAPauseAcrossTwoMidnights() {
    var session = FocusSession(title: "Read", start: at(0, 23), plannedMinutes: 120)
    session.end = at(2, 1)
    session.pausedSeconds = 24 * 3600
    store.mutate { $0.sessions = [session] }
    for day in 0...2 {
      let context = DayContext.make(at(day, 12), env: env)
      XCTAssertEqual(context.focusMinutes, Int((digest(day: day).focusHours * 60).rounded()), "day \(day)")
      XCTAssertEqual(context.sessions.count, day == 0 ? 1 : 0, "show the session note once")
    }
  }
}
