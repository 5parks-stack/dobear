import XCTest
import DoBearCore
import DoBearPlanner

final class InsightPlanComparisonTests: XCTestCase {
    private let a = Goal(title: "A"), b = Goal(title: "B")
    private func at(_ minutes: Int) -> Date { Date(timeIntervalSince1970: Double(minutes * 60)) }
    private var week: DateInterval { DateInterval(start: at(0), end: at(10080)) }
    private func block(_ goal: Goal, _ start: Int, _ end: Int) -> Block {
        Block(title: goal.title, goalId: goal.id, start: at(start), end: at(end))
    }
    private func session(_ goal: Goal, _ start: Int, _ end: Int) -> FocusSession {
        var s = FocusSession(title: goal.title, goalId: goal.id, start: at(start), plannedMinutes: end - start)
        s.end = at(end)
        return s
    }
    private func compare(_ blocks: [Block], _ sessions: [FocusSession] = [], now: Int = 10080) -> InsightPlanComparison {
        InsightPlanComparison(goals: [a, b], tasks: [], blocks: blocks, sessions: sessions,
                              weeks: [DateInterval(start: at(-10080), end: at(0)), week], now: at(now))
    }

    func testCompletedBlockOnlyCreditsOverlappingWeek() {
        var done = block(a, 20, 80)
        done.completedAt = done.end
        XCTAssertEqual(compare([done]).rows.filter { $0.goalId == a.id }.map(\.actualHours), [0, 1])
    }

    func testAbsoluteGapInEitherDirectionWithStableTies() {
        let work = [block(a, 0, 90), block(b, 100, 130)]
        let over = compare(work, [session(b, 100, 250)]).largest
        XCTAssertEqual(over?.goal.id, b.id)
        XCTAssertEqual(over?.difference, 120)
        XCTAssertEqual(compare(work, [session(b, 100, 220)]).largest?.goal.id, a.id)
        XCTAssertEqual(compare(work).largest?.difference, -90)
    }

    func testNoBaselineNoiseOrFutureClaim() {
        XCTAssertNil(compare([]).largest)
        XCTAssertNil(compare([], [session(a, 0, 120)]).largest)
        XCTAssertNil(compare([block(a, 0, 29)]).largest)
        XCTAssertEqual(compare([block(a, 0, 30)]).largest?.difference, -30)
        XCTAssertNil(compare([block(a, -180, 0)], now: -30).largest)
        XCTAssertNil(compare([block(a, 150, 240)], now: 120).largest)
        XCTAssertNil(compare([block(a, 0, 90)], now: 65).largest)
    }

    func testSelectedWeekClippingAndContainers() {
        var protected = block(b, 0, 600)
        protected.kind = .protected
        var deleted = block(b, 0, 300)
        deleted.deletedAt = at(400)
        let result = compare([block(b, -600, 0), block(a, -90, 60), block(a, 10080, 10200), protected, deleted],
                             [session(a, -15, 15)])
        XCTAssertEqual(result.largest?.plannedMinutes, 60)
        XCTAssertEqual(result.largest?.creditedMinutes, 15)
        XCTAssertEqual(result.largest?.difference, -45)
        XCTAssertEqual(result.rows.count, 4)
    }

    func testManualCompletionUsesGoalCreditWithoutDoubleCountingFocus() {
        var task = TaskItem(title: "Draft", goalId: a.id, estimateMinutes: 120)
        task.completedAt = at(120)
        var work = block(a, 0, 120)
        work.taskId = task.id
        work.completedAt = task.completedAt
        var focus = session(a, 0, 30)
        focus.taskId = task.id
        let comparison = InsightPlanComparison(goals: [a], tasks: [task], blocks: [work],
                                               sessions: [focus], weeks: [week], now: week.end)
        XCTAssertEqual(comparison.rows.first?.actualHours, 2)
        XCTAssertNil(comparison.largest)
    }
}
