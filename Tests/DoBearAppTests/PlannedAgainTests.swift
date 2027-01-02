import XCTest
@testable import DoBear
@testable import DoBearCore
import DoBearPlanner

/// Plan, take a block off, plan again: the task often gets the same time back. That block must be a block like any other.
@MainActor final class PlannedAgainTests: XCTestCase {
  private var env: AppEnvironment!, folder: URL!, clock: Date?, prefs: PlannerPreferences!
  private var live: [Block] { env.store.blocks }

  override func setUp() async throws {
    (clock, prefs) = (AppClock.override, AppCalendar.preferences)
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("planned-again-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let now = AppCalendar.current.date(from: DateComponents(year: 2027, month: 1, day: 11, hour: 8))!
    AppClock.override = now
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil; env.sync.notesService = nil
    env.selectedDate = now
    env.store.mutate(undoable: false) { d in
      d.settings.ai.enabled = false
      d.settings.onboardingCompleted = true
      d.settings.planner = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020), bufferMinutes: 0)
      d.settings.planner.answerPlanning()
      d.tasks = [TaskItem(title: "Tax return", estimateMinutes: 60, dueDate: now.addingTimeInterval(2 * 86_400), now: now.addingTimeInterval(-86_400))]
    }
  }
  override func tearDown() async throws {
    env.store.propose(nil); env.store.saveNow(); env = nil
    AppClock.override = clock; AppCalendar.preferences = prefs
    try FileManager.default.removeItem(at: folder)
  }
  private func plan() throws {
    env.planWeek()
    env.accept(try XCTUnwrap(env.store.pendingChangeSet), kept: true)
  }

  func testTheNewBlockMovesAndGoes() throws {
    try plan()
    let first = try XCTUnwrap(live.first)
    BlockActions.delete(first, env: env)
    XCTAssertTrue(live.isEmpty)
    try plan()
    let again = try XCTUnwrap(live.first)
    XCTAssertEqual(again.start, first.start, "the case this is about: the same time again")
    XCTAssertEqual(Set(env.store.data.blocks.map(\.id)).count, env.store.data.blocks.count)
    var later = again
    later.start += 7200; later.end += 7200
    env.apply(.move, before: again, after: later, reason: "Move")
    XCTAssertEqual(live.map(\.start), [later.start])
    BlockActions.delete(try XCTUnwrap(live.first), env: env)
    XCTAssertTrue(live.isEmpty)
    _ = env.store.undo(); _ = env.store.undo()
    XCTAssertEqual(live.map(\.start), [first.start])
    _ = env.store.undo()
    XCTAssertTrue(live.isEmpty)
  }

  func testAPlannerThatAlreadyHasSuchAPairIsPutRight() throws {
    try plan()
    let b = try XCTUnwrap(live.first)
    var gone = b, moved = b
    gone.deletedAt = Date(); moved.start += 7200; moved.end += 7200
    env.store.mutate(undoable: false) { $0.blocks = [gone, b, moved] }
    env.store.saveNow()
    let copy = folder.appendingPathComponent("copy.json")
    try FileManager.default.copyItem(at: env.store.fileURL, to: copy)
    let blocks = DataStore(fileURL: copy, buildTag: nil).data.blocks
    XCTAssertEqual(blocks.map(\.start), [b.start, moved.start])
    XCTAssertEqual(Set(blocks.map(\.id)).count, 2)
    XCTAssertEqual(blocks[0].id, b.id)
  }
}

extension PlannedAgainTests {
  func testRoutineAfterSkippingEditingAndDeleting() throws {
    let store = env.store
    var task = TaskItem(title: "Practise", estimateMinutes: 30, routine: .init(timesPerWeek: 3, minutes: 30))
    store.mutate(undoable: false) { $0.tasks = [task] }
    try plan()
    let first = try XCTUnwrap(live.first)
    XCTAssertEqual(live.count, 3)
    BlockActions.delete(first, env: env)
    XCTAssertEqual(live.count, 2)
    task.title = "Practise scales"
    task.routine = .init(timesPerWeek: 4, minutes: 45)
    TaskFlow.save([task], store: store)
    try plan()
    XCTAssertEqual(live.map(\.minutes).sorted(), [30, 30, 45, 45])
    XCTAssertEqual(Set(live.map { env.calendar.startOfDay(for: $0.start) }).count, 4)
    XCTAssertTrue(live.allSatisfy { $0.taskId == task.id && $0.title == task.title })
    store.delete(task.id, in: \.tasks)
    XCTAssertTrue(live.isEmpty)
    env.planWeek()
    XCTAssertNil(store.pendingChangeSet)
    XCTAssertNil(store.undo())
    XCTAssertEqual(live.count, 4)
    store.saveNow()
    let reopened = DataStore(fileURL: store.fileURL, buildTag: nil)
    XCTAssertEqual(Set(reopened.blocks.map(\.id)), Set(live.map(\.id)))
  }
}

extension PlannedAgainTests {
  func testRestoreSeasonGoalAndHabitWithoutDuplicatingWork() throws {
    let store = env.store, now = AppClock.now
    let season = Season(title: "Spring", start: now, end: now + 864000)
    let goal = Goal(seasonId: season.id, title: "Walk")
    let habit = Habit(title: "Outside", goalId: goal.id, now: now)
    store.mutate { $0.seasons = [season]; $0.goals = [goal]; $0.habits = [habit] }
    env.selectedSeasonID = season.id
    env.syncHabitTasks()
    let work = try XCTUnwrap(store.tasks.first { $0.habitId == habit.id })
    Actions.toggleHabitToday(habit, env: env)
    let ticks = store.habits.first?.completions
    store.mutate { $0.goals[0].archived = true; $0.habits?[0].archived = true }
    store.delete(season.id, in: \.seasons)
    XCTAssertNil(env.displayedSeason)
    XCTAssertTrue(store.goals.isEmpty && store.habits.isEmpty)
    store.restore(season.id, in: \.seasons)
    store.mutate { $0.goals[0].archived = false; $0.habits?[0].archived = false }
    env.syncHabitTasks()
    XCTAssertEqual(env.displayedSeason?.id, season.id)
    XCTAssertEqual(store.goals.first?.seasonId, season.id)
    XCTAssertEqual(store.habits.first?.completions, ticks)
    XCTAssertEqual(store.tasks.filter { $0.habitId == habit.id }.map(\.id), [work.id])
    XCTAssertTrue(try XCTUnwrap(store.task(work.id)).isDone)
  }
}

extension PlannedAgainTests {
  func testUntickingHistoryOfDeletedTaskLeavesNoOpenOrphan() throws {
    let store = env.store
    let task = try XCTUnwrap(store.tasks.first)
    let b = Block(title: task.title, taskId: task.id, start: AppClock.now - 3600, end: AppClock.now)
    store.mutate { $0.blocks = [b] }
    Actions.setDone(true, block: b, env: env)
    store.delete(task.id, in: \.tasks)
    let history = try XCTUnwrap(store.block(b.id))
    XCTAssertNotNil(history.completedAt)
    Actions.setDone(false, block: history, env: env)
    XCTAssertTrue(store.task(task.id)?.isDeleted == true)
    XCTAssertNil(store.block(b.id))
    XCTAssertTrue(store.sessions.isEmpty)
    store.saveNow()
    XCTAssertEqual(try DataStore(fileURL: store.fileURL, buildTag: nil).exportJSON(), try store.exportJSON())
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.block(b.id), history)
  }
}

extension PlannedAgainTests {
  func testUntickingDeletedGoalHistoryPreservesRealFocus() throws {
    let now = Date().addingTimeInterval(-3600)
    AppClock.override = now
    let store = env.store
    let goal = Goal(title: "Past")
    let worked = Block(title: goal.title, goalId: goal.id, start: now - 3600, end: now - 1800, completedAt: now)
    let ticked = Block(title: goal.title, goalId: goal.id, start: now - 1800, end: now, completedAt: now)
    var session = FocusSession(title: goal.title, blockId: worked.id, goalId: goal.id, start: worked.start, plannedMinutes: 10)
    session.end = worked.start + 600
    store.mutate { $0.goals = [goal]; $0.blocks = [worked, ticked]; $0.sessions = [session] }
    store.delete(goal.id, in: \.goals)
    Actions.setDone(false, blocks: [worked, ticked], env: env)
    XCTAssertEqual(store.blocks.map(\.id), [worked.id])
    XCTAssertNil(store.block(worked.id)?.completedAt)
    XCTAssertEqual(store.sessions, [session])
    store.saveNow()
    XCTAssertEqual(try DataStore(fileURL: store.fileURL, buildTag: nil).exportJSON(), try store.exportJSON())
  }
}
