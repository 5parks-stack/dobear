import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Work hours that end after midnight (10:00 → 02:00), both counting modes, plus a 9–17 regression.
final class OvernightHoursTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }
    // March 2026: the 9th is a Monday.
    func d(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }
    func prefs(_ start: Int = 600, _ end: Int = 120, previousDay: Bool? = nil) -> PlannerPreferences {
        .init(workDays: Set(1...7), hours: .init(startMinute: start, endMinute: end), bufferMinutes: 0,
              freezeHorizonMinutes: 0, lateHoursCountForPreviousDay: previousDay)
    }
    func input(_ p: PlannerPreferences, from: Int = 9, to: Int = 11) -> PlanningInput {
        .init(interval: .init(start: d(from), end: d(to)), now: d(from), calendar: cal, preferences: p)
    }

    func testModel() {
        let h = WorkHours(startMinute: 600, endMinute: 120)
        XCTAssertTrue(h.isOvernight)
        XCTAssertEqual(h.effectiveEndMinute, 1560)
        XCTAssertEqual(h.spillMinutes, 120)
        XCTAssertEqual(h.window(on: d(9, 15), calendar: cal), .init(start: d(9, 10), end: d(10, 2)))
        XCTAssertFalse(WorkHours().isOvernight)
        XCTAssertEqual(WorkHours.label(minute: 120, nextDay: true), "2:00 AM (next day)")
    }

    func testFreeTimeSpillsIntoNextDay() {
        let free = FreeTime.intervals(input: input(prefs()))
        XCTAssertEqual(free, [.init(start: d(9, 0), end: d(9, 2)),    // Sunday's window, still open
                              .init(start: d(9, 10), end: d(10, 2)),  // Monday 10:00 → Tuesday 02:00
                              .init(start: d(10, 10), end: d(11, 0))])
    }

    func testFindTimeCrossesMidnight() {
        var i = input(prefs(), from: 9, to: 10)
        i.interval = .init(start: d(9), end: d(10, 12))
        i.blocks = [Block(title: "Busy", start: d(9, 0), end: d(9, 23)), Block(title: "Busy", start: d(10, 2), end: d(10, 12))]
        let task = TaskItem(title: "Late", estimateMinutes: 180)
        let result = FindTime.candidates(for: task, input: i)
        XCTAssertTrue(result.contains { $0.chunks == [.init(start: d(9, 23), end: d(10, 2))] })
    }

    /// Settings › After midnight turned off: late hours belong to the calendar day they fall on.
    /// (The default, on, counts them for the previous day; see the opt-in test below.)
    func testCapacityWithSettingOffCountsLateHoursOnTheirCalendarDay() {
        var i = input(prefs(previousDay: false))
        i.blocks = [Block(title: "Late", start: d(10, 1), end: d(10, 2))]
        let mon = Analytics.capacity(day: d(9), input: i), tue = Analytics.capacity(day: d(10), input: i)
        XCTAssertEqual(mon.freeMinutes, 120 + 840)   // 00–02 (Sunday's spill) + 10–24
        XCTAssertEqual(mon.plannedMinutes, 0)
        XCTAssertEqual(tue.plannedMinutes, 60)
        XCTAssertEqual(tue.freeMinutes, 60 + 840)
        XCTAssertEqual(i.preferences.anchorDay(containing: d(10, 1), calendar: cal), d(10))
    }

    func testCapacityOptInCountsLateHoursForPreviousDay() {
        var i = input(prefs(previousDay: true), from: 8, to: 12)
        i.blocks = [Block(title: "Late", start: d(10, 1), end: d(10, 2))]
        let mon = Analytics.capacity(day: d(9), input: i), tue = Analytics.capacity(day: d(10), input: i)
        XCTAssertEqual(mon.freeMinutes, 960 - 60)    // 10:00 → 02:00 minus the 01:00 block
        XCTAssertEqual(mon.plannedMinutes, 60)
        XCTAssertEqual(tue.plannedMinutes, 0)        // not double counted
        XCTAssertEqual(tue.freeMinutes, 960)
        XCTAssertEqual(i.preferences.anchorDay(containing: d(10, 1), calendar: cal), d(9))
        XCTAssertEqual(i.preferences.workDay(for: d(9), calendar: cal), .init(start: d(9, 2), end: d(10, 2)))
    }

    func testRolloverTodayBoundary() {
        // At 01:00 Tuesday, an unfinished Monday afternoon block is "today" only with the opt-in.
        for (flag, expectMove) in [(false, false), (true, true)] {
            var i = input(prefs(previousDay: flag), from: 9, to: 14)
            i.now = d(10, 1)
            i.blocks = [Block(title: "Work", start: d(9, 15), end: d(9, 16))]
            let ops = Planner.rollover(input: i).changeSet.ops
            XCTAssertEqual(!ops.isEmpty, expectMove, "previousDay=\(flag)")
        }
    }

    func testNineToFiveRegression() {
        for flag in [nil, true] as [Bool?] {
            let p = prefs(540, 1020, previousDay: flag)
            XCTAssertFalse(p.hours.isOvernight)
            XCTAssertEqual(p.workDay(for: d(9, 13), calendar: cal), .init(start: d(9), end: d(10)))
            XCTAssertEqual(FreeTime.intervals(input: input(p)), [.init(start: d(9, 9), end: d(9, 17)), .init(start: d(10, 9), end: d(10, 17))])
            XCTAssertEqual(Analytics.capacity(day: d(9), input: input(p)).freeMinutes, 480)
        }
    }

    func testOldJSONDecodesWithSettingOff() throws {
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PlannerPreferences())) as! [String: Any]
        obj.removeValue(forKey: "lateHoursCountForPreviousDay")
        let p = try JSONDecoder().decode(PlannerPreferences.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertNil(p.lateHoursCountForPreviousDay)
        XCTAssertEqual(p.workDayShiftMinutes, 0)
        XCTAssertEqual(p.hours, WorkHours())
    }

    /// Today's capacity card (`DayLoad`) measures open time on `window(on:)`. Regression: it used
    /// start-of-day arithmetic that clamped the owner's 11:00 → 01:00 hours to a 1h day ("… of 1h 0m free").
    func testOwnerOvernightHoursGiveAFourteenHourCapacityWindow() {
        let w = WorkHours(startMinute: 660, endMinute: 60).window(on: d(9, 15), calendar: cal)
        XCTAssertEqual(w, .init(start: d(9, 11), end: d(10, 1)))
        XCTAssertEqual(Int(w.duration / 60), 14 * 60)
    }
}

extension OvernightHoursTests {
    func testMealAfterMidnightIsProtectedEvenWhenOnlyTheSpillIsBeingPlanned() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        var p = PlannerPreferences(workDays: [5], hours: WorkHours(startMinute: 1200, endMinute: 120),
                                   bufferMinutes: 0, freezeHorizonMinutes: 0)
        p.meals = [try XCTUnwrap(Defaults.meals.first)]
        p.meals![0].minute = 30
        p.meals![0].minutes = 30
        p.avoidsMeals = true
        for start in [at(31, 20), at(32, 0)] {
            let span = DateInterval(start: start, end: at(32, 2))
            let input = PlanningInput(interval: span, now: start, calendar: calendar, preferences: p)
            XCTAssertEqual(p.protectedMeals(in: span, calendar: calendar).map { $0.1 },
                           [DateInterval(start: at(32, 0, 30), end: at(32, 1))])
            XCTAssertEqual(FreeTime.intervals(input: input),
                           [DateInterval(start: start, end: at(32, 0, 30)), DateInterval(start: at(32, 1), end: at(32, 2))])
        }
    }
}
