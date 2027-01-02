import XCTest
@testable import DoBearCore

final class ReminderRecoveryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1800000000)

    func testReopeningFirstPartDoesNotReopenLastPartDuringCollapse() throws {
        let old = now.addingTimeInterval(-60)
        var a = Subtask(title: "A", isDone: true, completedAt: old)
        var b = Subtask(title: "B", isDone: true, completedAt: old)
        a.reminderId = "a"
        b.reminderId = "b"
        let parent = TaskItem(title: "Trip", subtasks: [a,b], completedAt: old, reminderId: "p", now: old)
        let rows = [
            ReminderMerge.Remote(task: TaskItem(title: "Trip", completedAt: old, reminderId: "p", now: old)),
            .init(task: TaskItem(title: "Trip › A", reminderId: "a", now: now)),
            .init(task: TaskItem(title: "Trip › B", completedAt: old, reminderId: "b", now: old))
        ]
        let parts = PartReminderSync(tasks: [parent], remote: rows)
        var plan = try ReminderMerge.plan(local: parts.outbound, now: now) { rows }
        parts.reconcile(&plan, remote: rows, now: now, writable: true)
        let result = parts.collapse(plan.tasks, now: now)[0]
        XCTAssertEqual(result.subtasks.map(\.isDone), [false,true])
        XCTAssertFalse(result.isDone)
    }

    func testParentTickCannotRecreatePartsMissingFromSelectedList() throws {
        var part = Subtask(title: "A")
        part.reminderId = "outside"
        let parent = TaskItem(title: "Trip", subtasks: [part], reminderId: "p", now: now.addingTimeInterval(-60))
        let rows = [ReminderMerge.Remote(task: TaskItem(title: "Trip", completedAt: now, reminderId: "p", now: now))]
        let parts = PartReminderSync(tasks: [parent], remote: rows)
        var plan = try ReminderMerge.plan(local: parts.outbound, now: now, existsOutsideList: { _ in true }) { rows }
        parts.reconcile(&plan, remote: rows, now: now, writable: true)
        XCTAssertFalse(plan.writes.contains(1))
        let result = parts.collapse(plan.tasks, now: now)[0]
        XCTAssertTrue(result.subtasks[0].isDone)
        XCTAssertEqual(result.subtasks[0].reminderId, "outside")
    }

    func testUndoAfterCommitRecreatesOnlyDeletedLinks() throws {
        var part = Subtask(title: "A")
        part.reminderId = "a"
        let original = TaskItem(title: "Trip", subtasks: [part], reminderId: "p", now: now)
        var deleted = original
        deleted.deletedAt = now
        let rows = [ReminderMerge.Remote(task: original),
                    .init(task: TaskItem(title: "Trip › A", reminderId: "a", now: now))]
        let parts = PartReminderSync(tasks: [deleted], remote: rows)
        let plan = try ReminderMerge.plan(local: parts.outbound, now: now) { rows }
        XCTAssertEqual(plan.deletes, ["p", "a"])
        var history = ReminderDeletionHistory()
        XCTAssertEqual(history.unlinkDeleted([original], list: "one"), [original])
        history.committed(plan.deletes, outbound: parts.outbound, remote: rows, list: "one")
        XCTAssertEqual(history.unlinkDeleted([original], list: "two"), [original])
        let restored = history.unlinkDeleted([original], list: "one")
        let retry = PartReminderSync(tasks: restored, remote: [])
        XCTAssertFalse(retry.suspendsSync(remote: []))
        XCTAssertEqual(try ReminderMerge.plan(local: retry.outbound, now: now) { [] }.writes, [0, 1])
        let unrelated = ReminderMerge.Remote(task: TaskItem(title: "Other", reminderId: "other"))
        let next = try ReminderMerge.plan(local: retry.outbound, now: now) { [unrelated] }
        XCTAssertFalse(next.tasks[0].isDeleted)
        XCTAssertEqual(next.writes, [0, 1])
    }

    func testEmptySnapshotSuspendsLinkedPartAndPreservesReview() throws {
        var part = Subtask(title: "A")
        part.reminderId = "a"
        let task = TaskItem(title: "Trip", subtasks: [part])
        let parts = PartReminderSync(tasks: [task], remote: [])
        XCTAssertTrue(parts.suspendsSync(remote: []))
        var review = SyncDeletionReview()
        _ = review.allowed(["a", "b", "c", "d"], linkedCount: 4)
        var plan = try ReminderMerge.plan(local: parts.outbound, now: now, review: review) { [] }
        parts.reconcile(&plan, remote: [], now: now, writable: true)
        XCTAssertEqual(plan.tasks, parts.outbound)
        XCTAssertEqual(plan.review.pending, review.pending)
        XCTAssertTrue(plan.writes.isEmpty)
        XCTAssertTrue(plan.deletes.isEmpty)
    }
}

extension ReminderRecoveryTests {
    func testCopiedOwnerMarkerNeverStealsAnAlreadyLinkedReminder() throws {
        let original = TaskItem(title: "Original", reminderId: "one", now: now - 60)
        let duplicate = TaskItem(title: "Copy", reminderId: "two", now: now)
        let first = ReminderMerge.Remote(task: original, owner: original.id)
        let copy = ReminderMerge.Remote(task: duplicate, owner: original.id)
        for rows in [[first, copy], [copy, first]] {
            let imported = try ReminderMerge.plan(local: [original], now: now) { rows }
            XCTAssertEqual(imported.tasks.compactMap(\.reminderId), ["one", "two"])
            let next = try ReminderMerge.plan(local: imported.tasks, now: now + 10) { [copy] }
            XCTAssertEqual(next.tasks.filter { !$0.isDeleted }.compactMap(\.reminderId), ["two"])
            XCTAssertTrue(next.tasks[0].isDeleted)
        }
        let recovered = try ReminderMerge.plan(local: [original], now: now) { [copy] }
        XCTAssertEqual(recovered.tasks.map(\.id), [original.id])
        XCTAssertEqual(recovered.tasks[0].reminderId, "two")
    }
}
