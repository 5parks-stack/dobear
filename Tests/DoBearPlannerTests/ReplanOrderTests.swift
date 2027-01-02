import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Steps booked in order ("Do after") stay in order when some are missed.
final class ReplanOrderTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ day: Int, _ hour: Int) -> Date { monday.addingTimeInterval(Double(day * 24 + hour) * 3600) }

    /// Four one-hour steps, each after the one before, booked at the given times (nil = not booked).
    func replan(_ starts: [Date?], now: Date, events: [ExternalEvent] = []) -> (blocks: [Date?], ops: [ChangeOp]) {
        var tasks = [TaskItem]()
        for i in starts.indices {
            var t = TaskItem(title: "Part \(i + 1)", estimateMinutes: 60)
            t.dependsOn = tasks.last.map { [$0.id] }
            tasks.append(t)
        }
        let blocks = zip(tasks, starts).compactMap { t, s in s.map { Block(title: t.title, taskId: t.id, start: $0, end: $0.addingTimeInterval(3600)) } }
        let prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020),
                                       bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
        let day = prefs.workDay(for: cal.startOfDay(for: now), calendar: cal)
        let ops = Planner.replanDay(input: PlanningInput(interval: day, now: now, calendar: cal, preferences: prefs, tasks: tasks, blocks: blocks, events: events)).changeSet.ops
        let final = tasks.map { t -> Date? in
            if let op = ops.last(where: { ($0.after ?? $0.before)?.taskId == t.id }) { return op.after?.start }
            return blocks.first { $0.taskId == t.id }?.start
        }
        return (final, ops)
    }

    func testMissedPartsMoveInOrder() {
        let r = replan([at(0, 9), at(0, 11), at(2, 9)], now: at(1, 10))
        XCTAssertEqual(r.blocks, [at(1, 10), at(1, 11), at(2, 9)])
    }

    func testALaterPartMovesWhenAnEarlierOneOvertakesIt() {
        let r = replan([at(0, 9), at(1, 10), at(1, 11), at(2, 9)], now: at(1, 10))
        let starts = r.blocks.compactMap { $0 }
        XCTAssertEqual(starts.count, 4)
        XCTAssertEqual(starts, starts.sorted())
        XCTAssertEqual(Set(starts).count, 4, "no overlaps")
        XCTAssertEqual(starts[3], at(2, 9), "a part that still follows stays put")
    }

    /// Part 3 is placed first, then part 1 pushes part 2 past it: part 3 has to move again.
    func testAPartAlreadyPlacedMovesAgainWhenTheStepBeforeItIsPushed() {
        let r = replan([at(0, 12), at(1, 10), at(0, 9)], now: at(1, 10))
        let starts = r.blocks.compactMap { $0 }
        XCTAssertEqual(starts.count, 3)
        XCTAssertEqual(starts, starts.sorted())
        XCTAssertEqual(Set(starts).count, 3, "no overlaps")
        XCTAssertEqual(r.ops.count, 3, "one change per block")
    }

    func testAPartWhoseEarlierPartIsNotBookedGoesBackToUnsorted() {
        let r = replan([nil, at(0, 11)], now: at(1, 10))
        XCTAssertFalse(r.ops.contains { $0.kind == .move })
    }

    /// The Top Thing comes after work due today and before everything else.
    func testTopThingComesRightAfterWorkDueToday() {
        var today = TaskItem(title: "Due today", estimateMinutes: 60); today.dueDate = at(1, 17)
        var tomorrow = TaskItem(title: "Due tomorrow", estimateMinutes: 60); tomorrow.dueDate = at(2, 17)
        var top = TaskItem(title: "Top", estimateMinutes: 60); top.dueDate = at(0, 17); top.topThingDay = at(1, 0)
        let tasks = [tomorrow, top, today]
        let blocks = tasks.enumerated().map { i, t in Block(title: t.title, taskId: t.id, start: at(1, 9 + i), end: at(1, 10 + i)) }
        let prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020),
                                       bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
        let ops = Planner.replanDay(input: PlanningInput(interval: prefs.workDay(for: at(1, 0), calendar: cal), now: at(1, 13), calendar: cal,
                                                         preferences: prefs, tasks: tasks, blocks: blocks)).changeSet.ops
        func start(_ t: TaskItem) -> Date? { ops.first { $0.after?.taskId == t.id }?.after?.start }
        XCTAssertEqual([start(today), start(top), start(tomorrow)], [at(1, 13), at(1, 14), at(1, 15)])
    }

    /// Plan tomorrow takes the whole chain, in order, not just the step that is ready now.
    func testPlanTomorrowMovesALaterStepAfterTheOneBeforeIt() {
        let first = TaskItem(title: "Read", estimateMinutes: 60, dueDate: at(3, 17))
        var second = TaskItem(title: "Problems", estimateMinutes: 60, dueDate: at(0, 17)); second.dependsOn = [first.id]
        let blocks = [Block(title: "Read", taskId: first.id, start: at(1, 9), end: at(1, 10)), Block(title: "Problems", taskId: second.id, start: at(1, 10), end: at(1, 11))]
        let prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020),
                                       bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
        let r = Planner.rollover(input: PlanningInput(interval: prefs.workDay(for: at(2, 0), calendar: cal), now: at(1, 18), calendar: cal,
                                                      preferences: prefs, tasks: [first, second], blocks: blocks))
        XCTAssertEqual(r.infeasible, [])
        let start = { (t: TaskItem) in r.changeSet.ops.first { $0.after?.taskId == t.id }?.after?.start }
        XCTAssertNotNil(start(second))
        XCTAssertGreaterThanOrEqual(start(second) ?? .distantPast, (start(first) ?? .distantFuture).addingTimeInterval(3600))
    }
}
