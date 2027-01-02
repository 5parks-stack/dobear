import XCTest
@testable import DoBearCore

@MainActor final class DuplicateTaskIdRepairTests: XCTestCase {
    func testLoadGivesDuplicateTasksFreshIdsAndKeepsCompletedOne() throws {
        let shared = UUID()
        let start = Date()
        var open1 = TaskItem(id: shared, title: "Workout")
        open1.habitId = UUID()
        let done = TaskItem(id: shared, title: "Workout", completedAt: start)
        let open2 = TaskItem(id: shared, title: "Workout")
        let other = TaskItem(title: "Other")
        var data = AppData()
        data.tasks = [open1, done, open2, other]
        data.blocks = [Block(title: "Workout", taskId: shared, start: start, end: start.addingTimeInterval(3600))]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try DataStore.encoder.encode(data).write(to: url)

        let store = DataStore(fileURL: url)
        let ids = store.data.tasks.map(\.id)
        XCTAssertEqual(Set(ids).count, 4, "every task has a unique id")
        XCTAssertEqual(store.data.tasks.filter { $0.id == shared }.count, 1)
        XCTAssertNotNil(store.data.tasks.first { $0.id == shared }?.completedAt, "completed instance keeps the id")
        XCTAssertEqual(store.data.tasks.first { $0.title == "Other" }?.id, other.id, "unique tasks untouched")
        XCTAssertEqual(store.blocks.first?.taskId, shared, "blocks keep pointing at the kept task")
    }

    func testRepairIsNoOpWithoutDuplicates() {
        var data = AppData()
        data.tasks = [TaskItem(title: "A"), TaskItem(title: "B")]
        let before = data.tasks
        XCTAssertEqual(DataStore.repairDuplicateTaskIds(&data), 0)
        XCTAssertEqual(data.tasks, before)
    }

    /// Saved dates keep whole seconds: steps added together must still sort first step first after a restart.
    @MainActor func testTasksAddedTogetherKeepTheirOrderAfterARestart() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "store.json"), titles = (1...20).map { "Step \($0)" }
        let store = DataStore(fileURL: url), now = Date()
        store.mutate { d in d.tasks.append(contentsOf: titles.map { TaskItem(title: $0, now: now) }) }
        store.saveNow()
        let again = DataStore(fileURL: url)
        XCTAssertEqual(again.tasks.sorted { $0.createdAt < $1.createdAt }.map(\.title), titles)
        XCTAssertEqual(Set(again.tasks.map(\.createdAt)).count, titles.count)
        XCTAssertTrue(again.tasks.allSatisfy { $0.createdAt <= now })
    }
}
