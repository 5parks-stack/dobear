import XCTest
import DoBearCore
@testable import DoBearPlanner

final class SupportHoursTests: XCTestCase {
    func testCompletedBlocksPlusFocusOutsideBlocksThisWeekOnly() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!; cal.firstWeekday = 2
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 12))!  // Thursday
        let week = SupportHours.week(containing: now, calendar: cal)
        let goal = UUID(), other = UUID()
        let mon9 = cal.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 9))!
        let done = Block(title: "Gym", goalId: goal, start: mon9, end: mon9 + 3600, completedAt: mon9 + 3600)
        let open = Block(title: "Gym", goalId: goal, start: mon9 + 86_400, end: mon9 + 86_400 + 3600)
        let lastWeek = Block(title: "Gym", goalId: goal, start: mon9 - 7 * 86_400, end: mon9 - 7 * 86_400 + 7200, completedAt: mon9)
        let otherGoal = Block(title: "Other", goalId: other, start: mon9, end: mon9 + 7200, completedAt: mon9)
        // 30 min focus session outside any block, on Tuesday.
        var s = FocusSession(title: "Stretch", goalId: goal, start: mon9 + 86_400 * 1 + 7200, plannedMinutes: 30)
        s.end = s.start + 1800
        // A session inside the completed block doesn't double count.
        var inside = FocusSession(title: "Gym", blockId: done.id, start: mon9, plannedMinutes: 60)
        inside.end = mon9 + 3600
        let h = SupportHours.hours(goal: goal, blocks: [done, open, lastWeek, otherGoal], sessions: [s, inside], week: week)
        XCTAssertEqual(h, 1.5, accuracy: 0.001)
        XCTAssertEqual(SupportHours.label(h), "1 h 30 min this week")
        XCTAssertEqual(SupportHours.label(0), "0 h this week")
    }
}
