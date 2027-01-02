import XCTest
@testable import DoBearCore

/// Owner rule: "A 2-hour task must stay 2 hours, not 5 minutes." Rule and coach change sets never change a block's length.
@MainActor final class BlockLengthTests: XCTestCase {
    let t0 = Date(timeIntervalSinceReferenceDate: 820_000_000)
    func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    func testCoachAddForTwoHourTaskIsNotFiveMinutes() {
        let task = TaskItem(title: "Introductory Astronomy", estimateMinutes: 120)
        let short = Block(title: task.title, taskId: task.id, start: at(0), end: at(5))
        let cs = ChangeSet(source: .ai, title: "Coach", ops: [ChangeOp(kind: .add, before: nil, after: short, reason: "Fits")])
        XCTAssertEqual(BlockLength.enforce(cs, tasks: [task]).ops[0].after?.minutes, 120)
        // Partly done: the remaining minutes.
        var half = task; half.progress = 0.5
        XCTAssertEqual(BlockLength.enforce(cs, tasks: [half]).ops[0].after?.minutes, 60)
    }

    func testRuleMoveKeepsLengthUnlessOwnerAsked() {
        let task = TaskItem(title: "Astronomy Units 1–2", estimateMinutes: 120)
        let before = Block(title: task.title, taskId: task.id, start: at(0), end: at(120))
        var after = before; after.start = at(60)   // start moved, end left behind: the 16:00–18:00 → 17:00–18:00 shrink
        var op = ChangeOp(kind: .move, before: before, after: after, reason: "Replan")
        let fixed = BlockLength.enforce(ChangeSet(source: .rule, title: "Replan", ops: [op]), tasks: [task])
        XCTAssertEqual(fixed.ops[0].after?.start, at(60))
        XCTAssertEqual(fixed.ops[0].after?.minutes, 120)
        op.resizeAllowed = true
        XCTAssertEqual(BlockLength.enforce(ChangeSet(source: .ai, title: "Chat", ops: [op]), tasks: [task]).ops[0].after?.minutes, 60)
        // The owner's own edits are never touched.
        XCTAssertEqual(BlockLength.enforce(ChangeSet(source: .user, title: "Resize", ops: [ChangeOp(kind: .edit, before: before, after: after, reason: "")]), tasks: [task]).ops[0].after?.minutes, 60)
    }

    func testStoreApplyBackstop() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("blocklength-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        let task = TaskItem(title: "Garden", estimateMinutes: 120)
        let block = Block(title: task.title, taskId: task.id, start: at(0), end: at(120))
        store.mutate { $0.tasks = [task]; $0.blocks = [block] }
        var moved = block; moved.start = at(180); moved.end = at(185)
        store.apply(ChangeSet(source: .ai, title: "Coach", ops: [ChangeOp(kind: .move, before: block, after: moved, reason: "")]))
        XCTAssertEqual(store.data.blocks[0].start, at(180))
        XCTAssertEqual(store.data.blocks[0].minutes, 120)
        let add = Block(title: task.title, taskId: task.id, start: at(300), end: at(305))
        store.propose(ChangeSet(source: .rule, title: "Plan", ops: [ChangeOp(kind: .add, before: nil, after: add, reason: "")]))
        XCTAssertEqual(store.pendingChangeSet?.ops.first?.after?.minutes, 120)
    }

    func testExplicitMinutes() {
        XCTAssertEqual(BlockLength.explicitMinutes(in: "make it 30 min"), [30])
        XCTAssertEqual(BlockLength.explicitMinutes(in: "Give it 1.5 hours"), [90])
        XCTAssertEqual(BlockLength.explicitMinutes(in: "2h please"), [120])
        XCTAssertEqual(BlockLength.explicitMinutes(in: "i need 2 more hrs for the lab report"), [120])
        XCTAssertEqual(BlockLength.explicitMinutes(in: "two more hours"), [120])
        XCTAssertEqual(BlockLength.explicitMinutes(in: "give it 15 extra minutes"), [15])
        XCTAssertEqual(BlockLength.explicitMinutes(in: "it needs another hour"), [60])
        XCTAssertEqual(BlockLength.explicitMinutes(in: "make it 1h30"), [90])
        XCTAssertTrue(BlockLength.explicitMinutes(in: "1 hour 30 min").contains(90))
        XCTAssertTrue(BlockLength.explicitMinutes(in: "an hour and a half").contains(90))
        XCTAssertTrue(BlockLength.explicitMinutes(in: "one more thing at 3").isEmpty)
        XCTAssertEqual(BlockLength.explicitMinutes(in: "half an hour is enough"), [30])
        XCTAssertTrue(BlockLength.explicitMinutes(in: "move it to tomorrow, 3 more things").isEmpty)
    }
}
