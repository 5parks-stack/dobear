import Foundation
import XCTest
@testable import DoBearCore

final class PartReminderSyncTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func remote(_ title: String, id: String, owner: UUID? = nil, done: Bool = false) -> ReminderMerge.Remote {
        let task = TaskItem(title: title, completedAt: done ? now : nil,
                            reminderId: id, now: now)
        return ReminderMerge.Remote(task: task, owner: owner)
    }

    private func prepare(_ task: TaskItem, remote: [ReminderMerge.Remote]) throws -> (PartReminderSync, ReminderMerge.Plan) {
        let projection = PartReminderSync(tasks: [task], remote: remote)
        var plan = try ReminderMerge.plan(local: projection.outbound, now: now) { remote }
        projection.reconcile(&plan, remote: remote, now: now, writable: true)
        return (projection, plan)
    }

    func testRemovingUserPartsSectionSticksAcrossSync() throws {
        var task = TaskItem(title: "Repair", notes: "Shop\n\nParts\nTwo screws",
                            subtasks: [Subtask(title: "Fit")], reminderId: "parent", now: now)
        let sent = PartReminderSync(tasks: [task], remote: []).outbound[0]
        task.reminderSyncBase = ReminderSyncBase(local: sent, remote: sent)
        task.notes = "Shop"
        let (projection, plan) = try prepare(task, remote: [.init(task: sent, owner: task.id)])
        XCTAssertEqual(projection.collapse(plan.tasks, now: now)[0].notes, "Shop")
    }

    func testMatchingPartReminderRelinksAndIsNeverImportedAsATask() throws {
        let old = now.addingTimeInterval(-60)
        var done = Subtask(title: "Done so far", isDone: true, estimateMinutes: 30, completedAt: old)
        done.progressRole = .doneSoFar
        let remaining = Subtask(title: "Remaining", estimateMinutes: 30)
        let task = TaskItem(title: "Essay", notes: "Keep my notes", subtasks: [done, remaining], now: old)
        let (projection, plan) = try prepare(task, remote: [remote("Essay › Remaining", id: "part-link")])
        XCTAssertEqual(projection.outbound.map(\.id), [task.id, remaining.id])
        XCTAssertTrue(projection.outbound[0].notes.contains("✓ Done so far\n○ Remaining"))
        XCTAssertFalse(plan.writes.contains(1))
        let result = projection.collapse(plan.tasks, now: now)
        XCTAssertEqual(result.map(\.id), [task.id])
        XCTAssertEqual(result[0].notes, task.notes)
        XCTAssertEqual(result[0].subtasks.last?.reminderId, "part-link")
    }

    func testLastPartTicksParentInTheSamePass() throws {
        let old = now.addingTimeInterval(-60)
        var part = Subtask(title: "Remaining", estimateMinutes: 30)
        part.reminderId = "part"
        let task = TaskItem(title: "Essay", subtasks: [part], reminderId: "parent", now: old)
        let rows = [remote("Essay", id: "parent", owner: task.id),
                    remote("Essay › Remaining", id: "part", owner: part.id, done: true)]
        let (projection, plan) = try prepare(task, remote: rows)
        XCTAssertTrue(plan.tasks[0].isDone)
        XCTAssertTrue(plan.writes.contains(0))
        XCTAssertTrue(plan.tasks[0].notes.contains("✓ Remaining"))
        let result = projection.collapse(plan.tasks, now: now)[0]
        XCTAssertTrue(result.subtasks[0].isDone)
        XCTAssertTrue(result.isDone)
    }

    func testParentTickCompletesLinkedPartsWithoutCreatingDoneReminders() throws {
        var linked = Subtask(title: "A")
        linked.reminderId = "linked"
        let new = Subtask(title: "B")
        let task = TaskItem(title: "Essay", subtasks: [linked, new], reminderId: "parent", now: now.addingTimeInterval(-60))
        let rows = [remote("Essay", id: "parent", owner: task.id, done: true),
                    remote("Essay › A", id: "linked", owner: linked.id)]
        let (projection, plan) = try prepare(task, remote: rows)
        XCTAssertTrue(plan.tasks[1].isDone)
        XCTAssertTrue(plan.writes.contains(1))
        XCTAssertFalse(plan.writes.contains(2))
        XCTAssertTrue(projection.collapse(plan.tasks, now: now)[0].subtasks.allSatisfy(\.isDone))
    }

    /// Final review: legacy done tasks often have open checklist items. A quiet sync must not reopen them,
    /// untick their done items, or create open reminders for them.
    func testDoneParentWithOpenLegacyItemsStaysDoneAndCreatesNoReminders() throws {
        let old = now.addingTimeInterval(-3600)
        let ticked = Subtask(title: "Plan", isDone: true)
        let open = Subtask(title: "Book")
        let task = TaskItem(title: "Trip", subtasks: [ticked, open], completedAt: old, reminderId: "parent", now: old)
        let rows = [remote("Trip", id: "parent", owner: task.id, done: true)]
        let (projection, plan) = try prepare(task, remote: rows)
        XCTAssertEqual(projection.outbound.map(\.id), [task.id])
        XCTAssertTrue(plan.tasks[0].isDone)
        let result = projection.collapse(plan.tasks, now: now)
        XCTAssertEqual(result.count, 1)
        XCTAssertTrue(result[0].isDone)
        XCTAssertEqual(result[0].subtasks.map(\.isDone), [true, false])
    }

    func testPartDeleteBatchSharesConfirmationCap() throws {
        let old = now.addingTimeInterval(-60)
        var task = TaskItem(title: "Essay", reminderId: "parent", now: old)
        task.removedReminderParts = (0..<5).map { index in
            var part = Subtask(title: "Part \(index)")
            part.reminderId = "part-\(index)"
            part.reminderDeletedAt = now
            return part
        }
        let rows = [remote("Essay", id: "parent", owner: task.id)] + task.removedReminderParts!.map {
            remote("Essay › " + $0.title, id: $0.reminderId!, owner: $0.id)
        }
        let projection = PartReminderSync(tasks: [task], remote: rows)
        let held = try ReminderMerge.plan(local: projection.outbound, now: now) { rows }
        XCTAssertTrue(held.deletes.isEmpty)
        XCTAssertEqual(held.review.pending.count, 5)
        var approved = held.review
        approved.resolve(allow: true)
        let pass = try ReminderMerge.plan(local: projection.outbound, now: now, review: approved) { rows }
        XCTAssertEqual(pass.deletes.count, 5)
        XCTAssertFalse(pass.deletes.contains("parent"))
    }

    func testEmptyFetchWithLinkedPartSuspendsTheWholePass() throws {
        var part = Subtask(title: "A")
        part.reminderId = "part"
        let task = TaskItem(title: "Essay", subtasks: [part])
        let projection = PartReminderSync(tasks: [task], remote: [])
        let plan = try ReminderMerge.plan(local: projection.outbound, now: now) { [] }
        XCTAssertTrue(plan.writes.isEmpty)
        XCTAssertTrue(plan.deletes.isEmpty)
        XCTAssertEqual(plan.tasks.count, 2)
        XCTAssertFalse(plan.tasks[1].isDeleted)
    }

    func testPrivatePartsNeverLinkOrWrite() throws {
        let task = TaskItem(title: "Private", notes: "Local", subtasks: [Subtask(title: "Secret")], isPrivate: true)
        let (projection, plan) = try prepare(task, remote: [])
        XCTAssertTrue(plan.writes.isEmpty)
        XCTAssertEqual(projection.collapse(plan.tasks, now: now), [task])
    }
}

extension PartReminderSyncTests {
    func testCompletedPartRecoversItsMarkerAfterInterruptedFirstSave() throws {
        var part = Subtask(title: "Book")
        TaskParts.setDone(&part, true, now: now)
        let task = TaskItem(title: "Trip", subtasks: [part], completedAt: now, now: now - 60)
        let row = remote("Trip › Book", id: "part", owner: part.id, done: true)
        let (projection, plan) = try prepare(task, remote: [row])
        let merged = projection.collapse(plan.tasks, now: now)
        XCTAssertEqual(merged.map(\.id), [task.id])
        XCTAssertEqual(merged[0].subtasks[0].reminderId, "part")
        XCTAssertTrue(merged[0].isDone)
        XCTAssertFalse(plan.writes.contains(1))
    }
}
