import XCTest
@testable import DoBearCore

final class ShiftTests: XCTestCase {
    private func check(_ month: Int, _ day: Int, hours: Int) throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        func date(_ day: Int, _ hour: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
        }
        var p = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 1200, endMinute: 240))
        p.lateHoursCountForPreviousDay = true
        let start = date(day - 1, 20), end = date(day, 4)
        XCTAssertEqual(end.timeIntervalSince(start), Double(hours * 3600))
        XCTAssertEqual(p.hours.window(on: start, calendar: cal).end, end)
        XCTAssertEqual(p.today(at: start, calendar: cal).end, end)
        XCTAssertEqual(p.anchorDay(containing: end - 1, calendar: cal), date(day - 1, 0))
        XCTAssertEqual(p.today(at: end, calendar: cal).start, end)
        XCTAssertEqual(p.hours.todaySpan(containing: end - 1, calendar: cal).end, end)
        XCTAssertEqual(p.hours.workDay(containing: end, calendar: cal), date(day, 0))
        p.lateHoursCountForPreviousDay = false
        XCTAssertEqual(p.today(at: end - 1, calendar: cal).start, date(day, 0))
    }

    func testSpringShift() throws { try check(3, 8, hours: 7) }
    func testAutumnShift() throws { try check(11, 1, hours: 9) }
}

extension ShiftTests {
    func testMidnightClockChangeDoesNotBorrowAnHourFromTomorrow() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Havana"))
        let sunday = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let monday = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: sunday))
        let p = PlannerPreferences()
        XCTAssertEqual(cal.component(.hour, from: cal.startOfDay(for: sunday)), 1)
        XCTAssertEqual(p.today(at: sunday, calendar: cal).end, cal.startOfDay(for: monday))
        XCTAssertEqual(p.today(at: monday, calendar: cal).start, p.today(at: sunday, calendar: cal).end)
        XCTAssertEqual(p.nextWorkingDay(after: sunday, calendar: cal), cal.startOfDay(for: monday))
    }
}
