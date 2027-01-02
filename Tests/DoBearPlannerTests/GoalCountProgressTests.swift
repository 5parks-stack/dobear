import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// A count-measured goal still moves when its milestones and tasks are ticked (owner bug: stuck at 0%).
final class GoalCountProgressTests: XCTestCase {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.firstWeekday = 2; return c }
    func d(_ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 1 + day))! }
    let goal = UUID()

    private func run(_ g: Goal, _ marks: [Milestone], tasks: [TaskItem] = []) -> Trajectory {
        Analytics.trajectory(goal: g, season: Season(title: "S", start: d(0), end: d(42)), milestones: marks, blocks: [],
                             week: cal.dateInterval(of: .weekOfYear, for: d(1))!, today: d(1), calendar: cal, tasks: tasks)
    }
    private func countGoal(value: Double) -> Goal {
        var g = Goal(id: goal, title: "Work out", targetValue: 30)
        g.progressMeasure = .count; g.progressValue = value
        return g
    }

    func testCountGoalReflectsDoneMilestone() {
        let marks = (0..<4).map { Milestone(goalId: goal, title: "m\($0)", isDone: $0 == 0, order: $0) }
        XCTAssertEqual(run(countGoal(value: 0), marks).progressFraction, 0.25, accuracy: 1e-9)
    }

    func testCountBumpsWinWhenAhead() {
        let marks = (0..<4).map { Milestone(goalId: goal, title: "m\($0)", isDone: $0 == 0, order: $0) }
        XCTAssertEqual(run(countGoal(value: 15), marks).progressFraction, 0.5, accuracy: 1e-9)
    }

    func testCountGoalWithoutMilestonesUsesTasks() {
        var a = TaskItem(title: "a", goalId: goal); a.completedAt = d(1)
        let b = TaskItem(title: "b", goalId: goal)
        XCTAssertEqual(run(countGoal(value: 0), [], tasks: [a, b]).progressFraction, 0.5, accuracy: 1e-9)
    }
}

extension GoalCountProgressTests {
    func testStartingEvidenceAcrossGoalKinds() {
        var g = countGoal(value: 0)
        let now = d(0).addingTimeInterval(3600)
        func pace(_ blocks: [Block] = [], tasks: [TaskItem] = [], habits: [Habit] = []) -> Trajectory {
            Analytics.trajectory(goal: g, season: Season(title: "Spring", start: d(0), end: d(42)),
                                 milestones: [], blocks: blocks, week: DateInterval(start: d(0), end: d(7)),
                                 today: now, calendar: cal, tasks: tasks, habits: habits)
        }
        let future = Block(title: "Later", goalId: goal, start: d(1), end: d(2))
        for kind in GoalKind.allCases {
            g.kind = kind
            XCTAssertEqual(pace([future]).label, "Not started", kind.rawValue)
        }
        g.kind = .standard
        var past = Block(title: "Earlier", goalId: goal, start: d(0), end: now)
        XCTAssertEqual(pace([past]).status, .onPace)
        past.deletedAt = now
        XCTAssertEqual(pace([past]).status, .notStarted)
        g.progressMeasure = .hours
        g.targetHours = 10
        XCTAssertEqual(pace(tasks: [TaskItem(title: "Read", goalId: goal, completedAt: now)]).status, .onPace)
        XCTAssertEqual(pace(habits: [Habit(title: "Read", goalId: goal, completions: [d(0): 1])]).status, .onPace)
        XCTAssertEqual(pace(habits: [Habit(title: "Other", completions: [d(0): 1])]).status, .notStarted)
        g = countGoal(value: 1)
        XCTAssertEqual(pace().status, .onPace)
        XCTAssertEqual(EnergyTag.energizing.displayName, "Energising")
    }
}
