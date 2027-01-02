import XCTest
@testable import DoBearCore

@MainActor final class ReminderUndoTests: XCTestCase {
    func testUndoAfterFirstSync() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
        let task = TaskItem(title: "Read", estimateMinutes: 30)
        store.mutate(undoable: false) { $0.tasks = [task] }
        store.mutate { $0.tasks[0].estimateMinutes = 60 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        var remote = task
        remote.reminderId = "r"
        let base = ReminderSyncBase(local: task, remote: remote)
        store.mutate(undoable: false) {
            $0.tasks[0].reminderId = "r"
            $0.tasks[0].reminderSyncBase = base
        }
        XCTAssertNil(store.undo())
        XCTAssertEqual(store.task(task.id)?.estimateMinutes, 30)
        XCTAssertEqual(store.task(task.id)?.reminderId, "r")
        XCTAssertEqual(store.task(task.id)?.reminderSyncBase, base)
        let plan = try ReminderMerge.plan(local: store.tasks, now: Date(), review: .init()) {
            [ReminderMerge.Remote(task: remote)]
        }
        XCTAssertEqual(plan.tasks.count, 1)
        XCTAssertNil(store.redo())
        XCTAssertEqual(store.task(task.id)?.reminderId, "r")
        store.flushPendingSaves()
    }
}

extension ReminderUndoTests {
    func testEstimateUndoKeepsLaterReminderEdits() {
        var before = AppData()
        before.tasks = [TaskItem(title: "Read", estimateMinutes: 30, reminderId: "r")]
        var after = before
        after.tasks[0].estimateMinutes = 60
        let step = UndoStep(before: before, after: after)
        var synced = after
        var task = after.tasks[0]
        task.title = "Read chapter two"
        task.notes = "See appendix"
        task.dueDate = Date()
        task.reminderEditTimes = [:]
        task.reminderSyncBase = ReminderSyncBase(local: task, remote: task)
        synced.tasks = [task]
        let undone = step.revert(synced)
        XCTAssertEqual(undone.tasks[0].estimateMinutes, 30)
        for state in [undone, step.reapply(undone)] {
            XCTAssertEqual(ReminderSyncBase.Fields(state.tasks[0]), ReminderSyncBase.Fields(task))
            XCTAssertEqual(state.tasks[0].reminderEditTimes, task.reminderEditTimes)
        }
    }
}
