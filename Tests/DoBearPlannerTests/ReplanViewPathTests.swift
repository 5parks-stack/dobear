import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Regression for "Replan doesn't do the job" (26 Nov 2026, Asia/Kolkata, hours 11:00–01:00):
/// on Week / 3-day / Month views Replan called planWeek, which only adds blocks for unscheduled tasks and never
/// moves a missed block, so today's unticked 16:00 / 16:30 / 18:30 blocks stayed put.
final class ReplanViewPathTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; c.firstWeekday = 2; return c }()
    func ist(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }
    func sampleInput() -> (day: PlanningInput, week: PlanningInput, missed: [Block], kept: Block) {
        var prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 660, endMinute: 60))
        prefs.bufferMinutes = 10; prefs.freezeHorizonMinutes = 30; prefs.minChunkMinutes = 25
        let now = ist(26, 20, 15)
        func item(_ title: String, _ a: Date, _ b: Date) -> (TaskItem, Block) {
            let t = TaskItem(title: title, estimateMinutes: Int(b.timeIntervalSince(a) / 60))
            return (t, Block(title: title, taskId: t.id, kind: .task, start: a, end: b))
        }
        let li = item("Newsletter Post", ist(26, 16), ist(26, 16, 5))
        let ps = item("Music", ist(26, 16, 30), ist(26, 17, 30))
        let qm = item("Garden", ist(26, 18, 30), ist(26, 20))
        let wo = item("Workout", ist(26, 21), ist(26, 22))
        let unplanned = TaskItem(title: "Unplanned", estimateMinutes: 60)
        let tasks = [li.0, ps.0, qm.0, wo.0, unplanned], blocks = [li.1, ps.1, qm.1, wo.1]
        let workDay = prefs.workDay(for: prefs.anchorDay(containing: now, calendar: cal), calendar: cal)
        let day = PlanningInput(interval: workDay, now: now, calendar: cal, preferences: prefs, tasks: tasks, blocks: blocks)
        var week = day; week.interval = cal.dateInterval(of: .weekOfYear, for: now)!
        return (day, week, [li.1, ps.1, qm.1], wo.1)
    }

    func testPlanWeekAloneNeverMovedMissedBlocks() {
        let (_, week, missed, _) = sampleInput()
        let ops = Planner.planWeek(input: week).changeSet.ops
        XCTAssertFalse(ops.contains { op in missed.contains { $0.id == op.before?.id } }, "the old week-view Replan path")
    }

    func testReplanMovesEveryMissedBlockToEarliestSlotWithExactDuration() {
        let (day, week, missed, kept) = sampleInput()
        for result in [Planner.replanDay(input: day), Planner.replanWeek(day: day, week: week)] {
            let moves = result.changeSet.ops.filter { $0.kind == .move }
            XCTAssertEqual(Set(moves.compactMap { $0.before?.id }), Set(missed.map(\.id)))
            XCTAssertFalse(moves.contains { $0.before?.id == kept.id })
            for op in moves {
                XCTAssertEqual(op.after!.duration, op.before!.duration)
                XCTAssertGreaterThanOrEqual(op.after!.start, day.now)
            }
            // The 5-minute block fits before the 21:00 workout (after the freeze horizon); the rest go after it.
            XCTAssertEqual(moves.first { $0.before?.id == missed[0].id }?.after?.start, ist(26, 20, 45))
        }
        XCTAssertTrue(Planner.replanWeek(day: day, week: week).changeSet.ops.contains { $0.kind == .add }, "still plans the week")
    }
}
