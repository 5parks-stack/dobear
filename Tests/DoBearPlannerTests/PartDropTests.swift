import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

final class PartDropTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var start: Date { now.addingTimeInterval(3600) }

    func testTodayPriorityDrop() {
        let id = UUID()
        var b = Block(title: "Task", taskId: id, start: start, end: start.addingTimeInterval(1800))
        let payload = "block:" + b.id.uuidString
        XCTAssertEqual(TaskDragPayload.priorityTask(payload, blocks: [b]), id)
        XCTAssertEqual(TaskDragPayload.priorityTask(TaskDragPayload.task(id), blocks: []), id)
        XCTAssertNil(TaskDragPayload.priorityTask("event:" + b.id.uuidString, blocks: [b]))
        b.completedAt = now
        XCTAssertNil(TaskDragPayload.priorityTask(payload, blocks: [b]))
        b.completedAt = nil
        b.deletedAt = now
        XCTAssertNil(TaskDragPayload.priorityTask(payload, blocks: [b]))
    }

    func testPayloadRoundTrips() throws {
        let t = UUID(), p = UUID()
        let whole = try XCTUnwrap(TaskDragPayload.parse(TaskDragPayload.task(t)))
        XCTAssertEqual(whole.taskId, t)
        XCTAssertNil(whole.partId)
        let part = try XCTUnwrap(TaskDragPayload.parse(TaskDragPayload.part(t, p)))
        XCTAssertEqual(part.taskId, t)
        XCTAssertEqual(part.partId, p)
        XCTAssertNil(TaskDragPayload.parse("block:" + t.uuidString))
        XCTAssertNil(TaskDragPayload.parse("task:" + t.uuidString + ":nope"))
        XCTAssertNil(TaskDragPayload.parse("task:nope"))
        // Old whole-task readers can't mistake a part payload for its task.
        XCTAssertNil(UUID(uuidString: String(TaskDragPayload.part(t, p).dropFirst(5))))
    }

    func testDropUsesThePartEstimateAndTitle() throws {
        let goal = UUID()
        let part = Subtask(title: "Outline", estimateMinutes: 45)
        let task = TaskItem(title: "Essay", goalId: goal, subtasks: [part])
        let plan = try XCTUnwrap(PartDrop.plan(task: task, partId: part.id, start: start, blocks: [], now: now))
        XCTAssertFalse(plan.taskChanged)
        XCTAssertEqual(plan.task, task)
        XCTAssertEqual(plan.op.kind, .add)
        let block = try XCTUnwrap(plan.op.after)
        XCTAssertEqual(block.title, "Essay › Outline")
        XCTAssertEqual(block.taskId, task.id)
        XCTAssertEqual(block.subtaskId, part.id)
        XCTAssertEqual(block.goalId, goal)
        XCTAssertEqual(block.start, start)
        XCTAssertEqual(block.minutes, 45)
        XCTAssertEqual(block.kind, .task)
    }

    func testUntimedPartGets30mAndThatEstimate() throws {
        let part = Subtask(title: "Read")
        let task = TaskItem(title: "Essay", subtasks: [part], estimateMinutes: 120)
        let plan = try XCTUnwrap(PartDrop.plan(task: task, partId: part.id, start: start, blocks: [], now: now))
        XCTAssertTrue(plan.taskChanged)
        XCTAssertEqual(plan.task.subtasks.first?.estimateMinutes, 30)
        XCTAssertEqual(plan.op.after?.minutes, 30)
        XCTAssertEqual(PartDrop.minutes(part), 30)
        // Writing the estimate doesn't shrink the task (allocation = max(estimate, timed parts)).
        XCTAssertEqual(TaskParts.allocatedMinutes(plan.task), 120)
        // The block keeps its length through the store's length backstop.
        let cs = ChangeSet(source: .user, title: "x", ops: [plan.op])
        XCTAssertEqual(BlockLength.enforce(cs, tasks: [plan.task]).ops.first?.after?.minutes, 30)
    }

    func testZeroEstimateCountsAsNone() throws {
        let part = Subtask(title: "Read", estimateMinutes: 0)
        let task = TaskItem(title: "Essay", subtasks: [part])
        let plan = try XCTUnwrap(PartDrop.plan(task: task, partId: part.id, start: start, blocks: [], now: now))
        XCTAssertTrue(plan.taskChanged)
        XCTAssertEqual(plan.op.after?.minutes, 30)
    }

    func testDonePartsAndDoneTasksAreNotDroppable() {
        let done = Subtask(title: "Done", isDone: true, estimateMinutes: 20)
        let open = Subtask(title: "Open", estimateMinutes: 20)
        let task = TaskItem(title: "Essay", subtasks: [done, open])
        XCTAssertFalse(PartDrop.draggable(done, of: task))
        XCTAssertTrue(PartDrop.draggable(open, of: task))
        XCTAssertNil(PartDrop.plan(task: task, partId: done.id, start: start, blocks: [], now: now))
        XCTAssertNil(PartDrop.plan(task: task, partId: UUID(), start: start, blocks: [], now: now))
        var closed = task
        closed.completedAt = now
        XCTAssertFalse(PartDrop.draggable(open, of: closed))
        XCTAssertNil(PartDrop.plan(task: closed, partId: open.id, start: start, blocks: [], now: now))
    }

    func testUpcomingBlockOfThePartMovesInsteadOfDoubling() throws {
        let part = Subtask(title: "Outline", estimateMinutes: 45)
        let task = TaskItem(title: "Essay", subtasks: [part])
        var old = Block(title: "Essay › Outline", taskId: task.id, start: now.addingTimeInterval(7200),
                        end: now.addingTimeInterval(7200 + 50 * 60))
        old.subtaskId = part.id
        let plan = try XCTUnwrap(PartDrop.plan(task: task, partId: part.id, start: start, blocks: [old], now: now))
        XCTAssertEqual(plan.op.kind, .move)
        XCTAssertEqual(plan.op.before?.id, old.id)
        XCTAssertEqual(plan.op.after?.id, old.id)
        XCTAssertEqual(plan.op.after?.start, start)
        XCTAssertEqual(plan.op.after?.minutes, 50)
    }

    func testPastOrTickedBlocksDontBlockANewBlock() throws {
        let part = Subtask(title: "Outline", estimateMinutes: 45)
        let task = TaskItem(title: "Essay", subtasks: [part])
        var past = Block(title: "x", taskId: task.id, start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-3600))
        past.subtaskId = part.id
        var ticked = Block(title: "x", taskId: task.id, start: now.addingTimeInterval(7200), end: now.addingTimeInterval(9000))
        ticked.subtaskId = part.id
        ticked.completedAt = now
        let plan = try XCTUnwrap(PartDrop.plan(task: task, partId: part.id, start: start, blocks: [past, ticked], now: now))
        XCTAssertEqual(plan.op.kind, .add)
    }

    func testKeepWholeAndHabitDontStopSchedulingAPart() throws {
        let part = Subtask(title: "Outline", estimateMinutes: 25)
        var task = TaskItem(title: "Essay", subtasks: [part])
        task.keepWhole = true
        XCTAssertNotNil(PartDrop.plan(task: task, partId: part.id, start: start, blocks: [], now: now))
    }

    func testAnytimeMakesTaskDueTodayAndUnschedulesOnlyThatPart() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let a = Subtask(title: "A", estimateMinutes: 20), b = Subtask(title: "B", estimateMinutes: 20)
        let task = TaskItem(title: "Essay", subtasks: [a, b])
        var blockA = Block(title: "Essay › A", taskId: task.id, start: start, end: start.addingTimeInterval(1200))
        blockA.subtaskId = a.id
        var blockB = Block(title: "Essay › B", taskId: task.id, start: start, end: start.addingTimeInterval(1200))
        blockB.subtaskId = b.id
        let change = try XCTUnwrap(PartDrop.anytime(task: task, partId: a.id, blocks: [blockA, blockB], day: now,
                                                     calendar: calendar, now: now))
        XCTAssertEqual(change.task?.dueDate, calendar.startOfDay(for: now))
        XCTAssertEqual(change.unscheduled.map(\.id), [blockA.id])
        XCTAssertNotNil(change.unscheduled.first?.deletedAt)
        var due = task
        due.dueDate = calendar.startOfDay(for: now)
        XCTAssertNil(PartDrop.anytime(task: due, partId: b.id, blocks: [], day: now, calendar: calendar, now: now))
    }
}
