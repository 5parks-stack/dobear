import XCTest
@testable import DoBearCore

/// Audit H7: times follow Settings › Time format (and the Mac's setting under System), with AM/PM in 12-hour.
final class TimeFormatTests: XCTestCase {
    private var saved: Any?
    override func setUp() { saved = UserDefaults.standard.object(forKey: TimeFormat.key) }
    override func tearDown() { UserDefaults.standard.set(saved, forKey: TimeFormat.key) }

    private func at(_ h: Int, _ m: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date())!
    }

    func testTwentyFourHour() {
        UserDefaults.standard.set(TimeFormat.Style.twentyFour.rawValue, forKey: TimeFormat.key)
        XCTAssertEqual(TimeFormat.time(at(14, 5)), "14:05")
        XCTAssertEqual(TimeFormat.range(at(9), at(14, 30)), "09:00–14:30")
        XCTAssertEqual(TimeFormat.hourLabel(0), "00:00")
        XCTAssertEqual(TimeFormat.hourLabel(25), "01:00")
    }

    func testTwelveHourHasMeridiem() {
        UserDefaults.standard.set(TimeFormat.Style.twelve.rawValue, forKey: TimeFormat.key)
        XCTAssertTrue(TimeFormat.time(at(14, 5)).hasPrefix("2:05 "))
        let same = TimeFormat.range(at(14), at(15))
        XCTAssertTrue(same.hasPrefix("2:00–3:00 "), same)
        let cross = TimeFormat.range(at(11, 30), at(12, 30))
        XCTAssertTrue(cross.contains("11:30 ") && cross.contains(" – 12:30 "), cross)
        XCTAssertEqual(TimeFormat.hourLabel(12), "Noon")
        XCTAssertEqual(TimeFormat.compact(at(9), at(10, 30)), "9–10:30")
        XCTAssertEqual(TimeFormat.shortHour(9), "9 AM")
        XCTAssertEqual(TimeFormat.hourRange(9, 11), "9:00–11:00 AM")
        XCTAssertEqual(TimeFormat.hourRange(11, 13), "11:00 AM – 1:00 PM")
    }

    func testDurationsAlwaysCarryTheirUnits() {
        XCTAssertEqual(TimeFormat.duration(minutes: 45), "45 min")
        XCTAssertEqual(TimeFormat.duration(minutes: 60), "1 h")
        XCTAssertEqual(TimeFormat.duration(minutes: 365), "6 h 5 min")
        XCTAssertEqual(TimeFormat.duration(minutes: -10), "0 min", "never a negative amount")
        XCTAssertEqual(TimeFormat.duration(hours: 1.5), "1 h 30 min")
        XCTAssertEqual(TimeFormat.duration(hours: 0.8), "48 min")
        XCTAssertEqual(TimeFormat.duration(hours: 0), "0 h")
    }

    func testProgressPastThePlanSaysHowMuchMore() {
        XCTAssertEqual(TimeFormat.progress(doneHours: 2, plannedHours: 4), "2 h of 4 h")
        XCTAssertEqual(TimeFormat.progress(doneHours: 2, plannedHours: 2), "2 h of 2 h")
        XCTAssertEqual(TimeFormat.progress(doneHours: 2, plannedHours: 1), "2 h done · 1 h more than planned")
    }

    func testDatesAreDayFirstWithoutACommaAndYearOnlyWhenDifferent() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.locale = Locale(identifier: "en_GB")
        func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 9) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: h))! }
        UserDefaults.standard.set(TimeFormat.Style.twentyFour.rawValue, forKey: TimeFormat.key)
        let now = d(2026, 12, 21)
        XCTAssertEqual(TimeFormat.day(d(2026, 12, 21), now: now, calendar: cal), "Today")
        XCTAssertEqual(TimeFormat.day(d(2026, 12, 22), now: now, calendar: cal), "Tomorrow")
        XCTAssertEqual(TimeFormat.day(d(2026, 12, 23), now: now, calendar: cal), "Wed 23 Dec")
        XCTAssertEqual(TimeFormat.date(d(2027, 1, 3), now: now, calendar: cal), "3 Jan 2027")
        XCTAssertEqual(TimeFormat.longDay(d(2026, 12, 23), now: now, calendar: cal), "Wednesday 23 December")
        XCTAssertEqual(TimeFormat.dayAtTime(d(2026, 12, 21, 15), now: now, calendar: cal), "today at 15:00")
        XCTAssertEqual(TimeFormat.dayTime(d(2026, 12, 23, 15), now: now, calendar: cal), "Wed 15:00")
        XCTAssertEqual(TimeFormat.dateRange(d(2026, 12, 14), d(2026, 12, 20), now: now, calendar: cal), "14–20 Dec")
        XCTAssertEqual(TimeFormat.dateRange(d(2026, 12, 28), d(2027, 1, 3), now: now, calendar: cal), "28 Dec – 3 Jan 2027")
    }
}
