import DoBearCore
import XCTest

@testable import DoBearAI

/// `availabilityToday` is what a local model is told about free time; it must match the owner's real work window.
final class CoachAvailabilityAdviceTests: XCTestCase {
  private func calendar(_ zone: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    return c
  }
  private func date(_ cal: Calendar, _ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ m: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: m))!
  }

  /// 2026-03-08 springs forward in New York: 9–18 is still 9 hours of wall clock, ending at 18:00 local.
  func testDaylightSavingDayKeepsWallClockHours() {
    let cal = calendar("America/New_York")
    var prefs = PlannerPreferences(); prefs.workDays = Set(1...7)
    let now = date(cal, 2026, 3, 8, 8)
    let a = ContextGateway.availability(now: now, prefs: prefs, busy: [], cal: cal)
    XCTAssertEqual(a.gaps.first?.start, date(cal, 2026, 3, 8, 9))
    XCTAssertEqual(a.gaps.last?.end, date(cal, 2026, 3, 8, 18))
    XCTAssertEqual(a.freeMinutes, 9 * 60)
  }

  func testFallBackDayKeepsWallClockHours() {
    let cal = calendar("America/New_York")
    var prefs = PlannerPreferences(); prefs.workDays = Set(1...7)
    let now = date(cal, 2026, 11, 1, 10)
    let a = ContextGateway.availability(now: now, prefs: prefs, busy: [], cal: cal)
    XCTAssertEqual(a.gaps.last?.end, date(cal, 2026, 11, 1, 18))
    XCTAssertEqual(a.freeMinutes, 8 * 60)
    XCTAssertTrue(a.inWorkHours)
  }

  /// Overnight window 22:00–02:00: at 01:00 the owner is still inside last night's window.
  func testAfterMidnightInOvernightWindowCountsLastNight() {
    let cal = calendar("UTC")
    var prefs = PlannerPreferences(); prefs.workDays = Set(1...7)
    prefs.hours = WorkHours(startMinute: 22 * 60, endMinute: 2 * 60)
    let now = date(cal, 2026, 12, 2, 1)
    let a = ContextGateway.availability(now: now, prefs: prefs, busy: [], cal: cal)
    XCTAssertTrue(a.inWorkHours)
    XCTAssertEqual(a.gaps, [DateInterval(start: now, end: date(cal, 2026, 12, 2, 2))])
    XCTAssertEqual(a.freeMinutes, 60)
  }

  /// Before tonight's overnight window starts, free time is tonight's window, and the owner isn't in work hours yet.
  func testBeforeOvernightWindowStarts() {
    let cal = calendar("UTC")
    var prefs = PlannerPreferences(); prefs.workDays = Set(1...7)
    prefs.hours = WorkHours(startMinute: 22 * 60, endMinute: 2 * 60)
    let now = date(cal, 2026, 12, 2, 15)
    let a = ContextGateway.availability(now: now, prefs: prefs, busy: [], cal: cal)
    XCTAssertFalse(a.inWorkHours)
    XCTAssertEqual(a.freeMinutes, 4 * 60)
  }

  /// Last night's window doesn't count when last night wasn't a work day.
  func testAfterMidnightFollowsPreviousDaysWorkDay() {
    let cal = calendar("UTC")
    var prefs = PlannerPreferences()
    prefs.hours = WorkHours(startMinute: 22 * 60, endMinute: 2 * 60)
    let now = date(cal, 2026, 12, 2, 1)  // Wednesday 01:00; Tuesday off
    let tuesday = cal.component(.weekday, from: date(cal, 2026, 12, 1, 12))
    prefs.workDays = Set(1...7).subtracting([tuesday])
    let a = ContextGateway.availability(now: now, prefs: prefs, busy: [], cal: cal)
    XCTAssertFalse(a.inWorkHours)
    XCTAssertEqual(a.freeMinutes, 4 * 60)  // tonight's 22:00–02:00 only
  }
}
