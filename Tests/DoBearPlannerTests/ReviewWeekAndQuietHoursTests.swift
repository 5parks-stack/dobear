import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Audit L7: opened on the first day of a new week, the weekly review still covers last week until it's saved.
final class ReviewWeekTests: XCTestCase {
    private func cal(firstWeekday: Int) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = firstWeekday
        return c
    }

    func testSundayStartReviewsLastWeekOnSunday() {
        let c = cal(firstWeekday: 1)
        let sunday = c.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 10))!   // a Sunday
        var prefs = PlannerPreferences()
        prefs.workDays = [2, 3, 4, 5, 6]
        let date = ReviewSchedule.reviewedWeekDate(now: sunday, prefs: prefs, reflections: [], calendar: c)
        XCTAssertLessThan(date, c.dateInterval(of: .weekOfYear, for: sunday)!.start)
    }

    func testMidWeekReviewsThisWeek() {
        let c = cal(firstWeekday: 2)
        let wednesday = c.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10))!
        let date = ReviewSchedule.reviewedWeekDate(now: wednesday, prefs: PlannerPreferences(), reflections: [], calendar: c)
        XCTAssertEqual(date, wednesday)
    }
}

/// Audit M6: "plan next" skips days off and rest days (a Sun–Thu worker on Thursday plans Sunday).
final class NextWorkingDayTests: XCTestCase {
    func testSkipsWeekendForSunToThuWorker() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        var p = PlannerPreferences(); p.workDays = [1, 2, 3, 4, 5]          // Sun–Thu
        let thursday = c.date(from: DateComponents(year: 2026, month: 12, day: 17))!
        let next = p.nextWorkingDay(after: thursday, calendar: c)
        XCTAssertEqual(next, c.date(from: DateComponents(year: 2026, month: 12, day: 20)))   // Sunday
        p.restDays = [c.date(from: DateComponents(year: 2026, month: 12, day: 20))!]
        XCTAssertEqual(p.nextWorkingDay(after: thursday, calendar: c), c.date(from: DateComponents(year: 2026, month: 12, day: 21)))
    }
}

extension ReviewWeekTests {
    func testLateAndDuplicateReviewsAtNewYear() throws {
        for first in [1, 2, 7] {
            let c = cal(firstWeekday: first)
            let week = try XCTUnwrap(c.dateInterval(of: .weekOfYear, for: c.date(from: DateComponents(year: 2027, month: 1, day: 6))!))
            let now = week.start.addingTimeInterval(36000)
            let prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6])
            func reviewed(_ entries: [Reflection]) -> Date {
                ReviewSchedule.reviewedWeekDate(now: now, prefs: prefs, reflections: entries, calendar: c)
            }
            let late = Reflection(kind: .weekly, date: reviewed([]), now: now)
            XCTAssertLessThan(late.date, week.start)
            let copy = Reflection(kind: .weekly, date: late.date, now: now)
            XCTAssertEqual(reviewed([late, copy]), now)
            var gone = late
            gone.deletedAt = now
            XCTAssertEqual(reviewed([gone]), late.date)
            XCTAssertEqual(reviewed([gone, copy]), now)
            let last = week.end.addingTimeInterval(-3600)
            XCTAssertTrue(ReviewSchedule.weeklyDue(now: last, prefs: prefs, reflections: [late, copy], calendar: c))
        }
    }
}
