import XCTest
@testable import DoBear
@testable import DoBearCore
import DoBearPlanner

/// Work hours that run past midnight: half past midnight is still the evening before, on every screen.
@MainActor final class LateEveningTests: XCTestCase {
  override func tearDown() async throws { AppClock.override = nil; CalendarSelection.shared.clear() }

  private func late(_ body: (AppEnvironment, (Int, Int, Int) -> Date) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("late-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let env = AppEnvironment(store: DataStore(fileURL: url, buildTag: nil)), cal = env.calendar
    env.calendarService = nil; env.remindersService = nil
    env.store.updateSettings { $0.planner.hours = WorkHours(startMinute: 14 * 60, endMinute: 26 * 60); $0.planner.lateHoursCountForPreviousDay = true }
    try body(env) { d, h, m in cal.date(from: DateComponents(year: 2039, month: 3, day: d, hour: h, minute: m))! }
  }

  func testTasksFinishedThisEveningStayInTodayAfterMidnight() throws {
    try late { env, at in
      AppClock.override = at(9, 0, 30)
      XCTAssertTrue(env.isInTodaysWorkDay(at(8, 22, 0)))
      XCTAssertTrue(env.isInTodaysWorkDay(at(9, 0, 10)))
      XCTAssertFalse(env.isInTodaysWorkDay(at(8, 0, 10)), "late the night before")
      AppClock.override = at(9, 15, 0)
      XCTAssertFalse(env.isInTodaysWorkDay(at(9, 0, 10)))
    }
  }

  func testMoveToTomorrowAfterMidnightIsOneDayOn() throws {
    try late { env, at in
      AppClock.override = at(9, 0, 30)
      let evening = Block(title: "Edit", start: at(8, 22, 0), end: at(8, 23, 0))
      let night = Block(title: "Send", start: at(9, 1, 0), end: at(9, 1, 30))
      env.store.mutate { $0.blocks = [evening, night] }
      let prefs = env.store.settings.planner
      XCTAssertEqual([evening, night].map { BlockActions.moved($0, .tomorrow, now: at(9, 0, 30), calendar: env.calendar, planner: prefs) },
                     [at(9, 22, 0), at(10, 1, 0)])
      XCTAssertEqual([evening, night].map { BlockActions.moved($0, .nextWeek, now: at(9, 0, 30), calendar: env.calendar, planner: prefs) },
                     [at(15, 22, 0), at(16, 1, 0)])
      CalendarSelection.shared.set(["b" + evening.id.uuidString, "b" + night.id.uuidString])
      CalendarSelectionActions.moveToTomorrow(env: env)
      XCTAssertEqual(env.store.blocks.map(\.start), [at(9, 22, 0), at(10, 1, 0)])
    }
  }
}

extension LateEveningTests {
  /// Hours of 14:00–02:00. Closing the day at 02:05 reviews the evening just finished, and counts only its own time.
  func testDailyReviewJustAfterLateHoursIsAboutThatEvening() throws {
    try late { env, at in
      let prefs = env.store.settings.planner, cal = env.calendar
      func day(_ now: Date) -> DateInterval {
        prefs.today(at: ReviewSchedule.reviewedDayDate(now: now, prefs: prefs, calendar: cal), calendar: cal)
      }
      XCTAssertEqual(day(at(9, 1, 50)).start, at(8, 2, 0))
      XCTAssertEqual(day(at(9, 2, 5)).start, at(8, 2, 0))
      XCTAssertEqual(day(at(9, 5, 5)).start, at(9, 2, 0))
      var midnight = prefs; midnight.hours = WorkHours(startMinute: 14 * 60, endMinute: 0)
      XCTAssertEqual(ReviewSchedule.reviewedDayDate(now: at(9, 0, 5), prefs: midnight, calendar: cal), at(8, 23, 59))
      var office = prefs; office.hours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
      XCTAssertEqual(ReviewSchedule.reviewedDayDate(now: at(9, 0, 5), prefs: office, calendar: cal), at(9, 0, 5))
      AppClock.override = at(9, 2, 5)
      func done(_ title: String, _ start: Date, _ end: Date) -> Block {
        var b = Block(title: title, start: start, end: end); b.completedAt = end; return b
      }
      env.store.mutate { $0.blocks = [done("Night before", at(8, 0, 0), at(8, 1, 0)), done("Evening", at(8, 20, 0), at(8, 22, 0)),
                                      done("Late", at(9, 0, 30), at(9, 1, 30))] }
      let digest = ReviewDigest(env: env, store: env.store, period: day(at(9, 2, 5)), weekly: false)
      XCTAssertEqual(digest.days.map(\.date), [at(8, 0, 0)])
      XCTAssertEqual(digest.plannedHours, 3, accuracy: 0.01)
      XCTAssertEqual(digest.doneHours, 3, accuracy: 0.01)
    }
  }
}

extension LateEveningTests {
  /// Opened at 22:30 the sheet offers 23:00 to 01:00, and a window may be dragged up to midnight.
  func testProtectedTimeCanEndAtOrAfterMidnight() throws {
    try late { env, at in
      let cal = env.calendar
      func window(_ a: Date, _ b: Date) -> DateInterval { ProtectedTimeSheet.window(day: a, start: a, end: b, calendar: cal) }
      XCTAssertEqual(window(at(8, 23, 0), at(9, 1, 0)), DateInterval(start: at(8, 23, 0), end: at(9, 1, 0)))
      XCTAssertEqual(window(at(8, 22, 0), at(9, 0, 0)), DateInterval(start: at(8, 22, 0), end: at(9, 0, 0)))
      XCTAssertEqual(window(at(8, 9, 0), at(8, 11, 0)), DateInterval(start: at(8, 9, 0), end: at(8, 11, 0)))
    }
  }
}

extension LateEveningTests {
  /// Hours of 14:00–02:00: an "Until" of 01:00 is that night, and midnight ends the evening.
  func testPickedTimesStayInTheirWorkDay() throws {
    try late { env, at in
      let cal = env.calendar
      func pick(_ time: Date, _ start: Date) -> Date { TodayView.clockTime(time, after: start, calendar: cal) }
      XCTAssertEqual(pick(at(8, 1, 0), at(8, 2, 0)), at(9, 1, 0))
      XCTAssertEqual(pick(at(8, 0, 0), at(8, 2, 0)), at(9, 0, 0))
      XCTAssertEqual(pick(at(8, 21, 0), at(8, 2, 0)), at(8, 21, 0))
      XCTAssertEqual(pick(at(8, 0, 0), at(8, 0, 0)), at(9, 0, 0))
      XCTAssertEqual(pick(at(8, 15, 0), at(8, 0, 0)), at(8, 15, 0))
    }
  }
}
