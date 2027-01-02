import DoBearCore
import XCTest

@testable import DoBearAI

final class QAFixesNumbersAITests: XCTestCase {
  /// Item 21: "New: Gym, Gym, Gym" was the tasks habits make for themselves.
  func testWhatsChangedLeavesOutHabitTasks() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000), since = now.addingTimeInterval(-3600), made = now.addingTimeInterval(-600)
    var d = AppData()
    let mine = TaskItem(title: "Call the bank", now: made), finished = TaskItem(title: "Send the invoice", completedAt: made, now: made)
    var habit = TaskItem(title: "Gym", now: made), habitDone = TaskItem(title: "Stretch", completedAt: made, now: made)
    habit.habitId = UUID()
    habitDone.habitId = UUID()
    d.tasks = [mine, finished, habit, habitDone]
    let s = CatchUpSummary.since(since, data: d, now: now)
    XCTAssertEqual(s.newTasks, ["Call the bank"])
    XCTAssertEqual(s.completedTasks, ["Send the invoice"])
    XCTAssertFalse(s.facts(data: d, now: now).contains { $0.text.contains("Stretch") })
  }
}

extension QAFixesNumbersAITests {
  func testCatchUpSeparatesPartialFocusFromCompletion() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000), start = now.addingTimeInterval(-7200)
    var d = AppData()
    let draft = Block(title: "Draft", start: start, end: start.addingTimeInterval(3600))
    d.blocks = [draft, Block(title: "Hold", kind: .hold, start: start, end: now)]
    d.sessions = [FocusSession(title: draft.title, blockId: draft.id, start: start, plannedMinutes: 60)]
    XCTAssertTrue(CatchUpSummary.since(start, data: d, now: now).missedBlocks.isEmpty)
    d.sessions[0].end = start.addingTimeInterval(1800)
    let summary = CatchUpSummary.since(start, data: d, now: now)
    XCTAssertEqual(summary.missedBlocks, ["Draft"])
    XCTAssertTrue(summary.completedBlocks.isEmpty)
    XCTAssertEqual(summary.facts(data: d, now: now).filter { !$0.blockIDs.isEmpty }.map(\.text), ["Block \"Draft\" missed."])
  }
}
