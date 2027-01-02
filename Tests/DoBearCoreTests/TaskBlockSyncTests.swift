import XCTest
@testable import DoBearCore

final class TaskBlockSyncTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testCompletingTaskCompletesLinkedBlocksAndReopeningReopensThem() {
        let t = TaskItem(title: "Write")
        let b1 = Block(title: "Write", taskId: t.id, start: now, end: now.addingTimeInterval(3600))
        let b2 = Block(title: "Write", taskId: t.id, start: now.addingTimeInterval(7200), end: now.addingTimeInterval(9000))
        let other = Block(title: "Other", start: now, end: now.addingTimeInterval(600))
        var gone = Block(title: "Gone", taskId: t.id, start: now, end: now.addingTimeInterval(600)); gone.deletedAt = now

        let done = TaskRules.setDone(t.id, done: true, tasks: [t], blocks: [b1, b2, other, gone], now: now)
        XCTAssertEqual(done.tasks.map(\.id), [t.id])
        XCTAssertTrue(done.tasks[0].isDone)
        XCTAssertEqual(Set(done.blocks.map(\.id)), [b1.id, b2.id])
        XCTAssertTrue(done.blocks.allSatisfy { $0.completedAt == now })

        let reopened = TaskRules.setDone(t.id, done: false, tasks: done.tasks, blocks: done.blocks, now: now)
        XCTAssertFalse(reopened.tasks[0].isDone)
        XCTAssertTrue(reopened.blocks.allSatisfy { $0.completedAt == nil })
        XCTAssertEqual(reopened.blocks.count, 2)
    }

    func testNoOpWhenAlreadyInStateAndSkippedSiblingsKeepBlocksOpen() {
        var a = TaskItem(title: "A"), b = TaskItem(title: "B")
        (a, b) = TaskRules.linkChoice(a, b)
        let bBlock = Block(title: "B", taskId: b.id, start: now, end: now.addingTimeInterval(600))
        XCTAssertTrue(TaskRules.setDone(a.id, done: false, tasks: [a, b], blocks: [bBlock], now: now).tasks.isEmpty)
        let r = TaskRules.setDone(a.id, done: true, tasks: [a, b], blocks: [bBlock], now: now)
        XCTAssertEqual(r.tasks.count, 2)  // b skipped
        XCTAssertTrue(r.blocks.isEmpty)
    }
}
