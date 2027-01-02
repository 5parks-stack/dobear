import XCTest
@testable import DoBearCore

@MainActor final class TaskSyncTests: XCTestCase {
    private func makeStore() -> DataStore {
        DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
    }

    func testDirectMutateRenameAndGoalChangeReachBlocksAndNotes() {
        let store = makeStore()
        let task = TaskItem(title: "Old")
        store.upsert(task, in: \.tasks)
        let start = Date().addingTimeInterval(3600)
        store.upsert(Block(title: "Old", taskId: task.id, start: start, end: start.addingTimeInterval(3600)), in: \.blocks)
        store.mutate { $0.noteList.append(Note(text: "n", taskId: task.id, subjectTitle: "Old")) }
        let goal = UUID()
        store.mutate { d in  // e.g. Reminders pull / coach edit writing tasks directly
            let i = d.tasks.firstIndex { $0.id == task.id }!
            d.tasks[i].title = "New"; d.tasks[i].goalId = goal
        }
        let b = store.blocks.first { $0.taskId == task.id }!
        XCTAssertEqual(b.title, "New")
        XCTAssertEqual(b.goalId, goal)
        XCTAssertEqual(store.notes.first?.subjectTitle, "New")
    }

    func testCompletingTaskDirectlyCompletesBlocksAndUndoing() {
        let store = makeStore()
        let task = TaskItem(title: "T")
        store.upsert(task, in: \.tasks)
        let start = Date()
        store.upsert(Block(title: "T", taskId: task.id, start: start, end: start.addingTimeInterval(3600)), in: \.blocks)
        store.mutate { d in d.tasks[0].completedAt = Date() }
        XCTAssertNotNil(store.blocks[0].completedAt)
        store.mutate { d in d.tasks[0].completedAt = nil }
        XCTAssertNil(store.blocks[0].completedAt)
    }

    func testDeletingTaskRemovesItsOpenBlocksAndKeepsDoneOnes() {
        let store = makeStore()
        let task = TaskItem(title: "T")
        store.upsert(task, in: \.tasks)
        let future = Date().addingTimeInterval(3600), past = Date().addingTimeInterval(-7200)
        store.upsert(Block(title: "T", taskId: task.id, start: future, end: future.addingTimeInterval(3600)), in: \.blocks)
        store.upsert(Block(title: "T", taskId: task.id, start: past, end: past.addingTimeInterval(3600)), in: \.blocks)
        var done = Block(title: "T", taskId: task.id, start: past, end: past.addingTimeInterval(3600)); done.completedAt = past
        store.upsert(done, in: \.blocks)
        store.delete(task.id, in: \.tasks)
        XCTAssertEqual(store.blocks.map(\.id), [done.id])
    }
}
