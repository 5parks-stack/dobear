import XCTest
@testable import DoBearCore

/// Tentative holds: busy, never moved, a copyable question in the user's own format, one reminder.
final class HoldRulesTests: XCTestCase {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }
    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }

    func testMakeIsAPinnedHold() {
        let b = HoldRules.make(DateInterval(start: at(23, 14), end: at(23, 15, 30)), note: "  Call with Robin ")
        XCTAssertEqual(b.kind, .hold)
        XCTAssertTrue(b.isPinned, "replanning never moves a hold")
        XCTAssertEqual(b.title, "Hold: Call with Robin")
        XCTAssertEqual(HoldRules.eventTitle(b), "Call with Robin")
        XCTAssertEqual(HoldRules.title(note: " "), "Hold")
        XCTAssertTrue(b.kind.isReservation)
    }

    func testMessageUsesTimeFormatAndZone() {
        let key = TimeFormat.key
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(TimeFormat.Style.twelve.rawValue, forKey: key)
        let m = HoldRules.message(start: at(23, 14), end: at(23, 15, 30), calendar: cal, locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(m.hasPrefix("Does Wednesday 23 December from 2:00"), m)
        XCTAssertTrue(m.contains("3:30 PM"), m)
        XCTAssertTrue(m.hasSuffix("GMT work for you?"), m)
        UserDefaults.standard.set(TimeFormat.Style.twentyFour.rawValue, forKey: key)
        let m24 = HoldRules.message(start: at(23, 14), end: at(23, 15, 30), calendar: cal, locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(m24.contains("14:00 to 15:30"), m24)
    }

    func testReminderOnceADayLaterOrTwoHoursBefore() {
        var far = HoldRules.make(DateInterval(start: at(28, 10), end: at(28, 11)), now: at(20, 9))
        XCTAssertFalse(HoldRules.reminderDue(far, now: at(20, 20)))
        XCTAssertTrue(HoldRules.reminderDue(far, now: at(21, 9)), "a day after it was made")
        far.holdRemindedAt = at(21, 9)
        XCTAssertFalse(HoldRules.reminderDue(far, now: at(22, 9)), "only once")
        let soon = HoldRules.make(DateInterval(start: at(20, 18), end: at(20, 19)), now: at(20, 9))
        XCTAssertFalse(HoldRules.reminderDue(soon, now: at(20, 15)))
        XCTAssertTrue(HoldRules.reminderDue(soon, now: at(20, 16)), "two hours before it starts")
        XCTAssertFalse(HoldRules.reminderDue(soon, now: at(20, 18, 30)), "not once it has started")
        let rightAway = HoldRules.make(DateInterval(start: at(20, 10), end: at(20, 11)), now: at(20, 9, 30))
        XCTAssertFalse(HoldRules.reminderDue(rightAway, now: at(20, 9, 50)), "never in the first hour")
    }

    /// A confirmed hold becomes an ordinary event in the DoBear calendar, with DoBear's other work.
    func testConfirmedEventGoesToTheDoBearCalendar() {
        let dobear = CalendarInfo(id: "ot", title: "DoBear", sourceTitle: "iCloud", colorHex: "#888888", isWritable: true)
        let work = CalendarInfo(id: "w", title: "Work", sourceTitle: "iCloud", colorHex: "#0000FF", isWritable: true)
        XCTAssertEqual(HoldRules.eventCalendarId([work, dobear], doBearId: "ot"), "ot")
        XCTAssertEqual(HoldRules.eventCalendarId([work, dobear], doBearId: nil), "ot", "found by name")
    }
}
