import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

final class TaskPartPlanningTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func input(_ task: TaskItem, blocks: [Block] = []) -> PlanningInput {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var prefs = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 0, endMinute: 1440))
        prefs.bufferMinutes = 0
        prefs.freezeHorizonMinutes = 0
        return PlanningInput(interval: DateInterval(start: now, duration: 86400), now: now,
                             calendar: calendar, preferences: prefs, tasks: [task], blocks: blocks)
    }

    func testReplanPlacesUnscheduledRemainingPartAtItsOwnLength() throws {
        var left = Subtask(title: "Remaining", estimateMinutes: 22)
        left.progressRole = .remaining
        let task = TaskItem(title: "Essay", subtasks: [left, Subtask(title: "Outline", estimateMinutes: 20)])
        let p = Planner.replanDay(input: input(task))
        let block = try XCTUnwrap(p.changeSet.ops.first?.after)
        XCTAssertEqual(p.changeSet.ops.count, 1)
        XCTAssertEqual(block.taskId, task.id)
        XCTAssertEqual(block.subtaskId, left.id)
        XCTAssertEqual(block.title, "Essay › Remaining")
        XCTAssertEqual(block.minutes, 22)
        XCTAssertEqual(BlockLength.enforce(p.changeSet, tasks: [task]).ops.first?.after?.minutes, 22)
    }

    func testNoAutomaticPlacementForManualTimedChecklist() {
        let task = TaskItem(title: "Essay", subtasks: [Subtask(title: "Outline", estimateMinutes: 20)])
        XCTAssertTrue(Planner.replanDay(input: input(task)).changeSet.ops.isEmpty)
        XCTAssertTrue(FindTime.candidates(for: task, input: input(task)).isEmpty)
    }
}
