import Foundation
import XCTest
@testable import DoBearCore

final class SubtaskPromotionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func fixture(estimate: Int = 90, parts: [Subtask]) -> (AppData, TaskItem) {
        var data = AppData()
        let goal = UUID(), milestone = UUID(), list = UUID(), area = UUID()
        var task = TaskItem(title: "Essay", goalId: goal, milestoneId: milestone, subtasks: parts, estimateMinutes: estimate,
                            dueDate: now.addingTimeInterval(86_400), energy: .draining, tags: ["uni"], isPrivate: true, now: now)
        task.listId = list
        task.areaId = area
        data.tasks = [TaskItem(title: "Other", now: now), task, TaskItem(title: "Last", now: now)]
        return (data, task)
    }

    func testPromoteKeepsGoalMilestoneMinutesAndMovesBlocksAndSessions() throws {
        let draft = Subtask(title: "Draft", estimateMinutes: 30)
        let outline = Subtask(title: "Outline", estimateMinutes: 30)
        let refs = Subtask(title: "Refs", estimateMinutes: 30)
        var (data, task) = fixture(estimate: 90, parts: [outline, draft, refs])
        var block = Block(title: "Essay › Draft", taskId: task.id, goalId: task.goalId,
                          start: now.addingTimeInterval(3600), end: now.addingTimeInterval(5400), now: now)
        block.subtaskId = draft.id
        let parentBlock = Block(title: "Essay", taskId: task.id, start: now, end: now.addingTimeInterval(600), now: now)
        var session = FocusSession(title: "Draft", taskId: task.id, start: now, plannedMinutes: 10, now: now)
        session.subtaskId = draft.id
        session.end = now.addingTimeInterval(600)
        data.blocks = [block, parentBlock]
        data.sessions = [session]
        let allocatedBefore = TaskParts.plannedMinutes(task)

        let id = try XCTUnwrap(SubtaskPromotion.promote(partId: draft.id, taskId: task.id, in: &data, now: now))

        let made = try XCTUnwrap(data.tasks.first { $0.id == id })
        let parent = try XCTUnwrap(data.tasks.first { $0.id == task.id })
        XCTAssertEqual(data.tasks.map(\.title), ["Other", "Essay", "Draft", "Last"])
        XCTAssertEqual(made.goalId, task.goalId)
        XCTAssertEqual(made.milestoneId, task.milestoneId)
        XCTAssertEqual(made.listId, task.listId)
        XCTAssertEqual(made.areaId, task.areaId)
        XCTAssertEqual(made.dueDate, task.dueDate)
        XCTAssertEqual(made.energy, .draining)
        XCTAssertEqual(made.tags, ["uni"])
        XCTAssertTrue(made.isPrivate, "privacy must carry over so the AI never sees the new task")
        XCTAssertEqual(made.estimateMinutes, 30)
        XCTAssertFalse(made.isDone)
        XCTAssertEqual(parent.subtasks.map(\.id), [outline.id, refs.id])
        XCTAssertEqual(TaskParts.plannedMinutes(parent) + made.estimateMinutes, allocatedBefore)

        let moved = try XCTUnwrap(data.blocks.first { $0.id == block.id })
        XCTAssertEqual(moved.taskId, id)
        XCTAssertNil(moved.subtaskId)
        XCTAssertEqual(moved.title, "Draft")
        XCTAssertEqual(moved.start, block.start)
        XCTAssertEqual(moved.end, block.end)
        XCTAssertEqual(data.blocks.first { $0.id == parentBlock.id }, parentBlock)
        XCTAssertEqual(data.sessions[0].taskId, id)
        XCTAssertNil(data.sessions[0].subtaskId)
    }

    func testAllocationIsConservedWhenEstimateExceedsParts() throws {
        let a = Subtask(title: "A", estimateMinutes: 20), b = Subtask(title: "B", estimateMinutes: 20)
        var (data, task) = fixture(estimate: 120, parts: [a, b])
        let id = try XCTUnwrap(SubtaskPromotion.promote(partId: a.id, taskId: task.id, in: &data, now: now))
        let parent = data.tasks.first { $0.id == task.id }!
        XCTAssertEqual(TaskParts.plannedMinutes(parent), 100)
        XCTAssertEqual(data.tasks.first { $0.id == id }?.estimateMinutes, 20)
    }

    func testLastTimedPartLeavesParentWithTheRest() throws {
        let a = Subtask(title: "A", estimateMinutes: 30), b = Subtask(title: "B")
        var (data, task) = fixture(estimate: 90, parts: [a, b])
        XCTAssertNotNil(SubtaskPromotion.promote(partId: a.id, taskId: task.id, in: &data, now: now))
        XCTAssertEqual(data.tasks.first { $0.id == task.id }?.estimateMinutes, 60)
    }

    func testUntimedPartTakesScheduledBlockLength() throws {
        let a = Subtask(title: "Call"), b = Subtask(title: "Email")
        var (data, task) = fixture(parts: [a, b])
        var block = Block(title: "Essay › Call", taskId: task.id, start: now, end: now.addingTimeInterval(45 * 60), now: now)
        block.subtaskId = a.id
        data.blocks = [block]
        let id = try XCTUnwrap(SubtaskPromotion.promote(partId: a.id, taskId: task.id, in: &data, now: now))
        XCTAssertEqual(data.tasks.first { $0.id == id }?.estimateMinutes, 45)
        XCTAssertEqual(data.tasks.first { $0.id == task.id }?.estimateMinutes, 90, "untimed parts never held parent minutes")
    }

    func testRefusals() {
        let open = Subtask(title: "Open", estimateMinutes: 10)
        let done = Subtask(title: "Done", estimateMinutes: 10, completedAt: Date(timeIntervalSince1970: 1))
        var split = Subtask(title: "Done so far", estimateMinutes: 10, completedAt: Date(timeIntervalSince1970: 1))
        split.progressRole = .doneSoFar
        var remaining = Subtask(title: "Remaining", estimateMinutes: 20)
        remaining.progressRole = .remaining
        let task = TaskItem(title: "T", subtasks: [open, done, split, remaining], now: now)
        XCTAssertNil(SubtaskPromotion.refusal(partId: open.id, of: task))
        XCTAssertEqual(SubtaskPromotion.refusal(partId: done.id, of: task), .partDone)
        XCTAssertEqual(SubtaskPromotion.refusal(partId: split.id, of: task), .systemSplit)
        XCTAssertEqual(SubtaskPromotion.refusal(partId: remaining.id, of: task), .systemSplit)
        XCTAssertEqual(SubtaskPromotion.refusal(partId: UUID(), of: task), .missing)
        var habit = task; habit.habitId = UUID()
        XCTAssertEqual(SubtaskPromotion.refusal(partId: open.id, of: habit), .habit)
        let last = TaskItem(title: "L", subtasks: [open, done], now: now)
        XCTAssertEqual(SubtaskPromotion.refusal(partId: open.id, of: last), .lastOpenPart)
        let only = TaskItem(title: "O", subtasks: [open], now: now)
        XCTAssertNil(SubtaskPromotion.refusal(partId: open.id, of: only))

        var data = AppData(); data.tasks = [last]
        let before = data.tasks
        XCTAssertNil(SubtaskPromotion.promote(partId: open.id, taskId: last.id, in: &data, now: now))
        XCTAssertEqual(data.tasks, before)
    }

    func testSplitTaskKeepsExactSplitAllocation() throws {
        var doneSoFar = Subtask(title: "Done so far", estimateMinutes: 30, completedAt: now)
        doneSoFar.progressRole = .doneSoFar
        var remaining = Subtask(title: "Remaining", estimateMinutes: 60)
        remaining.progressRole = .remaining
        let mine = Subtask(title: "Slides", estimateMinutes: 25)
        var (data, task) = fixture(estimate: 115, parts: [doneSoFar, remaining, mine])
        XCTAssertNotNil(SubtaskPromotion.promote(partId: mine.id, taskId: task.id, in: &data, now: now))
        let parent = data.tasks.first { $0.id == task.id }!
        XCTAssertEqual(TaskParts.plannedMinutes(parent), 90)
        XCTAssertEqual(parent.estimateMinutes, 90)
        XCTAssertEqual(SubtaskPromotion.systemParts(parent).map(SubtaskPromotion.displayTitle), ["Progress so far", "Remaining"])
        XCTAssertTrue(SubtaskPromotion.userParts(parent).isEmpty)
    }

    @MainActor func testStoreMutateIsOneUndoStepAndKeepsParentOpen() throws {
        let store = DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        let a = Subtask(title: "A", estimateMinutes: 30), b = Subtask(title: "B", estimateMinutes: 30)
        var (data, task) = fixture(parts: [a, b])
        var block = Block(title: "Essay › A", taskId: task.id, start: now.addingTimeInterval(3600), end: now.addingTimeInterval(5400), now: now)
        block.subtaskId = a.id
        data.blocks = [block]
        store.mutate(undoable: false) { $0.tasks = data.tasks; $0.blocks = data.blocks }
        let before = store.data
        var made: UUID?
        store.mutate { made = SubtaskPromotion.promote(partId: a.id, taskId: task.id, in: &$0, now: now) }
        let id = try XCTUnwrap(made)
        XCTAssertEqual(store.task(id)?.title, "A")
        XCTAssertFalse(try XCTUnwrap(store.task(task.id)).isDone)
        XCTAssertEqual(store.block(block.id)?.title, "A")
        XCTAssertEqual(store.block(block.id)?.taskId, id)
        store.undo()
        XCTAssertEqual(store.data.tasks, before.tasks)
        XCTAssertEqual(store.data.blocks, before.blocks)
        XCTAssertNil(store.task(id))
        task = store.task(task.id)!
        XCTAssertEqual(task.subtasks.map(\.id), [a.id, b.id])
    }

    func testProgressLine() {
        let a = Subtask(title: "A", estimateMinutes: 40, completedAt: now)
        let b = Subtask(title: "B", estimateMinutes: 20)
        let c = Subtask(title: "C", estimateMinutes: 30)
        let d = Subtask(title: "D")
        let task = TaskItem(title: "T", subtasks: [a, b, c, d], estimateMinutes: 60, now: now)
        XCTAssertEqual(TaskProgressLine.make(task)?.text, "40 of 90 min · 1 of 4 parts")

        XCTAssertNil(TaskProgressLine.make(TaskItem(title: "Fresh", estimateMinutes: 30, now: now)))
        var partly = TaskItem(title: "P", estimateMinutes: 60, now: now)
        partly.progress = 0.5
        XCTAssertEqual(TaskProgressLine.make(partly)?.text, "30 of 60 min")
        XCTAssertEqual(TaskProgressLine.make(partly, creditedMinutes: 45.7)?.text, "45 of 60 min")
        XCTAssertEqual(TaskProgressLine.make(partly, creditedMinutes: 500)?.doneMinutes, 60)

        var doneSoFar = Subtask(title: "Done so far", estimateMinutes: 30, completedAt: now)
        doneSoFar.progressRole = .doneSoFar
        var remaining = Subtask(title: "Remaining", estimateMinutes: 60)
        remaining.progressRole = .remaining
        let split = TaskItem(title: "S", subtasks: [doneSoFar, remaining], estimateMinutes: 90, now: now)
        XCTAssertEqual(TaskProgressLine.make(split)?.text, "30 of 90 min", "the system split never counts as parts")
    }

    func testPartsCountExcludesSystemSplit() {
        var doneSoFar = Subtask(title: "Done so far", estimateMinutes: 30, completedAt: now)
        doneSoFar.progressRole = .doneSoFar
        var remaining = Subtask(title: "Remaining", estimateMinutes: 60)
        remaining.progressRole = .remaining
        let mine = Subtask(title: "Slides", estimateMinutes: 15, completedAt: now)
        let other = Subtask(title: "Notes")
        let mixed = TaskItem(title: "M", subtasks: [doneSoFar, remaining, mine, other], now: now)
        XCTAssertEqual(TaskProgressLine.partsCount(mixed)?.done, 1)
        XCTAssertEqual(TaskProgressLine.partsCount(mixed)?.total, 2)
        XCTAssertNil(TaskProgressLine.partsCount(TaskItem(title: "S", subtasks: [doneSoFar, remaining], now: now)),
                     "a task with only the system split has no parts to count")
        XCTAssertNil(TaskProgressLine.partsCount(TaskItem(title: "Plain", now: now)))
    }

    func testIndexedLineMatchesFocusCreditAndDirectCall() {
        let task = TaskItem(title: "Read", estimateMinutes: 60, now: now)
        var session = FocusSession(title: "Read", taskId: task.id, start: now, plannedMinutes: 25, now: now)
        session.end = now.addingTimeInterval(25 * 60)
        var cancelled = FocusSession(title: "Read", taskId: task.id, start: now, plannedMinutes: 25, now: now)
        cancelled.end = now.addingTimeInterval(25 * 60)
        cancelled.deletedAt = now
        let index = TimeCredit.Index(blocks: [], sessions: [session, cancelled])
        let indexed = TaskProgressLine.make(task, index: index)
        XCTAssertEqual(indexed?.text, "25 of 60 min")
        XCTAssertEqual(indexed, TaskProgressLine.make(task, creditedMinutes: TimeCredit.creditedMinutes(task, blocks: [], sessions: [session])))
        // No focus and no parts: nothing to report, so rows keep their plain duration.
        XCTAssertNil(TaskProgressLine.make(task, index: TimeCredit.Index(blocks: [], sessions: [])))
        // Split task: credit counts Progress so far plus focus on Remaining, and never more than the allocation.
        var doneSoFar = Subtask(title: "Done so far", estimateMinutes: 30, completedAt: now)
        doneSoFar.progressRole = .doneSoFar
        var remaining = Subtask(title: "Remaining", estimateMinutes: 60)
        remaining.progressRole = .remaining
        let split = TaskItem(title: "S", subtasks: [doneSoFar, remaining], estimateMinutes: 90, now: now)
        var onRemaining = FocusSession(title: "S", taskId: split.id, start: now, plannedMinutes: 10, now: now)
        onRemaining.end = now.addingTimeInterval(10 * 60)
        onRemaining.subtaskId = remaining.id
        XCTAssertEqual(TaskProgressLine.make(split, index: TimeCredit.Index(blocks: [], sessions: [onRemaining]))?.text, "40 of 90 min")
    }
}
