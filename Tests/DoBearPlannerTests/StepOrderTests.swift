import XCTest
import DoBearCore
@testable import DoBearPlanner

final class StepOrderTests: XCTestCase {
    private let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Two milestones of one goal, saved at the same second as setup did.
    private func world() -> (PlanningInput, [TaskItem]) {
        let goal = Goal(title: "School", now: at(20, 9))
        let first = Milestone(goalId: goal.id, title: "Time set aside", dueDate: at(31, 0), order: 0)
        let second = Milestone(goalId: goal.id, title: "First week complete", dueDate: at(31, 0), order: 1)
        func task(_ title: String, _ m: Milestone, _ minutes: Int) -> TaskItem {
            TaskItem(title: title, goalId: goal.id, milestoneId: m.id, estimateMinutes: minutes, now: at(20, 9))
        }
        let tasks = [task("Choose days", first, 10), task("Prepare", first, 10), task("First check-in", first, 20),
                     task("Review it", second, 10), task("Record", second, 10)]
        var input = PlanningInput(interval: DateInterval(start: at(30, 0), end: at(31, 23, 59).addingTimeInterval(3 * 86400)), now: at(30, 8), calendar: cal,
                                  preferences: .init(workDays: Set(1...7)), tasks: tasks, goals: [goal])
        input.milestones = [first, second]
        return (input, tasks)
    }
    private func add(_ t: TaskItem, _ start: Date) -> ChangeOp {
        ChangeOp(kind: .add, before: nil, after: Block(title: t.title, taskId: t.id, goalId: t.goalId, start: start,
                                                       end: start.addingTimeInterval(Double(t.estimateMinutes) * 60), now: at(30, 8)), reason: "Free then")
    }
    private func check(_ ops: [ChangeOp], _ tasks: [TaskItem], file: StaticString = #filePath, line: UInt = #line) {
        let blocks = ops.compactMap(\.after).sorted { $0.start < $1.start }
        XCTAssertEqual(blocks.map(\.title), tasks.map(\.title), file: file, line: line)
        for (a, b) in zip(blocks, blocks.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, file: file, line: line) }
        for b in blocks { XCTAssertEqual(b.minutes, tasks.first { $0.id == b.taskId }?.estimateMinutes, file: file, line: line) }
    }

    func testCoachPlanGetsItsStepsInOrderAndByTheMilestone() {
        let (input, t) = world()
        // What Coach proposed: choosing days last, the record two days late, and nothing for "Prepare".
        let ops = [add(t[2], at(30, 11, 50)), add(t[3], at(31, 13, 15)), add(t[0], at(31, 13, 55)), add(t[4], cal.date(byAdding: .day, value: 2, to: at(31, 9, 40))!)]
        let out = StepOrder.arrange(ops, input: input, fill: [t[1]])
        check(out, t)
        XCTAssertLessThanOrEqual(out.compactMap(\.after?.end).max()!, cal.date(byAdding: .day, value: 1, to: at(31, 0))!)
    }

    func testGoodPlanIsLeftAlone() {
        let (input, t) = world()
        let ops = t.enumerated().map { add($1, at(30, 9 + $0)) }
        XCTAssertEqual(StepOrder.arrange(ops, input: input, fill: t), ops)
    }

    func testPinnedLinkedAndFullTimesStayPut() {
        var (input, t) = world()
        var pinned = add(t[2], at(30, 9)); pinned.after?.isPinned = true
        let late = add(t[0], at(30, 10))
        // The first hour is the pin's; nothing is free before it, so the plan stands.
        XCTAssertEqual(StepOrder.arrange([pinned, late], input: { var i = input; i.now = at(30, 9); return i }()), [pinned, late])
        t[0].dependsOn = [t[2].id]
        input.tasks = t
        let linked = [add(t[2], at(30, 9)), add(t[0], at(30, 10))]
        XCTAssertEqual(StepOrder.arrange(linked, input: input), linked)
    }

    func testEarlierDueDateWinsOverListOrder() {
        var (input, t) = world()
        t[1].dueDate = at(30, 12)
        input.tasks = t
        let ops = [add(t[1], at(30, 10)), add(t[0], at(30, 14))]
        XCTAssertEqual(StepOrder.arrange(ops, input: input), ops)
    }

    func testPlannerKeepsListOrderWhateverTheIds() {
        for _ in 0..<12 {
            let (input, t) = world()
            check(Planner.planWeek(input: input).changeSet.ops, t)
        }
    }
}
