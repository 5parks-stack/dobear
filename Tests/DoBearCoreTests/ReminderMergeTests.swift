import XCTest
@testable import DoBearCore

final class ReminderMergeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func linked(_ id: String, completedAt: Date? = nil) -> TaskItem {
        var task = TaskItem(title: "Original", completedAt: completedAt, reminderId: id, now: t0)
        task.reminderSyncBase = ReminderSyncBase(local: task, remote: task)
        return task
    }

    private func pass(_ local: [TaskItem], _ remote: [TaskItem], review: SyncDeletionReview = .init()) throws
        -> ReminderMerge.Plan
    {
        try ReminderMerge.plan(local: local, now: t0 + 120, review: review) {
            remote.map { ReminderMerge.Remote(task: $0) }
        }
    }

    func testEmptyFetchWithLinkedTasksSuppressesDeletions() throws {
        var tombstone = linked("b")
        tombstone.deletedAt = t0 + 20
        let tasks = [linked("a"), tombstone, TaskItem(title: "New", now: t0)]
        let result = try pass(tasks, [])
        XCTAssertEqual(result.tasks, tasks)
        XCTAssertTrue(result.deletes.isEmpty)
        XCTAssertTrue(result.writes.isEmpty)
        XCTAssertTrue(result.review.pending.isEmpty)
    }

    func testFailedFetchDoesNotProduceAnyWritesOrTombstones() {
        enum FetchError: Error { case unavailable }
        XCTAssertThrowsError(try ReminderMerge.plan(local: [linked("a")], now: t0 + 120) {
            throw FetchError.unavailable
        }) {
            XCTAssertEqual($0 as? FetchError, .unavailable)
        }
    }

    func testCombinedDeletesAboveCapAreHeldWhileEditsApplyAndExactApprovalReleasesThem() throws {
        var tasks = (0..<6).map { linked("r\($0)") }
        var changed = tasks[0]
        changed.title = "Renamed in Reminders"
        changed.updatedAt = t0 + 1
        let remote = [changed, tasks[1], tasks[2]]
        tasks[1].deletedAt = t0 + 20
        let held = try pass(tasks, remote)
        XCTAssertEqual(held.tasks[0].title, changed.title)
        XCTAssertEqual(held.tasks.filter(\.isDeleted).map(\.id), [tasks[1].id])
        XCTAssertTrue(held.deletes.isEmpty)
        XCTAssertEqual(held.review.pending.count, 4)

        var review = held.review
        review.resolve(allow: true)
        let allowed = try pass(held.tasks, remote, review: review)
        XCTAssertEqual(allowed.tasks.filter(\.isDeleted).count, 4)
        XCTAssertEqual(allowed.deletes, ["r1"])
        XCTAssertTrue(allowed.review.pending.isEmpty)
    }

    func testSkipKeepsCandidatesFromBeingDeletedWhenBatchShrinks() throws {
        let tasks = (0..<6).map { linked("r\($0)") }
        let held = try pass(tasks, Array(tasks.prefix(2)))
        var review = held.review
        review.resolve(allow: false)
        let skipped = try pass(tasks, Array(tasks.prefix(5)), review: review)
        XCTAssertEqual(skipped.tasks, tasks)
        XCTAssertTrue(skipped.deletes.isEmpty)
        XCTAssertTrue(skipped.review.pending.isEmpty)
    }

    func testDeletesUnderCapApplyInBothDirections() throws {
        var tasks = [linked("a"), linked("b"), linked("c")]
        let remote = Array(tasks.suffix(2))
        tasks[1].deletedAt = t0 + 20
        let result = try pass(tasks, remote)
        XCTAssertNotNil(result.tasks[0].deletedAt)
        XCTAssertEqual(result.deletes, ["b"])
        XCTAssertTrue(result.review.pending.isEmpty)
    }

    func testLocalCompletionAndRemoteEditsAllSurvive() throws {
        let original = linked("a")
        var local = original
        local.completedAt = t0 + 10
        local.reminderEditTimes[.completedAt] = t0 + 10
        var remote = original
        remote.title = "Remote title"
        remote.notes = "Remote notes"
        remote.dueDate = t0 + 3600
        remote.updatedAt = t0 + 30
        let result = try pass([local], [remote])
        XCTAssertEqual(result.tasks[0].completedAt, t0 + 10)
        XCTAssertEqual(result.tasks[0].title, remote.title)
        XCTAssertEqual(result.tasks[0].notes, remote.notes)
        XCTAssertEqual(result.tasks[0].dueDate, remote.dueDate)
        XCTAssertEqual(result.writes, [0])
    }

    func testCompletionConflictUsesClickTimesEvenWhenAnotherEditIsLater() throws {
        let original = linked("a", completedAt: t0)
        var local = original
        local.completedAt = nil
        local.reminderEditTimes[.completedAt] = t0 + 30
        local.updatedAt = t0 + 90
        var remote = original
        remote.completedAt = t0 + 20
        remote.updatedAt = t0 + 100 // unrelated Reminders edit after the completion
        XCTAssertNil(try pass([local], [remote]).tasks[0].completedAt)
        remote.completedAt = t0 + 40
        XCTAssertEqual(try pass([local], [remote]).tasks[0].completedAt, t0 + 40)
    }

    func testTitleConflictUsesFieldEditTimeAndRetainsIndependentNoteEdit() throws {
        let original = linked("a")
        var local = original
        local.title = "Mine"
        local.notes = "My notes"
        local.reminderEditTimes = [.title: t0 + 10, .notes: t0 + 30]
        local.updatedAt = t0 + 30
        var remote = original
        remote.title = "Theirs"
        remote.updatedAt = t0 + 20
        let merged = try pass([local], [remote]).tasks[0]
        XCTAssertEqual(merged.title, "Theirs")
        XCTAssertEqual(merged.notes, "My notes")
        local.reminderEditTimes[.title] = t0 + 25
        XCTAssertEqual(try pass([local], [remote]).tasks[0].title, "Mine")
    }

    func testPreviouslyDeletedLinksDoNotInflateTheCap() throws {
        let live = (0..<5).map { linked("live-\($0)") }
        let old = (0..<100).map { index in
            var task = linked("old-\(index)")
            task.deletedAt = t0 + 20
            return task
        }

        let result = try pass(live + old, [live[0]])
        XCTAssertEqual(result.review.pending.count, 4)
        XCTAssertTrue(result.tasks.prefix(5).allSatisfy { !$0.isDeleted })
    }

    func testLinkInAnotherListIsNotTombstoned() throws {
        let moved = linked("moved")
        let present = linked("present")
        let result = try ReminderMerge.plan(local: [moved, present], now: t0 + 120,
                                            existsOutsideList: { $0 == "moved" }) {
            [ReminderMerge.Remote(task: present)]
        }
        XCTAssertEqual(result.tasks, [moved, present])
        XCTAssertTrue(result.deletes.isEmpty)
    }

    func testApplyingSyncResultKeepsEditsMadeWhileFetchWasRunning() throws {
        let original = linked("a")
        var remote = original
        remote.title = "In Reminders"
        remote.notes = "Remote notes"
        remote.updatedAt = t0 + 30
        let synced = try pass([original], [remote]).tasks[0]
        var edited = original
        edited.title = "Typed while fetching"
        edited.reminderEditTimes[.title] = t0 + 20

        let applied = ReminderMerge.applying(synced, to: edited, since: original)
        XCTAssertEqual(applied.title, edited.title)
        XCTAssertEqual(applied.notes, remote.notes)
        XCTAssertEqual(applied.reminderSyncBase, synced.reminderSyncBase)
        XCTAssertEqual(try pass([applied], [remote]).writes, [0])
    }

    func testChangedCandidatesRequireFreshApproval() throws {
        let tasks = (0..<7).map { linked("r\($0)") }
        let held = try pass(tasks, Array(tasks.prefix(3)))
        var review = held.review
        review.resolve(allow: true)
        let rechecked = try pass(tasks, Array(tasks.suffix(3)), review: review)
        XCTAssertEqual(rechecked.review.pending.count, 4)
        XCTAssertTrue(rechecked.tasks.allSatisfy { !$0.isDeleted })
    }
}

extension ReminderMergeTests {
    func testReadOnlyPassDoesNotAcknowledgeUnwrittenChanges() throws {
        var local = linked("a")
        local.title = "Edited while offline"
        local.updatedAt = t0 + 20
        var remote = linked("a")
        remote.notes = "From the phone"
        remote.updatedAt = t0 + 30
        let held = try ReminderMerge.plan(local: [local], now: t0 + 40, writable: false) { [.init(task: remote)] }
        XCTAssertTrue(held.writes.isEmpty)
        XCTAssertEqual(held.tasks[0].notes, remote.notes)
        XCTAssertEqual(held.tasks[0].title, local.title)
        let retry = try pass(held.tasks, [remote])
        XCTAssertEqual(retry.writes, [0])
        XCTAssertEqual(retry.tasks[0].title, local.title)
        XCTAssertEqual(retry.tasks[0].notes, remote.notes)
    }
}
