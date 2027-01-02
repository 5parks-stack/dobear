import XCTest
@testable import DoBearCore

/// Tasks live in one list. Calendar blocks are time slots that point at a task, so a change made anywhere
/// (Tasks, Today, Calendar, Reminders sync, the coach) shows everywhere without a second copy to update.
@MainActor final class OneSourceOfTruthTests: XCTestCase {
    private func store() -> (DataStore, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("onesource-\(UUID()).json")
        return (DataStore(fileURL: url), url)
    }

    func testRenamingOrDeletingATaskUpdatesItsCalendarBlocks() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = TaskItem(title: "Draft essay")
        let start = Date().addingTimeInterval(3600)
        let block = Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(1800))
        store.mutate { $0.tasks = [task]; $0.blocks = [block] }
        store.mutate { $0.tasks[0].title = "Draft essay intro" }
        XCTAssertEqual(store.block(block.id)?.title, "Draft essay intro")
        store.mutate { $0.tasks[0].deletedAt = Date() }
        XCTAssertNil(store.block(block.id), "an upcoming block of a deleted task goes too")
    }

    /// A missed block of a deleted task used to stay on the calendar, where Replan could never move it.
    func testDeletingATaskTakesItsMissedBlocksAndUndoBringsThemBack() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = TaskItem(title: "Workout"), then = Date().addingTimeInterval(-7200)
        func block() -> Block { Block(title: task.title, taskId: task.id, start: then, end: then.addingTimeInterval(1800)) }
        let missed = block(), worked = block(), blink = block()
        var done = block(); done.completedAt = then
        store.mutate {
            $0.tasks = [task]; $0.blocks = [missed, worked, blink, done]
            func session(_ b: Block, _ seconds: Double) -> FocusSession {
                var s = FocusSession(title: "Workout", blockId: b.id, start: then, plannedMinutes: 30)
                s.end = then.addingTimeInterval(seconds); return s
            }
            $0.sessions = [session(worked, 900), session(blink, 1)]
        }
        store.delete(task.id, in: \.tasks)
        XCTAssertNil(store.block(missed.id))
        XCTAssertNil(store.block(blink.id), "a session of a second is not work")
        XCTAssertNotNil(store.block(worked.id), "time worked stays as history")
        XCTAssertNotNil(store.block(done.id))
        store.mutate { $0.tasks[0].deletedAt = nil }
        XCTAssertNotNil(store.block(missed.id))

        // A file saved before this: the leftover goes when it is opened.
        var data = store.data
        data.tasks[0].deletedAt = Date().addingTimeInterval(-3600)
        try? DataStore.encoder.encode(data).write(to: url)
        let next = DataStore(fileURL: url)
        XCTAssertNil(next.block(missed.id)); XCTAssertNotNil(next.block(worked.id)); XCTAssertNotNil(next.block(done.id))
    }

    func testCompletingATaskCompletesItsOpenBlocks() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = TaskItem(title: "Read chapter")
        let start = Date().addingTimeInterval(3600)
        let block = Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(1800))
        store.mutate { $0.tasks = [task]; $0.blocks = [block] }
        store.mutate { $0.tasks[0].completedAt = Date() }
        XCTAssertNotNil(store.data.blocks.first { $0.id == block.id }?.completedAt)
    }
}

extension OneSourceOfTruthTests {
    func testDeletingGoalRemovesOnlyItsOpenGoalTime() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let goal = Goal(title: "Practice")
        let task = TaskItem(title: "Piece", goalId: goal.id)
        let start = Date().addingTimeInterval(-7200)
        let missed = Block(title: goal.title, goalId: goal.id, start: start, end: start.addingTimeInterval(600))
        var done = missed
        done.id = UUID()
        done.completedAt = start
        var linked = missed
        linked.id = UUID()
        linked.taskId = task.id
        store.mutate { $0.goals = [goal]; $0.tasks = [task]; $0.blocks = [missed, done, linked] }
        store.delete(goal.id, in: \.goals)
        XCTAssertEqual(store.blocks.map(\.id), [done.id, linked.id])
        store.undo()
        XCTAssertEqual(store.blocks.map(\.id), [missed.id, done.id, linked.id])
    }
}

extension OneSourceOfTruthTests {
    /// Deleting a task ends its focus session. Undo brings the task back, not a session with no timer behind it.
    func testUndoNeverRestartsEndedFocus() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = TaskItem(title: "Report"), began = Date().addingTimeInterval(-600)
        let session = FocusSession(title: "Report", taskId: task.id, start: began, plannedMinutes: 30)
        store.mutate(undoable: false) { $0.tasks = [task]; $0.sessions = [session] }
        let ended = began.addingTimeInterval(300)
        store.mutate { $0.tasks[0].deletedAt = ended; $0.sessions[0].end = ended }
        store.undo()
        XCTAssertNil(store.tasks.first { $0.id == task.id }?.deletedAt)
        XCTAssertEqual(store.data.sessions.first?.end, ended)
    }

    func testRestoringTaskDoesNotReviveAnEarlierBlockDeletion() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        let task = TaskItem(title: "Report")
        let kept = Block(title: task.title, taskId: task.id, start: now, end: now.addingTimeInterval(600))
        var removed = kept
        removed.id = UUID()
        removed.deletedAt = now.addingTimeInterval(-1)
        store.mutate { $0.tasks = [task]; $0.blocks = [removed, kept] }
        store.mutate { $0.tasks[0].deletedAt = now }
        store.mutate { $0.tasks[0].deletedAt = nil }
        XCTAssertEqual(store.blocks.map(\.id), [kept.id])
    }
}
