import Foundation
import XCTest
@testable import DoBearCore

/// Open issues from the final review: the calendar "Partly done" goes through parts, and owner-written timed parts
/// never shrink a task's allocation.
final class OpenIssuesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ task: TaskItem, minutes: Int, block: UUID? = nil, part: UUID? = nil, at start: Date? = nil) -> FocusSession {
        let start = start ?? now.addingTimeInterval(-7200)
        var s = FocusSession(title: task.title, blockId: block, taskId: task.id, start: start, plannedMinutes: minutes, now: start)
        s.end = start.addingTimeInterval(Double(minutes) * 60)
        s.subtaskId = part
        return s
    }

    private func block(_ task: TaskItem, minutes: Int, start: Date? = nil) -> Block {
        let start = start ?? now.addingTimeInterval(-7200)
        return Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(Double(minutes) * 60))
    }

    // MARK: 1. Calendar "Partly done"

    func testPartlyDoneSplitsIntoDoneSoFarAndRemaining() throws {
        let task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        let b = block(task, minutes: 60)
        var d = AppData()
        d.tasks = [task]
        d.blocks = [b]
        d.sessions = [session(task, minutes: 20, block: b.id)]   // 20 of the block already focused
        XCTAssertTrue(TimeCredit.markingPartlyDone(block: b.id, in: &d, now: now))
        let t = d.tasks[0]
        XCTAssertNotNil(d.blocks[0].completedAt)
        XCTAssertFalse(t.isDone)
        XCTAssertNil(t.progress, "no percentage")
        XCTAssertEqual(t.subtasks.map(\.title), ["Done so far", "Remaining"])
        XCTAssertEqual(t.subtasks.compactMap(\.estimateMinutes), [60, 60], "block time counted once")
        XCTAssertEqual(TimeCredit.creditedMinutes(t, blocks: d.blocks, sessions: d.sessions), 60, accuracy: 0.01)
        XCTAssertEqual(TaskParts.schedulingMinutes(t), 60)

        // A second partly done block merges into the same pair.
        let next = block(task, minutes: 30, start: now.addingTimeInterval(-1800))
        d.blocks.append(next)
        TimeCredit.markingPartlyDone(block: next.id, in: &d, now: now)
        let merged = d.tasks[0]
        XCTAssertEqual(merged.subtasks.map(\.id), t.subtasks.map(\.id))
        XCTAssertEqual(merged.subtasks.compactMap(\.estimateMinutes), [90, 30])
        XCTAssertEqual(TimeCredit.creditedMinutes(merged, blocks: d.blocks, sessions: d.sessions), 90, accuracy: 0.01)
    }

    func testPartlyDoneNeverCompletesAndCountsRemainingFocusOnce() throws {
        var task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        task = TaskParts.partition(task, done: 60, allocation: 120, now: now)
        let remaining = try XCTUnwrap(TaskParts.remaining(task))
        var b = block(task, minutes: 90)
        TaskParts.link(&b, to: remaining, of: task)
        b.subtaskId = nil   // an older block that isn't linked to a part
        var d = AppData()
        d.tasks = [task]
        d.blocks = [b]
        d.sessions = [session(task, minutes: 10, block: b.id, part: remaining.id)]
        TimeCredit.markingPartlyDone(block: b.id, in: &d, now: now)
        let t = d.tasks[0]
        XCTAssertFalse(t.isDone, "partly done is never done")
        XCTAssertEqual(t.subtasks.compactMap(\.estimateMinutes), [119, 1])
        XCTAssertEqual(d.sessions[0].subtaskId, t.subtasks.first { $0.progressRole == .doneSoFar }?.id, "banked focus moves to Done so far")
        XCTAssertEqual(TimeCredit.creditedMinutes(t, blocks: d.blocks, sessions: d.sessions), 119, accuracy: 0.01)
    }

    func testPartlyDoneOnKeepWholeKeepsTheRound2Share() {
        var task = TaskItem(title: "Exam", estimateMinutes: 120, now: now)
        task.keepWhole = true
        let b = block(task, minutes: 60)
        var d = AppData()
        d.tasks = [task]
        d.blocks = [b]
        TimeCredit.markingPartlyDone(block: b.id, in: &d, now: now)
        XCTAssertTrue(d.tasks[0].subtasks.isEmpty)
        XCTAssertEqual(d.tasks[0].progress ?? 0, 0.5, accuracy: 0.001)
        XCTAssertNotNil(d.blocks[0].completedAt)

        var pinned = TaskItem(title: "Paper", estimateMinutes: 120, now: now)
        let pb = Block(title: "Paper", taskId: pinned.id, start: now, end: now.addingTimeInterval(1800), isPinned: true)
        pinned.estimateMinutes = 120
        var e = AppData()
        e.tasks = [pinned]
        e.blocks = [pb]
        TimeCredit.markingPartlyDone(block: pb.id, in: &e, now: now)
        XCTAssertTrue(e.tasks[0].subtasks.isEmpty, "a pinned block never splits")
        XCTAssertEqual(e.tasks[0].progress ?? 0, 0.25, accuracy: 0.001)
    }

    @MainActor func testPartlyDoneIsOneUndoStep() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DataStore(fileURL: dir.appendingPathComponent("store.json"), buildTag: nil)
        let task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        let b = block(task, minutes: 60)
        store.mutate(undoable: false) { d in d.tasks = [task]; d.blocks = [b] }
        let before = store.data
        store.mutate { d in _ = TimeCredit.markingPartlyDone(block: b.id, in: &d, now: now) }
        XCTAssertEqual(store.task(task.id)?.subtasks.count, 2)
        XCTAssertNotNil(store.blocks[0].completedAt, "the partly done block stays ticked")
        store.undo()
        XCTAssertEqual(store.data.tasks, before.tasks)
        XCTAssertEqual(store.data.blocks, before.blocks)
    }

    // MARK: 2. Allocation with owner-written parts

    func testOwnerTimedPartNeverShrinksTheTask() {
        var task = TaskItem(title: "Unit 1", subtasks: [Subtask(title: "Learn", estimateMinutes: 30), Subtask(title: "Worksheet")],
                            estimateMinutes: 120, now: now)
        XCTAssertEqual(TaskParts.allocatedMinutes(task), 120)
        XCTAssertEqual(TimeCredit.allocatedMinutes(task, blocks: []), 120)
        XCTAssertEqual(TaskParts.plannedMinutes(task), 120)
        XCTAssertEqual(TaskRules.remainingMinutes(task), 120)
        task.subtasks[0].isDone = true
        XCTAssertEqual(TaskRules.remainingMinutes(task), 90)
        XCTAssertEqual(TaskRules.progressFraction(task), 0.25, accuracy: 1e-9)
        XCTAssertEqual(TimeCredit.creditedMinutes(task, blocks: [], sessions: []), 30, accuracy: 1e-9)
        // Parts larger than the estimate win.
        task.subtasks[1].estimateMinutes = 150
        XCTAssertEqual(TaskParts.allocatedMinutes(task), 180)
        // Done by hand: the full allocation counts, and the goal-hours entries add up to it.
        task.completedAt = now
        let index = TimeCredit.Index(blocks: [], sessions: [])
        XCTAssertEqual(TimeCredit.creditedSeconds(task, index: index), 180 * 60)
        XCTAssertEqual(TimeCredit.entries(task, index: index).reduce(0) { $0 + $1.seconds }, 180 * 60, accuracy: 0.01)
    }

    func testDoneOwnerPartsTaskCreditsItsEstimateInGoalEntries() {
        var task = TaskItem(title: "Unit 1", subtasks: [Subtask(title: "Learn", isDone: true, estimateMinutes: 30, completedAt: now)],
                            estimateMinutes: 120, completedAt: now, now: now)
        task.goalId = UUID()
        let b = Block(title: task.title, taskId: task.id, start: now.addingTimeInterval(-7200), end: now, completedAt: now)
        let index = TimeCredit.Index(blocks: [b], sessions: [])
        let entries = TimeCredit.entries(task, index: index)
        XCTAssertEqual(entries.reduce(0) { $0 + $1.seconds } / 60, 120, accuracy: 0.01)
    }

    func testSystemSplitIsExactlyItsParts() {
        var task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        task = TaskParts.partition(task, done: 45, allocation: 120, now: now)
        XCTAssertEqual(task.estimateMinutes, 120)
        task.estimateMinutes = 200   // a stale estimate never changes a split's allocation
        XCTAssertEqual(TaskParts.allocatedMinutes(task), 120)
        task.estimateMinutes = 30
        XCTAssertEqual(TaskParts.allocatedMinutes(task), 120)
    }

    func testSplittingAnOwnerTaskKeepsItsUnassignedTime() throws {
        // Owner parts (30m) on a 120m task; Needs more time adds 60m; a partial session then splits it.
        let task = TaskItem(title: "Unit 1", subtasks: [Subtask(title: "Learn", estimateMinutes: 30)], estimateMinutes: 120, now: now)
        let more = TimeCredit.extending(task, by: 60, blocks: [], sessions: [])
        XCTAssertEqual(TaskParts.allocatedMinutes(more), 180)
        XCTAssertEqual(TaskParts.timedMinutes(more), 180, "the new part takes the unassigned time")
        let remaining = try XCTUnwrap(TaskParts.remaining(more))
        let s = session(more, minutes: 20, part: remaining.id)
        let split = try XCTUnwrap(TimeCredit.recordingParts(s, task: more, data: AppData()))
        XCTAssertEqual(TaskParts.allocatedMinutes(split), 180)
        XCTAssertEqual(TaskParts.doneMinutes(split), 20)
    }

    func testReplanMovesOnlyWhatIsLeftOfAnOwnerPartsTask() {
        let task = TaskItem(title: "Unit 1", subtasks: [Subtask(title: "Learn", isDone: true, estimateMinutes: 30, completedAt: now)],
                            estimateMinutes: 120, now: now)
        let b = block(task, minutes: 120)
        let index = TimeCredit.Index(blocks: [b], sessions: [])
        XCTAssertEqual(TimeCredit.remainingSeconds(block: b, task: task, index: index, blocks: [b]), 90 * 60)
    }
}
