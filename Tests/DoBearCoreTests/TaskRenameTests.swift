import XCTest
@testable import DoBearCore

@MainActor final class TaskRenameTests: XCTestCase {
    func testRenamingTaskRenamesItsBlocks() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = DataStore(fileURL: url)
        var task = TaskItem(title: "Old")
        store.upsert(task, in: \.tasks)
        let start = Date()
        store.upsert(Block(title: "Old", taskId: task.id, start: start, end: start.addingTimeInterval(3600)), in: \.blocks)
        store.upsert(Block(title: "Other", start: start, end: start.addingTimeInterval(3600)), in: \.blocks)
        task.title = "New"
        store.upsert(task, in: \.tasks)
        XCTAssertEqual(store.blocks.filter { $0.taskId == task.id }.map(\.title), ["New"])
        XCTAssertTrue(store.blocks.contains { $0.title == "Other" })
    }
}
