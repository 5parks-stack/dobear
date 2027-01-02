import XCTest
import DoBearCore
import DoBearPlanner
@testable import DoBear

@MainActor final class CandidateBoundaryTests: XCTestCase {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let cal = AppCalendar.current
  var file: URL { folder.appendingPathComponent("test.json") }
  func day(_ d: Int, _ hour: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2027, month: 1, day: 4 + d, hour: hour))!
  }
  override func setUp() async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    AppClock.override = day(0, 8)
  }
  override func tearDown() async throws {
    AppClock.override = nil
    CalendarSelection.shared.set([])
    try FileManager.default.removeItem(at: folder)
  }
  func open() -> AppEnvironment {
    let e = AppEnvironment(store: DataStore(fileURL: file, buildTag: nil))
    e.calendarService = nil
    e.remindersService = nil
    e.sync.notesService = nil
    return e
  }
  func testSelectionUndo() {
    let e = open()
    let group = (0..<36).map { n in
      Block(title: "Book \(n)", start: day(-1) + Double(n)*1200, end: day(-1) + Double(n+1)*1200)
    }
    var done = Block(title: "Done", start: day(0,9), end: day(0,10))
    done.completedAt = day(0,10)
    let long = Block(title: "Impossible", start: day(1), end: day(3))
    let all = group + [done, long]
    e.store.mutate { $0.blocks = all }
    CalendarSelection.shared.set(Set(all.map { "b" + $0.id.uuidString }))
    CalendarSelectionActions.moveToNextFreeSlot(env: e)
    let moved = e.store.blocks.sorted { $0.start < $1.start }
    XCTAssertEqual(moved.count, all.count)
    XCTAssertTrue(moved.allSatisfy { $0.start >= day(0) })
    XCTAssertTrue(zip(moved, moved.dropFirst()).allSatisfy { $0.end <= $1.start })
    XCTAssertEqual(moved.first { $0.id == done.id }?.start, done.start)
    XCTAssertEqual(moved.first { $0.id == long.id }?.start, long.start)
    e.store.undo()
    XCTAssertEqual(e.store.blocks.map(\.start), all.map(\.start))
    e.store.saveNow()
  }
  func testNoSlots() {
    var input = PlanningInput(interval: DateInterval(start: day(0), end: day(1)), now: day(0), calendar: cal)
    let zero = Block(title: "Zero", start: day(0), end: day(0))
    let big = Block(title: "Long", start: day(0), end: day(2))
    input.blocks = [zero, big]
    XCTAssertTrue(CalendarSelectionMath.nextFreeSlots(for: input.blocks, input: input, searchDays: 1).isEmpty)
  }
  func testCredit() {
    var p = Subtask(title: "Part", isDone: true, estimateMinutes: 90)
    p.completedAt = day(8,11)
    var t = TaskItem(title: "Write", subtasks: [p, Subtask(title: "Other", estimateMinutes: 30)], estimateMinutes: 120)
    func block(_ d: Int, _ h: Int) -> Block {
      var b = Block(title: "Part", taskId: t.id, start: day(d,9), end: day(d,9+h))
      b.subtaskId = p.id
      b.completedAt = p.completedAt
      return b
    }
    var focus = FocusSession(title: "Write", taskId: t.id, start: day(1,9), plannedMinutes: 30)
    focus.end = day(1,9) + 1800
    focus.subtaskId = p.id
    let a = block(-1,1), b = block(0,2)
    func check(_ blocks: [Block], _ expected: [Int: Double]) {
      let index = TimeCredit.Index(blocks: blocks, sessions: [focus])
      let entries = TimeCredit.entries(t, index: index)
      func minutes(_ start: Int, _ end: Int) -> Double {
        entries.reduce(0) { $0 + $1.seconds(in: DateInterval(start: day(start), end: day(end))) } / 60
      }
      for (d, v) in expected { XCTAssertEqual(minutes(d,d+1), v, accuracy: 0.01) }
      XCTAssertEqual(minutes(0,7), (expected[0] ?? 0) + 30)
      XCTAssertEqual(minutes(-7,14)*60, TimeCredit.creditedSeconds(t, index: index))
    }
    check([a,b], [-1:20,0:40,1:30,8:0])
    var deleted = a
    deleted.deletedAt = day(9)
    check([deleted,b], [-1:0,0:60,1:30])
    check([], [8:60,1:30])
    t.subtasks[0].isDone = false
    t.subtasks[0].completedAt = nil
    check([], [8:0,1:30])
  }
  func practice() -> PlanningInput {
    var input = PlanningInput(interval: DateInterval(start: day(0), end: day(7)), now: day(0,8), calendar: cal)
    let g = Goal(title: "Piano")
    input.goals = [g]
    input.tasks = [TaskItem(title: "Practice", goalId: g.id, estimateMinutes: 30, routine: .init(timesPerWeek: 5, minutes: 30))]
    return input
  }
  func testPracticeChanges() {
    var input = practice()
    let id = input.tasks[0].id
    XCTAssertFalse(WorkPick.excluded(input).contains(id))
    input.goals[0].endDate = day(0)
    XCTAssertFalse(WorkPick.excluded(input).contains(id))
    input.goals[0].endDate = day(-1)
    XCTAssertTrue(WorkPick.excluded(input).contains(id))
    input.tasks[0].goalId = nil
    XCTAssertFalse(WorkPick.excluded(input).contains(id))
    input.tasks[0].goalId = input.goals[0].id
    input.goals[0].endDate = nil
    input.seasons = [Season(title: "Past", start: day(-12), end: day(0))]
    input.goals[0].seasonId = input.seasons[0].id
    XCTAssertTrue(WorkPick.excluded(input).contains(id))
    input.seasons[0].end = day(10)
    XCTAssertFalse(WorkPick.excluded(input).contains(id))
  }
  func testPracticeEndsToday() {
    var input = practice()
    input.goals[0].endDate = day(0)
    let plan = Planner.planPicked(input: input)
    let work = plan.changeSet.ops.compactMap(\.after)
    XCTAssertEqual(work.count, 1)
    XCTAssertEqual(plan.infeasible, [], "sessions past the end are not reported as work that did not fit")
    XCTAssertEqual(work.filter { $0.start >= day(1) }.count, 0)
  }
  func testFutureWeekAfterSeason() {
    var input = practice()
    input.interval = DateInterval(start: day(7), end: day(14))
    input.seasons = [Season(title: "Term", start: day(-7), end: day(6))]
    input.goals[0].seasonId = input.seasons[0].id
    XCTAssertTrue(Planner.planPicked(input: input).changeSet.ops.compactMap(\.after).isEmpty)
  }
}

private final class CandidateLists: RemindersService, @unchecked Sendable {
  var state = AccessState.granted
  func remindersAccess() -> AccessState { state }
  func requestRemindersAccess() async -> Bool { state == .granted }
  func lists() -> [CalendarInfo] {
    state == .granted ? ["home", "work"].map { CalendarInfo(id: $0, title: $0, sourceTitle: "", colorHex: "#FFFFFF", isWritable: true) } : []
  }
  func sync(tasks: [TaskItem], listId: String?) async throws -> [TaskItem] { tasks }
  func sync(tasks: [TaskItem], listId: String?, review: SyncDeletionReview) async throws -> (tasks: [TaskItem], review: SyncDeletionReview) { (tasks,review) }
}

extension CandidateBoundaryTests {
  func testRestore() async {
    let e = open()
    let lists = CandidateLists()
    e.remindersService = lists
    e.store.updateSettings { $0.onboardingCompleted = true; $0.syncReminders = true; $0.remindersListId = "work" }
    await e.syncReminders()
    XCTAssertEqual(e.lists.count, 2)
    lists.state = .denied
    e.sync.refreshAccess()
    XCTAssertTrue(e.lists.isEmpty)
    XCTAssertEqual(e.store.settings.remindersListId, "work")
    lists.state = .granted
    e.sync.refreshAccess()
    await e.syncReminders()
    XCTAssertEqual(e.lists.count, 2)
    XCTAssertEqual(e.store.settings.remindersListId, "work")
    e.store.saveNow()
  }
  func testRegrantWhileSettingsOpen() async {
    let e = open()
    let lists = CandidateLists()
    e.remindersService = lists
    e.store.updateSettings { $0.onboardingCompleted = true; $0.syncReminders = true; $0.remindersListId = "work" }
    await e.syncReminders()
    for state in [AccessState.denied, .granted] {
      lists.state = state
      e.sync.refreshAccess()
    }
    XCTAssertTrue(e.lists.contains { $0.id == e.store.settings.remindersListId })
    e.store.saveNow()
  }
  func testRepair() throws {
    let e = open()
    let g = Goal(title: "Live"), h = Habit(title: "Live")
    var dg = g, dh = h, g2 = g, h2 = h
    dg.deletedAt = day(-1)
    dh.deletedAt = day(-1)
    g2.title = "Second"
    h2.title = "Second"
    var task = TaskItem(title: "Linked", goalId: g.id)
    task.habitId = h.id
    let b = Block(title: task.title, taskId: task.id, goalId: g.id, start: day(1,9), end: day(1,10))
    e.store.mutate { d in
      d.goals = [dg,g,g2,dg]
      d.habits = [h,dh,dh,h2]
      d.tasks = [task]
      d.blocks = [b]
    }
    e.store.saveNow()
    let s = open().store
    XCTAssertEqual(Set(s.goals.map(\.id)).count, 2)
    XCTAssertEqual(Set(s.habits.map(\.id)).count, 2)
    XCTAssertEqual(s.data.goals.count, 2)
    XCTAssertEqual(s.data.habits?.count, 2)
    XCTAssertEqual(s.goals.first { $0.id == s.blocks.first?.goalId }?.title, "Live")
    XCTAssertEqual(s.habits.first { $0.id == s.tasks.first?.habitId }?.title, "Live")
    s.saveNow()
    let bytes = try Data(contentsOf: file)
    let clean = open().store
    clean.saveNow()
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
  func testSetupClock() throws {
    let e = open()
    let f = OnboardingFlow()
    f.attach(e)
    f.journey.start = day(0)
    f.journey.weeks = 2
    f.journey.goals = [DraftGoal(title: "Read", weeklyHours: 20)]
    f.commitSeason()
    f.setUpLater()
    e.store.saveNow()
    let original = f.journey.seasonID
    for d in [13,14] {
      AppClock.override = day(d,10)
      let next = open()
      let resumed = OnboardingFlow()
      resumed.attach(next)
      if d == 13 {
        XCTAssertEqual(resumed.journey.seasonID, original)
        XCTAssertEqual(resumed.firstWeek.end, day(14))
        resumed.planFirstWeek()
        XCTAssertTrue(resumed.keepPlan())
        XCTAssertTrue(next.store.blocks.allSatisfy { $0.end <= day(14) })
      } else {
        XCTAssertNotEqual(resumed.journey.seasonID, original)
        XCTAssertGreaterThan(resumed.journey.end, day(14))
      }
      next.store.saveNow()
    }
  }
  func testHabitMatrix() throws {
    for schedule in [HabitScheduleKind.daily, .weekdays, .timesPerWeek] {
      var h = Habit(title: "Read", schedule: schedule, weekdays: [2,4], target: .count, targetValue: 4, reminderMinute: 600)
      h.completions[day(0)] = 2
      let half = try XCTUnwrap(HabitReminders.Wanted(h))
      XCTAssertNil(half.quietDay)
      XCTAssertEqual(half.usual.count, schedule == .weekdays ? 2 : 1)
      h.completions[day(0)] = 4
      let done = try XCTUnwrap(HabitReminders.Wanted(h))
      XCTAssertEqual(done.times.filter { !$0.repeats }.count, 2)
      XCTAssertFalse(done.times.contains { $0.at.weekday == 2 })
      XCTAssertEqual(Set(done.times.map(\.key)).count, done.times.count)
      h.skips.insert(day(1))
      XCTAssertEqual(HabitReminders.Wanted(h, now: day(1,1))?.quietDay, day(1))
      XCTAssertNil(HabitReminders.Wanted(h, now: day(2,1))?.quietDay)
    }
    let many = (0..<51).compactMap { HabitReminders.Wanted(Habit(title: "H\($0)", completions: [day(0):1], reminderMinute: 700)) }
    XCTAssertEqual(many.flatMap(\.times).count, 408)
    XCTAssertEqual(many.flatMap(\.usual).count, 51)
  }
}
