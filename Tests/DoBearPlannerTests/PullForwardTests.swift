import XCTest
import DoBearCore
@testable import DoBearPlanner

final class PullForwardTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }
    /// Wednesday 21 October 2026.
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }
    private var today: DateInterval { cal.dateInterval(of: .day, for: at(21, 12))! }

    private func input(tasks: [TaskItem] = [], blocks: [Block], now: Date? = nil) -> PlanningInput {
        var p = PlannerPreferences()
        p.hours = WorkHours(startMinute: 9 * 60, endMinute: 18 * 60)
        p.freezeHorizonMinutes = 0
        p.workDays = [2, 3, 4, 5, 6]
        return PlanningInput(interval: today, now: now ?? at(21, 16), calendar: cal, preferences: p, tasks: tasks, blocks: blocks)
    }
    private func busy(_ from: Date, _ to: Date) -> Block { Block(title: "Busy", start: from, end: to) }

    func testNextFreeSkipsBookedTimeAndTinyGaps() {
        let i = input(blocks: [busy(at(21, 16), at(21, 17, 0)), busy(at(21, 17, 10), at(21, 17, 15))])
        XCTAssertEqual(PullForward.nextFree(input: i, day: today), DateInterval(start: at(21, 17, 15), end: at(21, 18)))
        XCTAssertNil(PullForward.nextFree(input: input(blocks: [], now: at(21, 17, 50)), day: today))
    }

    func testMovesTheNextTaskThatFits() throws {
        let long = TaskItem(title: "Long", estimateMinutes: 90), short = TaskItem(title: "Short", estimateMinutes: 30)
        let a = Block(title: "Long", taskId: long.id, start: at(22, 9), end: at(22, 10, 30))
        let b = Block(title: "Short", taskId: short.id, start: at(22, 11), end: at(22, 11, 30))
        let gap = DateInterval(start: at(21, 17, 15), end: at(21, 18))
        let set = try XCTUnwrap(PullForward.proposal(input: input(tasks: [long, short], blocks: [a, b]), day: today, gap: gap))
        XCTAssertEqual(set.source, .rule)
        XCTAssertEqual(set.ops.count, 1)
        XCTAssertEqual(set.ops[0].kind, .move)
        XCTAssertEqual(set.ops[0].before, b)
        XCTAssertEqual(set.ops[0].after?.start, at(21, 17, 15))
        XCTAssertEqual(set.ops[0].after?.end, at(21, 17, 45))
    }

    func testLeavesFixedWorkAlone() {
        let gap = DateInterval(start: at(21, 16), end: at(21, 18))
        func offered(_ task: TaskItem, _ edit: (inout Block) -> Void = { _ in }) -> Bool {
            var b = Block(title: task.title, taskId: task.id, start: at(22, 9), end: at(22, 9, 30))
            edit(&b)
            return PullForward.proposal(input: input(tasks: [task], blocks: [b]), day: today, gap: gap) != nil
        }
        XCTAssertTrue(offered(TaskItem(title: "Plain")))
        XCTAssertFalse(offered(TaskItem(title: "Pinned")) { $0.isPinned = true })
        XCTAssertFalse(offered(TaskItem(title: "Done")) { $0.completedAt = self.at(20, 9) })
        XCTAssertFalse(offered(TaskItem(title: "Next week")) { $0.start = self.at(26, 9); $0.end = self.at(26, 9, 30) })
        XCTAssertFalse(offered(TaskItem(title: "No task")) { $0.taskId = nil })
        XCTAssertFalse(offered(TaskItem(title: "Top Thing", topThingDay: at(22, 0))))
        var habit = TaskItem(title: "Habit"); habit.habitId = UUID()
        XCTAssertFalse(offered(habit))
        var waiting = TaskItem(title: "Waiting"); waiting.status = .waiting
        XCTAssertFalse(offered(waiting))
    }

    func testPartsKeepTheirOrder() {
        let t = TaskItem(title: "Two parts")
        let first = Block(title: "Two parts", taskId: t.id, start: at(22, 9), end: at(22, 11, 30))
        let second = Block(title: "Two parts", taskId: t.id, start: at(23, 9), end: at(23, 9, 30))
        XCTAssertNil(PullForward.proposal(input: input(tasks: [t], blocks: [first, second]), day: today,
                                          gap: DateInterval(start: at(21, 16), end: at(21, 18))))
    }
}
