import XCTest
import DoBearCore
@testable import DoBearPlanner

/// A hold is busy time: the planner plans around it and never moves it; ticking can't complete it.
final class HoldPlanningTests: XCTestCase {
    func testPlannerWorksAroundAndNeverMovesAHold() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let day = c.date(from: DateComponents(year: 2026, month: 12, day: 21))!   // Monday
        let now = day.addingTimeInterval(8 * 3600)
        let hold = HoldRules.make(DateInterval(start: day.addingTimeInterval(9 * 3600), end: day.addingTimeInterval(12 * 3600)), now: now)
        let task = TaskItem(title: "Report", estimateMinutes: 60)
        var p = PlannerPreferences(); p.bufferMinutes = 0
        let input = PlanningInput(interval: DateInterval(start: day, end: day.addingTimeInterval(86_400)), now: now,
                                  calendar: c, preferences: p, tasks: [task], blocks: [hold])
        let plan = Planner.planWeek(input: input).changeSet
        XCTAssertFalse(plan.ops.contains { $0.before?.id == hold.id }, "the hold stays put")
        for b in plan.ops.compactMap(\.after) {
            XCTAssertTrue(b.end <= hold.start || b.start >= hold.end, "nothing booked over a hold")
        }
        var d = AppData(); d.blocks = [hold]
        CompletionFlow.setBlockDone(hold.id, done: true, in: &d, now: now)
        XCTAssertNil(d.blocks[0].completedAt, "a hold can't be ticked done")
    }
}
