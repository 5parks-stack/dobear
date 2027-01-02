import XCTest
@testable import DoBearCore

/// "Anytime today": drop a task on Today without a time → due today, no block.
final class AnytimeTodayTests: XCTestCase {
  let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return c
  }()
  func date(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
  }

  func testDueTodaySetsStartOfDayAndNothingElse() {
    var t = TaskItem(title: "Call the bank", estimateMinutes: 20)
    t.notes = "n"
    let u = TaskRules.dueToday(t, day: date(26, 15, 40), calendar: cal)
    XCTAssertEqual(u?.dueDate, date(26, 0))
    var expected = t
    expected.dueDate = date(26, 0)
    XCTAssertEqual(u, expected)
  }

  func testDueTodayReplacesOtherDaysAndNoOpsWhenAlreadyToday() {
    let past = TaskItem(title: "Overdue", dueDate: date(20, 0))
    XCTAssertEqual(TaskRules.dueToday(past, day: date(26, 9), calendar: cal)?.dueDate, date(26, 0))
    let future = TaskItem(title: "Later", dueDate: date(30, 0))
    XCTAssertEqual(TaskRules.dueToday(future, day: date(26, 9), calendar: cal)?.dueDate, date(26, 0))
    let today = TaskItem(title: "Today", dueDate: date(26, 18))
    XCTAssertNil(TaskRules.dueToday(today, day: date(26, 9), calendar: cal))
  }

  func testAnytimeListsDueTodayWithoutOpenBlock() {
    let free = TaskItem(title: "Free", dueDate: date(26, 0))
    let booked = TaskItem(title: "Booked", dueDate: date(26, 0))
    let doneBlock = TaskItem(title: "Block done", dueDate: date(26, 0))
    let tomorrow = TaskItem(title: "Tomorrow", dueDate: date(27, 0))
    let noDate = TaskItem(title: "Inbox")
    var done = TaskItem(title: "Done", dueDate: date(26, 0)); done.completedAt = date(26, 8)
    var gone = TaskItem(title: "Deleted", dueDate: date(26, 0)); gone.deletedAt = date(26, 8)
    var habit = TaskItem(title: "Habit", dueDate: date(26, 0)); habit.habitId = UUID()
    let blocks = [
      Block(title: "b", taskId: booked.id, start: date(26, 10), end: date(26, 11)),
      Block(title: "c", taskId: doneBlock.id, start: date(26, 8), end: date(26, 9), completedAt: date(26, 9)),
    ]
    let all = [free, booked, doneBlock, tomorrow, noDate, done, gone, habit]
    let list = TaskRules.anytimeToday(all, blocks: blocks, day: date(26, 0), calendar: cal)
    XCTAssertEqual(list.map(\.title), ["Free", "Block done"])
    // A dropped inbox task joins the list and creates no block.
    let dropped = TaskRules.dueToday(noDate, day: date(26, 0), calendar: cal)!
    let after = all.map { $0.id == dropped.id ? dropped : $0 }
    XCTAssertEqual(TaskRules.anytimeToday(after, blocks: blocks, day: date(26, 0), calendar: cal).map(\.title), ["Free", "Block done", "Inbox"])
    XCTAssertEqual(blocks.filter { $0.taskId == noDate.id }.count, 0)
  }

  /// A block dragged from the calendar (or a booked task) onto Anytime: due today, its open blocks unscheduled,
  /// ticked-off history kept, so it shows in the list instead of silently keeping its slot.
  func testDropOfScheduledTaskUnschedulesOpenBlocksAndListsIt() throws {
    let t = TaskItem(title: "Booked", estimateMinutes: 60, dueDate: date(30, 0))
    let open = Block(title: "b", taskId: t.id, start: date(28, 10), end: date(28, 11))
    let ticked = Block(title: "c", taskId: t.id, start: date(25, 10), end: date(25, 11), completedAt: date(25, 11))
    let other = Block(title: "o", taskId: UUID(), start: date(26, 10), end: date(26, 11))
    let blocks = [open, ticked, other]
    let change = try XCTUnwrap(TaskRules.doTodayAnytime(t, blocks: blocks, day: date(26, 9), calendar: cal, now: date(26, 9)))
    XCTAssertEqual(change.task?.dueDate, date(26, 0))
    XCTAssertEqual(change.unscheduled.map(\.id), [open.id])
    XCTAssertEqual(change.unscheduled.first?.deletedAt, date(26, 9))
    let after = blocks.map { b in change.unscheduled.first { $0.id == b.id } ?? b }
    XCTAssertEqual(TaskRules.anytimeToday([change.task!], blocks: after, day: date(26, 0), calendar: cal).map(\.id), [t.id])
    // Already due today with a block: only the block goes.
    var dueNow = t; dueNow.dueDate = date(26, 0)
    let only = try XCTUnwrap(TaskRules.doTodayAnytime(dueNow, blocks: blocks, day: date(26, 9), calendar: cal, now: date(26, 9)))
    XCTAssertNil(only.task); XCTAssertEqual(only.unscheduled.map(\.id), [open.id])
    // Nothing to change, or not a droppable task.
    XCTAssertNil(TaskRules.doTodayAnytime(dueNow, blocks: [ticked], day: date(26, 9), calendar: cal, now: date(26, 9)))
    var done = t; done.completedAt = date(26, 8)
    XCTAssertNil(TaskRules.doTodayAnytime(done, blocks: blocks, day: date(26, 9), calendar: cal, now: date(26, 9)))
  }

  /// Overnight hours (11:00 → 01:00): at 00:30 the work day is still yesterday, so a task dropped then is due on
  /// that work day, listed under Anytime, and not shown as overdue until the work day has passed.
  func testOvernightDropIsDueOnTheWorkDayAndNotOverdue() throws {
    let hours = WorkHours(startMinute: 660, endMinute: 60)
    let now = date(27, 0, 30)
    let workDay = hours.workDay(containing: now, calendar: cal)
    XCTAssertEqual(workDay, date(26, 0))
    let t = TaskItem(title: "Late")
    let dropped = try XCTUnwrap(TaskRules.doTodayAnytime(t, blocks: [], day: workDay, calendar: cal, now: now)?.task)
    XCTAssertEqual(dropped.dueDate, date(26, 0))
    XCTAssertEqual(TaskRules.anytimeToday([dropped], blocks: [], day: workDay, calendar: cal).map(\.id), [t.id])
    XCTAssertFalse(TaskRules.isOverdue(dropped, workDay: workDay, calendar: cal))
    XCTAssertTrue(TaskRules.isOverdue(dropped, workDay: date(27, 0), calendar: cal))
  }
}
