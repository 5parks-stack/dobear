import XCTest
import DoBearCore
import DoBearPlanner

final class RepeatedMoveTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 4 * 86400)
    private func at(_ h: Int) -> Date { now.addingTimeInterval(Double(h * 3600)) }

    private func fixture() -> (PlanningInput, ChangeSet) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let task = TaskItem(title: "Write", estimateMinutes: 120)
        var old = Block(title: task.title, taskId: task.id, start: at(9), end: at(11), calendarEventId: "mirror")
        old.moveCount = 2
        var next = old
        next.start = at(11)
        next.end = at(13)
        let op = ChangeOp(kind: .move, before: old, after: next, reason: "Replan")
        let input = PlanningInput(interval: DateInterval(start: now, end: at(168)), now: now,
                                  calendar: cal, tasks: [task], blocks: [old])
        return (input, ChangeSet(source: .rule, title: "Review", ops: [op]))
    }

    func testOnlyAppliedStartChangesCount() {
        var (input, plan) = fixture()
        func options() -> RepeatedMove? { RepeatedMove.options(for: plan.ops[0], in: plan, input: input) }
        XCTAssertEqual(options()?.count, 2)
        input.blocks[0].moveCount = 1
        XCTAssertNil(options())
        input.blocks[0].moveCount = nil
        XCTAssertNil(options())
        input.blocks[0].moveCount = 3
        plan.ops[0].kind = .edit
        XCTAssertNil(options())
        plan.ops[0].kind = .move
        plan.ops[0].after = plan.ops[0].before
        XCTAssertNil(options())
    }

    func testStaleAndIneligibleMoves() {
        var (input, plan) = fixture()
        func options() -> RepeatedMove? { RepeatedMove.options(for: plan.ops[0], in: plan, input: input) }
        input.blocks[0].start = at(8)
        XCTAssertNil(options())
        input.blocks[0].start = at(9)
        input.tasks[0].completedAt = now
        XCTAssertNil(options())
        input.tasks[0].completedAt = nil
        input.blocks.append(Block(title: "Protected", kind: .protected, start: at(8), end: at(12)))
        XCTAssertNil(options())
        input.blocks.removeLast()
        plan.source = .ai
        XCTAssertNil(options())
    }

    func testAlternativesPreserveDurationAndRespectConflicts() throws {
        var (input, plan) = fixture()
        input.events = [ExternalEvent(id: "e", calendarId: "c", calendarTitle: "", title: "",
                                      start: at(13), end: at(15), isAllDay: false, isPrivate: false)]
        let options = try XCTUnwrap(RepeatedMove.options(for: plan.ops[0], in: plan, input: input))
        XCTAssertEqual(options.betterTime.count, 1)
        XCTAssertEqual(options.split.count, 2)
        for ops in [options.betterTime, options.split] {
            XCTAssertEqual(ops.first?.id, plan.ops.first?.id)
            plan.ops = ops
            let checked = BlockLength.enforce(plan, tasks: input.tasks).ops
            XCTAssertEqual(checked.compactMap(\.after).reduce(0) { $0 + $1.minutes }, 120)
            XCTAssertTrue(checked.allSatisfy { $0.after!.start >= at(15) })
            XCTAssertTrue(ChangeSetAcceptance.evaluate(checked, source: .rule, blocks: input.blocks, events: input.events).skipped.isEmpty)
        }
        XCTAssertNil(options.split.last?.after?.calendarEventId)
        XCTAssertNil(options.split.last?.after?.moveCount)
        XCTAssertNotEqual(options.split.last?.after?.id, input.blocks.first?.id)
    }

    func testKeepWholeAndDeadline() throws {
        var (input, plan) = fixture()
        input.tasks[0].keepWhole = true
        let options = try XCTUnwrap(RepeatedMove.options(for: plan.ops[0], in: plan, input: input))
        XCTAssertTrue(options.split.isEmpty)
        XCTAssertFalse(options.betterTime.isEmpty)
        input.tasks[0].dueDate = at(13)
        let full = try XCTUnwrap(RepeatedMove.options(for: plan.ops[0], in: plan, input: input))
        XCTAssertTrue(full.betterTime.isEmpty)
    }

    @MainActor func testSplitIsOneUndoAndOnlyAppliedMoveIncrementsCount() throws {
        let (input, plan) = fixture()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("repeated-move-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        store.mutate(undoable: false) { data in
            data.tasks = input.tasks
            data.blocks = input.blocks
        }
        let options = try XCTUnwrap(RepeatedMove.options(for: plan.ops[0], in: plan, input: input))
        var draft = plan
        draft.ops = options.split
        XCTAssertEqual(store.blocks, input.blocks)
        let check = ChangeSetAcceptance.evaluate(draft.ops, source: .rule, blocks: store.blocks,
                                                 events: [], data: store.data)
        XCTAssertEqual(check.accepted.count, 2)
        store.apply(draft, only: check.acceptedIds)
        XCTAssertEqual(store.blocks.count, 2)
        XCTAssertEqual(store.blocks.first?.moveCount, 3)
        XCTAssertEqual(store.blocks.reduce(0) { $0 + $1.minutes }, 120)
        store.undo()
        // This block is in Apple Calendar, so undoing its move counts as a new edit and only that time differs.
        XCTAssertEqual(store.blocks.map { b in var b = b; b.updatedAt = input.blocks[0].updatedAt; return b }, input.blocks)
        XCTAssertFalse(store.canUndo)
    }
}
