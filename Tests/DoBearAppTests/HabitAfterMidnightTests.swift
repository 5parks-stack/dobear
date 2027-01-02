import XCTest
@testable import DoBear
@testable import DoBearCore
@testable import DoBearPlanner

/// With hours that run past midnight and "late hours count for the day before", habits follow the same day as Today.
@MainActor final class HabitAfterMidnightTests: XCTestCase {
  override func tearDown() async throws { AppClock.override = nil }

  func testATickAfterMidnightCountsForTheWorkDay() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("habit-late-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let env = AppEnvironment(store: DataStore(fileURL: url, buildTag: nil)), cal = env.calendar
    env.calendarService = nil; env.remindersService = nil
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))! }
    env.store.updateSettings { $0.planner.hours = WorkHours(startMinute: 14 * 60, endMinute: 26 * 60); $0.planner.lateHoursCountForPreviousDay = true }
    AppClock.override = at(2039, 12, 31, 20)
    let habit = Habit(title: "Read", now: at(2039, 12, 1, 9))
    env.store.upsertHabit(habit)
    env.syncHabitTasks()
    AppClock.override = at(2040, 1, 1, 0, 30)
    XCTAssertEqual(env.todayWorkDay, at(2039, 12, 31, 0))
    env.syncHabitTasks()
    XCTAssertEqual(env.store.tasks.filter { $0.habitId == habit.id }.count, 1, "the new day's task waits for the new day")
    env.toggleHabitToday(env.store.habits[0])
    XCTAssertEqual(env.store.habits[0].completions, [at(2039, 12, 31, 0): 1])
    XCTAssertTrue(env.store.tasks.first { $0.habitId == habit.id }!.isDone)
    XCTAssertTrue(env.habitSummary(env.store.habits[0]).doneToday)
    AppClock.override = at(2040, 1, 1, 15)
    env.syncHabitTasks()
    XCTAssertFalse(env.habitSummary(env.store.habits[0]).doneToday)
    XCTAssertEqual(env.habitSummary(env.store.habits[0]).current, 1, "last night still counts")
    XCTAssertEqual(env.store.tasks.filter { $0.habitId == habit.id && !$0.isDone }.count, 1)
  }
}

extension HabitAfterMidnightTests {
  func testOldHabitButtonsKeepNewerDaysAndRespectDeletion() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("habit-buttons-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let env = AppEnvironment(store: DataStore(fileURL: url, buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    let store = env.store, button = Habit(title: "Read")
    let start = env.calendar.date(from: DateComponents(year: 2040, month: 5, day: 1, hour: 12))!
    store.upsertHabit(button)
    var seed: UInt64 = 142
    var ticks = Set<Date>(), rests = Set<Date>()
    for i in 0..<24 {
      AppClock.override = env.calendar.date(byAdding: .day, value: i, to: start)
      seed = seed &* 6364136223846793005 &+ 1
      if seed >> 63 == 0 {
        env.toggleHabitToday(button)
        ticks.insert(env.todayWorkDay)
      } else {
        env.restHabitToday(button)
        rests.insert(env.todayWorkDay)
      }
      let after = store.habits
      store.undo()
      store.redo()
      XCTAssertEqual(store.habits, after)
    }
    let saved = try XCTUnwrap(store.habits.first)
    XCTAssertEqual(Set(saved.completions.keys), ticks)
    XCTAssertEqual(saved.skips, rests)
    store.mutate { $0.habits?[0].deletedAt = AppClock.now }
    env.toggleHabitToday(button)
    env.restHabitToday(button)
    XCTAssertTrue(store.habits.isEmpty)
    store.flushPendingSaves()
  }
}
