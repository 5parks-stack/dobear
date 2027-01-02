import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Repeating protected time as a rule (audit M7): it never runs out, keeps its clock time across a clock change,
/// "All repeats" moves upcoming windows only, and hand changes and removals stick.
final class ProtectedRuleTests: XCTestCase {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; c.firstWeekday = 2; return c }
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    /// Tue + Thu 09:00–11:00 from Monday 5 Oct 2026.
    func setup(now: Date) -> (AppData, ProtectedRule) {
        var d = AppData()
        let r = ProtectedRule(weekdays: [3, 5], startMinute: 540, endMinute: 660, startDay: at(2026, 10, 5), now: now)
        d.protectedRules = [r]
        return (d, r)
    }
    func live(_ d: AppData) -> [Block] { d.blocks.filter { $0.kind == .protected && !$0.isDeleted }.sorted { $0.start < $1.start } }

    func testFillsTheHorizonAndRollsForward() {
        let now = at(2026, 10, 5, 8)
        var (d, _) = setup(now: now)
        XCTAssertTrue(ProtectedWindows.sync(&d, now: now, calendar: cal))
        XCTAssertEqual(live(d).count, ProtectedWindows.horizonWeeks * 2)
        XCTAssertFalse(ProtectedWindows.sync(&d, now: now, calendar: cal), "second run changes nothing")
        // Ten weeks later the windows still reach eight weeks ahead.
        let later = at(2026, 12, 14, 8)
        ProtectedWindows.sync(&d, now: later, calendar: cal)
        let ahead = live(d).filter { $0.start > later }
        XCTAssertEqual(ahead.count, ProtectedWindows.horizonWeeks * 2)
    }

    func testClockTimeSurvivesTheClockChange() {
        let now = at(2026, 10, 5, 8)
        var (d, _) = setup(now: now)
        ProtectedWindows.sync(&d, now: now, calendar: cal)
        // UK clocks go back on 25 Oct: windows before and after both start at 09:00 local time.
        for b in live(d) { XCTAssertEqual(cal.component(.hour, from: b.start), 9); XCTAssertEqual(cal.component(.hour, from: b.end), 11) }
    }

    func testEditAllMovesUpcomingOnlyAndSkipsHandMoves() {
        let now = at(2026, 10, 5, 8)
        var (d, r) = setup(now: now)
        ProtectedWindows.sync(&d, now: now, calendar: cal)
        // The user drags the 8 Oct window to 14:00 by hand.
        let i = d.blocks.firstIndex { cal.isDate($0.start, inSameDayAs: at(2026, 10, 8)) }!
        d.blocks[i].start = at(2026, 10, 8, 14); d.blocks[i].end = at(2026, 10, 8, 16); d.blocks[i].updatedAt = now.addingTimeInterval(60)
        // A week on, before any change: the hand move stays and no copy appears on the 8th.
        let edit = at(2026, 10, 13, 12)
        ProtectedWindows.sync(&d, now: edit, calendar: cal)
        XCTAssertEqual(live(d).filter { cal.isDate($0.start, inSameDayAs: at(2026, 10, 8)) }.count, 1)
        // "All repeats" → 10:00–12:00 on Mondays only.
        r.weekdays = [2]; r.startMinute = 600; r.endMinute = 720; r.updatedAt = edit
        d.protectedRules = [r]
        ProtectedWindows.sync(&d, now: edit, calendar: cal)
        let upcoming = live(d).filter { $0.start > edit }
        XCTAssertFalse(upcoming.isEmpty)
        for b in upcoming { XCTAssertEqual(cal.component(.weekday, from: b.start), 2); XCTAssertEqual(cal.component(.hour, from: b.start), 10) }
        // Past windows are kept as they were.
        XCTAssertTrue(live(d).contains { cal.isDate($0.start, inSameDayAs: at(2026, 10, 6)) && cal.component(.hour, from: $0.start) == 9 })
    }

    func testThisOneAndRemovalsStick() {
        let now = at(2026, 10, 5, 8)
        var (d, r) = setup(now: now)
        ProtectedWindows.sync(&d, now: now, calendar: cal)
        let tue = d.blocks.first { cal.isDate($0.start, inSameDayAs: at(2026, 10, 13)) }!
        ProtectedWindows.detach(tue.id, in: &d, now: now, calendar: cal)
        let thu = d.blocks.firstIndex { cal.isDate($0.start, inSameDayAs: at(2026, 10, 15)) }!
        d.blocks[thu].deletedAt = now
        // A later "All repeats" edit leaves the detached one alone and does not bring the deleted one back.
        r = d.protectedRules![0]; r.startMinute = 480; r.endMinute = 600; r.updatedAt = now.addingTimeInterval(120)
        d.protectedRules = [r]
        ProtectedWindows.sync(&d, now: now.addingTimeInterval(120), calendar: cal)
        XCTAssertEqual(cal.component(.hour, from: d.blocks.first { $0.id == tue.id }!.start), 9)
        XCTAssertTrue(live(d).filter { cal.isDate($0.start, inSameDayAs: at(2026, 10, 15)) }.isEmpty)
    }

    func testRemovingTheRuleClearsUpcomingKeepsPast() {
        let now = at(2026, 10, 5, 8)
        var (d, r) = setup(now: now)
        ProtectedWindows.sync(&d, now: now, calendar: cal)
        let later = at(2026, 10, 20, 12)
        r.deletedAt = later; r.updatedAt = later
        d.protectedRules = [r]
        ProtectedWindows.sync(&d, now: later, calendar: cal)
        XCTAssertTrue(live(d).allSatisfy { $0.start < later })
        XCTAssertFalse(live(d).isEmpty, "past windows stay as a record")
    }

    func testOldWeeklySetsBecomeRules() {
        let now = at(2026, 10, 5, 8)
        var first = Block(title: "Protected", kind: .protected, start: at(2026, 10, 6, 9), end: at(2026, 10, 6, 11))
        first.protectedGoalId = UUID()
        var d = AppData()
        d.blocks = ProtectedWindows.weekly(from: first, weekdays: [3], weeks: 8, calendar: cal)
        // Nine weeks on, the old fixed set would have run out.
        let later = at(2026, 12, 7, 8)
        ProtectedWindows.sync(&d, now: later, calendar: cal)
        XCTAssertEqual(d.protectedRules?.count, 1)
        XCTAssertEqual(d.protectedRules?.first?.protectedGoalId, first.protectedGoalId)
        XCTAssertEqual(live(d).filter { $0.start > later }.count, ProtectedWindows.horizonWeeks)
    }
}
