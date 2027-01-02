import Foundation
import XCTest
@testable import DoBearCore

final class SplitPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func block(kind: BlockKind = .task, pinned: Bool = false) -> Block {
        Block(title: "Study", kind: kind, start: start, end: start.addingTimeInterval(3600), isPinned: pinned)
    }

    func testOrdinaryTaskAndExplicitAllowSplitting() {
        var task = TaskItem(title: "Study")
        XCTAssertTrue(SplitPolicy.canSplit(task: task, block: block(), data: AppData()))
        task.keepWhole = false
        XCTAssertTrue(SplitPolicy.canSplit(task: task, data: AppData()))
    }

    func testKeepWholeTaskCannotSplit() {
        var task = TaskItem(title: "Study")
        task.keepWhole = true
        XCTAssertFalse(SplitPolicy.canSplit(task: task, data: AppData()))
    }

    func testHabitTaskCannotSplit() {
        var task = TaskItem(title: "Read")
        task.habitId = UUID()
        XCTAssertFalse(SplitPolicy.canSplit(task: task, block: block(), data: AppData()))
    }

    func testPinnedBlockCannotSplit() {
        XCTAssertFalse(SplitPolicy.canSplit(task: nil, block: block(pinned: true), data: AppData()))
    }

    func testTaskOfPinnedMilestoneCannotSplit() {
        var milestone = Milestone(goalId: UUID(), title: "Exam", isPinned: true)
        let task = TaskItem(title: "Study", milestoneId: milestone.id)
        var data = AppData()
        data.milestones = [milestone]
        XCTAssertFalse(SplitPolicy.canSplit(task: task, block: block(), data: data))
        milestone.deletedAt = start
        data.milestones = [milestone]
        XCTAssertTrue(SplitPolicy.canSplit(task: task, block: block(), data: data))
    }

    func testProtectedWindowAndOverlappingBlocksCannotSplit() {
        var window = block(kind: .protected)
        var work = block()
        work.start = start.addingTimeInterval(900)
        work.end = start.addingTimeInterval(2700)
        var data = AppData()
        data.blocks = [window]

        XCTAssertFalse(SplitPolicy.canSplit(task: nil, block: window, data: AppData()))
        XCTAssertFalse(SplitPolicy.canSplit(task: nil, block: work, data: data))
        work.end = window.end.addingTimeInterval(900)
        XCTAssertFalse(SplitPolicy.canSplit(task: nil, block: work, data: data))
        work.start = window.end
        XCTAssertTrue(SplitPolicy.canSplit(task: nil, block: work, data: data))
        window.deletedAt = start
        data.blocks = [window]
        XCTAssertTrue(SplitPolicy.canSplit(task: nil, block: block(), data: data))
    }

    func testCoachSplitRechecksCurrentTaskAndBlocksAtApplyTime() {
        let task = TaskItem(title: "Study")
        var data = AppData()
        data.tasks = [task]
        var exam = block(pinned: true)
        exam.taskId = task.id
        data.blocks = [exam]
        var edit = EditOp(kind: .split, subject: task.title, before: "", after: "", reason: "Break down")
        edit.taskId = task.id
        edit.parts = [TaskItem(title: "Part 1"), TaskItem(title: "Part 2")]

        let now = start.addingTimeInterval(-60)
        XCTAssertTrue(edit.apply(to: &data, now: now).isEmpty)
        XCTAssertEqual(data.tasks, [task])
        XCTAssertEqual(data.blocks, [exam])

        data.blocks = []
        data.tasks[0].keepWhole = true
        XCTAssertTrue(edit.apply(to: &data, now: now).isEmpty)
        XCTAssertEqual(data.tasks.count, 1)
        XCTAssertNil(data.tasks[0].deletedAt)
    }

    func testStoreWithoutKeepWholeDecodesAsAllowSplitting() throws {
        var data = AppData()
        var task = TaskItem(title: "Legacy task")
        task.keepWhole = true
        data.tasks = [task]

        let encoded = try JSONEncoder().encode(data)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var tasks = try XCTUnwrap(legacy["tasks"] as? [[String: Any]])
        XCTAssertEqual(tasks[0].removeValue(forKey: "keepWhole") as? Bool, true)
        legacy["tasks"] = tasks

        let decoded = try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: legacy))
        let decodedTask = try XCTUnwrap(decoded.tasks.first)
        XCTAssertEqual(decodedTask.title, task.title)
        XCTAssertNil(decodedTask.keepWhole)
        XCTAssertTrue(SplitPolicy.canSplit(task: decodedTask, data: decoded))
    }
}
