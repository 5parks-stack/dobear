import AppKit
import DoBearCore
import XCTest

@testable import DoBear

@MainActor final class MissedReviewTests: XCTestCase {
  /// "Take off calendar" is on every row: a task stays in the list, goal time just goes, and Undo brings both back.
  func testTakeOffCalendarWorksForTasksAndGoalTime() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("missed-review-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = AppEnvironment(store: DataStore(fileURL: dir.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    let start = AppClock.now.addingTimeInterval(-7200)
    let goal = Goal(title: "Get a job"), task = TaskItem(title: "Push the app", estimateMinutes: 30)
    let work = Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(1800))
    let time = Block(title: goal.title, goalId: goal.id, start: start.addingTimeInterval(1800), end: start.addingTimeInterval(3600))
    env.store.mutate(undoable: false) { $0.goals = [goal]; $0.tasks = [task]; $0.blocks = [work, time] }
    for block in [work, time] {
      env.parkMissed(block)
      XCTAssertNil(env.store.block(block.id), block.title)
      XCTAssertNotNil(env.store.task(task.id)); XCTAssertNotNil(env.store.goal(goal.id))
      env.store.undo()
      XCTAssertNotNil(env.store.block(block.id), block.title)
    }
  }

  /// macOS blocks Quit while a sheet is open unless the sheet allows it.
  func testAnOpenSheetNeverStopsQuit() {
    let parent = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 50), styleMask: [.titled], backing: .buffered, defer: false)
    for w in [parent, sheet] { w.isReleasedWhenClosed = false }
    parent.beginSheet(sheet)
    XCTAssertTrue(sheet.preventsApplicationTerminationWhenModal)
    AppDelegate.letQuit(over: parent)
    XCTAssertFalse(sheet.preventsApplicationTerminationWhenModal)
    parent.endSheet(sheet); parent.close()
  }
}
