import XCTest
@testable import DoBear
import DoBearCore

@MainActor final class ChoiceProgressTests: XCTestCase {
  func testPartialReopenRestoresAlternatives() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("choices-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let store = DataStore(fileURL: url, buildTag: nil)
    let (a, b) = TaskRules.linkChoice(TaskItem(title: "Call"), TaskItem(title: "Write"))
    store.mutate { $0.tasks = [a, b] }
    var seed: UInt64 = 2718
    for step in 0..<40 {
      seed = seed &* 6364136223846793005 &+ 1
      let pick = seed >> 63 == 0 ? a : b
      Actions.setDone(true, task: pick, store: store)
      let closed = store.tasks
      TaskFlow.setProgress(Double(1 + seed % 90) / 100, task: pick, store: store)
      guard store.tasks.allSatisfy({ !$0.isDone && $0.skippedFor == nil }) else {
        return XCTFail("Alternative still skipped at step \(step)")
      }
      let reopened = store.tasks
      store.undo()
      XCTAssertEqual(store.tasks, closed)
      store.redo()
      XCTAssertEqual(store.tasks, reopened)
    }
  }
}
