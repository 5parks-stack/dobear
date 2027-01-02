import DoBearCore
import DoBearPlanner
@testable import DoBearFocus
import XCTest

@testable import DoBear

/// "Didn’t start" on the Block ended card, and "Replan all" when several tasks were missed.
@MainActor final class NotStartedTests: XCTestCase {
  /// A block nudged many times counted as many alerts, so the day's other reminders never came.
  func testMovingABlockCountsItsReminderOnce() throws {
    let calendar = AppCalendar.current, now = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
    var saved: [String: Date] = [:]
    func book(_ id: String, _ minutes: Double, now: Date) -> Bool {
      guard let next = DailyDeliveries.booked(id, at: now.addingTimeInterval(minutes * 60), in: saved, now: now, calendar: calendar) else { return false }
      saved = next
      return true
    }
    for step in 0..<40 { XCTAssertTrue(book("block.a", 60 + Double(step) * 5, now: now)) }
    XCTAssertEqual(saved.count, 1)
    for n in 1..<Defaults.alertsPerDay { XCTAssertTrue(book("block.\(n)", 60, now: now)) }
    XCTAssertTrue(book("block.a", 90, now: now), "moved again on a full day")
    XCTAssertFalse(book("block.more", 60, now: now))
    // Delivered, then moved to later the same day: that is a second alert.
    let later = now.addingTimeInterval(2 * 3600)
    saved = [:]
    XCTAssertTrue(book("block.a", 60, now: now))
    XCTAssertTrue(book("block.a", 60, now: later))
    XCTAssertEqual(saved.count, 2)
  }

  func testUndoingADeletedTaskBringsItsBookingBack() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-trash-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
    let task = TaskItem(title: "Essay", estimateMinutes: 30), start = Date().addingTimeInterval(3600)
    let block = Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(1800))
    let note = Note(text: "Read first", taskId: task.id)
    store.mutate { d in d.tasks = [task]; d.blocks = [block]; d.notes = [note] }
    let before = store.data
    store.trash(task.id, in: \.tasks, what: "Task")
    XCTAssertTrue(store.blocks.isEmpty)
    store.upsert(TaskItem(title: "Other"), in: \.tasks)
    DeleteUndo.shared.undo()
    XCTAssertEqual(store.task(task.id)?.isDeleted, false)
    XCTAssertEqual(store.blocks.map(\.id), before.blocks.map(\.id))
    XCTAssertEqual(store.block(block.id)?.taskId, task.id)
    XCTAssertEqual(store.notes.first?.links, note.links)
  }

  /// Missed work opened by itself over another sheet, where Return could press its Done.
  func testMissedWorkWaitsForAnOpenSheet() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-missed-waits-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil), engine: FocusEngine(chime: { _ in }))
    let now = AppCalendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    AppClock.override = now
    defer { AppClock.override = nil }
    env.calendarService = nil; env.remindersService = nil
    let task = TaskItem(title: "Essay", estimateMinutes: 30), start = now.addingTimeInterval(-86400)
    env.store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner.workDays = Set(1...7)
      d.tasks = [task]
      d.blocks = [Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(1800))]
      d.missedReviewedThrough = AppCalendar.current.date(byAdding: .day, value: -3, to: AppCalendar.current.startOfDay(for: now))
    }
    env.showOnboarding = false
    XCTAssertTrue(env.missedReviewDue)
    let frame = NSRect(x: -4000, y: -4000, width: 300, height: 200)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    let sheet = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; sheet.isReleasedWhenClosed = false
    window.orderBack(nil)
    window.beginSheet(sheet)
    XCTAssertNotNil(window.attachedSheet)
    env.checkMissedReview()
    XCTAssertNil(env.sheet)
    window.endSheet(sheet); sheet.close(); window.close()
    env.checkMissedReview()
    XCTAssertEqual(env.sheet, .missed)
  }

  func testWorkThatNeverStartedMovesWholeAndSeveralMoveTogether() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-not-started-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil), engine: FocusEngine(chime: { _ in }))
    let now = AppCalendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    AppClock.override = now
    defer { AppClock.override = nil }
    env.calendarService = nil; env.remindersService = nil
    let tasks = ["Essay", "Read", "Notes", "Slides"].map { TaskItem(title: $0, estimateMinutes: 30) }
    let blocks = tasks.enumerated().map { i, t in
      Block(title: t.title, taskId: t.id, start: now.addingTimeInterval(Double(i - 4) * 1800), end: now.addingTimeInterval(Double(i - 3) * 1800))
    }
    env.store.mutate(undoable: false) { d in
      d.settings.planner.workDays = Set(1...7)
      d.tasks = tasks; d.blocks = blocks
      d.missedReviewedThrough = AppCalendar.current.startOfDay(for: now)
    }
    env.store.mutate(undoable: false) { $0.missedReviewedThrough = nil }
    XCTAssertFalse(env.missedReviewDue, "the first missed task of the day doesn't open Missed work at noon")
    env.store.mutate(undoable: false) { $0.missedReviewedThrough = AppCalendar.current.startOfDay(for: now) }
    let items = env.missedItems(with: blocks[3])
    XCTAssertEqual(items.count, 4, "a day already reviewed still counts")
    XCTAssertEqual(Set(items.compactMap(\.suggested).map(\.start)).count, 4, "each has its own time")

    let item = try XCTUnwrap(items.first { $0.id == blocks[3].id })
    env.moveMissed(item.block, to: try XCTUnwrap(item.suggested), reason: "Missed work moved")
    let moved = try XCTUnwrap(env.store.block(blocks[3].id))
    XCTAssertGreaterThanOrEqual(moved.start, now)
    XCTAssertEqual(moved.minutes, 30)
    let task = try XCTUnwrap(env.store.task(tasks[3].id))
    XCTAssertFalse(task.isDone)
    XCTAssertEqual(TimeCredit.creditedMinutes(task, blocks: env.store.blocks, sessions: env.store.sessions), 0, "nothing is credited")

    env.replan()
    XCTAssertTrue(env.accept(try XCTUnwrap(env.store.pendingChangeSet), kept: true))
    let after = env.store.blocks.filter { !$0.isDeleted }.sorted { $0.start < $1.start }
    XCTAssertEqual(after.count, 4)
    XCTAssertTrue(after.allSatisfy { $0.start >= now && $0.completedAt == nil })
    XCTAssertTrue(zip(after, after.dropFirst()).allSatisfy { $0.end <= $1.start }, "none overlap")
  }
}
