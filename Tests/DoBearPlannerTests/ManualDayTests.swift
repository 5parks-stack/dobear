import XCTest
import DoBearCore
@testable import DoBearPlanner

final class ManualDayTests: XCTestCase {
  let cal = Calendar(identifier: .gregorian)
  func at(_ h: Int, _ m: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: h, minute: m))!
  }
  func input() -> PlanningInput {
    var p = PlanningInput(interval: cal.dateInterval(of: .day, for: at(12))!, now: at(12, 2), calendar: cal)
    p.preferences.workDays = [2,3,4,5,6]
    p.preferences.restDays = [at(0)]
    p.preferences.bufferMinutes = 10
    p.preferences.deepWorkStartMinute = 14 * 60
    p.preferences.deepWorkEndMinute = 15 * 60
    p.tasks = (1...5).map { TaskItem(title: "Task \($0)", estimateMinutes: 30) }
    return p
  }
  func testSundayWithThreePicksAndTopThing() throws {
    let p = input()
    XCTAssertTrue(FreeTime.intervals(input: p).isEmpty)
    let manual = try XCTUnwrap(p.availableToday(from: at(12), until: at(17)))
    let ids = Array(p.tasks.prefix(4).map(\.id))
    let blocks = Planner.manualDay(manual, orderedIDs: ids).ops.compactMap(\.after)
    XCTAssertEqual(Set(blocks.compactMap(\.taskId)), Set(ids))
    XCTAssertEqual(blocks.first { $0.taskId == ids.first }?.start, at(14))
    XCTAssertTrue(FreeTime.intervals(input: p).isEmpty)
    XCTAssertFalse(p.preferences.workDays.contains(1))
  }
  /// Reordered with the arrows: booked in that order, even around focus hours and due dates.
  func testAnOrderSetByHandIsTheOrderBooked() throws {
    var p = input()
    let goal = Goal(title: "Degree", priority: .must)
    p.goals = [goal]; p.tasks[3].goalId = goal.id; p.tasks[4].dueDate = at(18)
    let manual = try XCTUnwrap(p.availableToday(from: at(12, 5), until: at(19)))
    for ids in [p.tasks.map(\.id), p.tasks.reversed().map(\.id), [2, 4, 0, 3, 1].map { p.tasks[$0].id }] {
      let blocks = Planner.manualDay(manual, orderedIDs: ids, earliest: true).ops.compactMap(\.after).sorted { $0.start < $1.start }
      XCTAssertEqual(blocks.compactMap(\.taskId), ids)
    }
  }
  /// Ticking tasks in Plan today follows the same rules as the other Plan buttons.
  func testPicksKeepFocusHoursForGoalWorkAndOpenTheWayFirst() throws {
    var p = input()
    let goal = Goal(title: "Degree", priority: .must)
    p.goals = [goal]
    p.preferences.bufferMinutes = 0
    p.preferences.deepWorkEndMinute = 16 * 60
    p.tasks = ["Statistics", "Research", "Return books"].map { TaskItem(title: $0, estimateMinutes: $0 == "Return books" ? 20 : 45, dueDate: at(18)) }
    p.tasks[0].goalId = goal.id; p.tasks[1].goalId = goal.id
    let ids = p.tasks.map(\.id)
    func starts(_ p: PlanningInput) throws -> [String: Date] {
      let manual = try XCTUnwrap(p.availableToday(from: at(12, 5), until: at(19)))
      return Dictionary(Planner.manualDay(manual, orderedIDs: ids).ops.compactMap(\.after).map { ($0.title, $0.start) }, uniquingKeysWith: { a, _ in a })
    }
    let plain = try starts(p)
    XCTAssertEqual(plain["Statistics"], at(14)); XCTAssertEqual(plain["Research"], at(14, 45))
    XCTAssertEqual(plain["Return books"], at(12, 5), "the errand stays out of the focus hours")
    var intro = TaskItem(title: "Introduction", estimateMinutes: 30, dueDate: at(18)); intro.goalId = goal.id; intro.dependsOn = [ids[1]]
    p.tasks.append(intro)
    let waited = try starts(p)
    XCTAssertEqual(waited["Research"], at(12, 5), "a task due today is waiting for it")
    XCTAssertEqual(waited["Statistics"], at(14)); XCTAssertNil(waited["Introduction"])
  }
  /// Add 10 min breaks in Plan today: same tasks, same order, nothing moved into something else.
  func testBreaksGoBetweenTasksAndAroundBookings() throws {
    var p = input()
    p.preferences.bufferMinutes = 0
    p.blocks = [Block(title: "Lecture", start: at(14), end: at(15))]
    func plan(_ starts: [Date]) -> ChangeSet {
      ChangeSet(source: .rule, title: "Plan", ops: zip(p.tasks, starts).map { t, s in
        ChangeOp(kind: .add, before: nil, after: { var b = Block(title: t.title, start: s, end: s.addingTimeInterval(1800)); b.taskId = t.id; return b }(), reason: "")
      })
    }
    func starts(_ c: ChangeSet?, _ day: PlanningInput) -> [Date]? { c.map { ManualPlanEditor.sorted($0, in: day).map(\.start) } }
    let day = try XCTUnwrap(p.availableToday(from: at(12, 5), until: at(17)))
    let packed = plan([at(12, 30), at(13), at(13, 30), at(15)])
    let spaced = try XCTUnwrap(ManualPlanEditor.spaced(packed, input: day))
    XCTAssertEqual(starts(spaced, day), [at(12, 30), at(13, 10), at(15, 10), at(15, 50)], "past the lecture, with a break after it")
    XCTAssertEqual(spaced.ops.compactMap { $0.after?.title }, packed.ops.compactMap { $0.after?.title })
    XCTAssertTrue(spaced.ops.allSatisfy { $0.after?.minutes == 30 })
    XCTAssertEqual(ManualPlanEditor.spaced(spaced, input: day)?.ops, spaced.ops, "nothing to add twice")

    let short = try XCTUnwrap(p.availableToday(from: at(12, 5), until: at(16)))
    XCTAssertEqual(starts(ManualPlanEditor.spaced(plan([at(15), at(15, 30)]), input: short), short), [at(13, 20), at(15, 30)],
                   "no room later, so earlier")
    let full = try XCTUnwrap(p.availableToday(from: at(15), until: at(16)))
    XCTAssertNil(ManualPlanEditor.spaced(plan([at(15), at(15, 30)]), input: full), "no room at all leaves the plan alone")

    p.tasks[1].dueDate = at(16)
    let due = try XCTUnwrap(p.availableToday(from: at(12, 5), until: at(17)))
    XCTAssertEqual(starts(ManualPlanEditor.spaced(plan([at(15), at(15, 30)]), input: due), due), [at(13, 20), at(15, 30)],
                   "a break never makes a task late")
  }
  func testCapacityAndPartialFit() throws {
    var p = input()
    p.blocks = [Block(title: "Booked", start: at(13), end: at(14))]
    let manual = try XCTUnwrap(p.availableToday(from: at(12), until: at(15)))
    XCTAssertEqual(manual.manualCapacity(for: Array(p.tasks.prefix(3))), 115)
    let changes = Planner.manualDay(manual, orderedIDs: p.tasks.map(\.id))
    XCTAssertEqual(changes.ops.count, 3)
    XCTAssertTrue(changes.ops.allSatisfy { $0.kind == .add && ($0.after!.end <= at(13) || $0.after!.start >= at(14)) })
  }
  /// Starting at the best hours would leave the third task out, so the day is packed from the start.
  func testEverythingThatFitsIsPlaced() throws {
    var p = input()
    p.preferences.deepWorkStartMinute = 15 * 60; p.preferences.deepWorkEndMinute = 17 * 60
    p.tasks = (1...3).map { TaskItem(title: "Task \($0)", estimateMinutes: 90) }
    let manual = try XCTUnwrap(p.availableToday(from: at(13, 45), until: at(19)))
    let blocks = Planner.manualDay(manual, orderedIDs: p.tasks.map(\.id)).ops.compactMap(\.after)
    XCTAssertEqual(Set(blocks.compactMap(\.taskId)), Set(p.tasks.map(\.id)))
  }
  func testWindowBoundsAndEmptyPicks() throws {
    let p = input()
    XCTAssertNil(p.availableToday(from: at(10), until: at(11)))
    let manual = try XCTUnwrap(p.availableToday(from: at(11), until: p.interval.end.addingTimeInterval(3600)))
    XCTAssertEqual(manual.interval.start, at(12,5))
    XCTAssertEqual(manual.interval.end, p.interval.end)
    XCTAssertTrue(Planner.manualDay(manual, orderedIDs: []).isEmpty)
  }

  func testPreviewAndAcceptanceRespectLiveConflicts() throws {
    let p = input()
    let manual = try XCTUnwrap(p.availableToday(from: at(13), until: at(15)))
    let ids = p.tasks.prefix(2).map(\.id)
    let plan = Planner.manualDay(manual, orderedIDs: ids)
    XCTAssertTrue(p.blocks.isEmpty)
    XCTAssertEqual(plan.ops.count, 2)
    XCTAssertTrue(ChangeSetAcceptance.evaluate(plan.ops, source: plan.source, blocks: [], events: []).skipped.isEmpty)
    let conflict = Block(title: "New booking", start: at(13), end: at(15))
    XCTAssertEqual(ChangeSetAcceptance.evaluate(plan.ops, source: plan.source, blocks: [conflict], events: []).skipped.count, 2)
    let retry = Planner.manualDay(manual, orderedIDs: ids, earliest: true)
    XCTAssertNotEqual(retry.ops.map(\.id), plan.ops.map(\.id))
    XCTAssertEqual(Set(retry.ops.compactMap { $0.after?.taskId }), Set(ids))
  }

  func testNoRoomAndTomorrowUsesNormalPreferences() throws {
    var p = input()
    let short = try XCTUnwrap(p.availableToday(from: at(13), until: at(13,20)))
    let ids = [p.tasks[0].id]
    XCTAssertTrue(Planner.manualDay(short, orderedIDs: ids).isEmpty)
    p.interval = cal.dateInterval(of: .day, for: p.interval.end)!
    let next = Planner.manualDay(p, orderedIDs: ids)
    XCTAssertEqual(next.ops.count, 1)
    XCTAssertTrue(p.interval.contains(try XCTUnwrap(next.ops.first?.after?.start)))
  }
}

extension ManualDayTests {
  func testReorderAndEditPreview() throws {
    var p = input()
    p.tasks[0].estimateMinutes = 45
    let manual = try XCTUnwrap(p.availableToday(from: at(13), until: at(16)))
    let ids = p.tasks.prefix(2).map(\.id)
    let plan = Planner.manualDay(manual, orderedIDs: ids, earliest: true)
    let rows = ManualPlanEditor.sorted(plan, in: manual)
    let first = try XCTUnwrap(rows.first)
    let moved = try ManualPlanEditor.move(plan, id: first.id, by: 1, input: manual)
    let changed = ManualPlanEditor.sorted(moved, in: manual)
    XCTAssertEqual(changed.compactMap(\.taskId), Array(ids.reversed()))
    XCTAssertEqual(changed.map(\.minutes), [30,45])
    XCTAssertEqual(changed.last?.start, at(13,30))
    let resized = try ManualPlanEditor.retime(moved, id: first.id, start: at(15), end: at(15,25), input: manual)
    let saved = BlockLength.enforce(resized, tasks: p.tasks)
    XCTAssertEqual(ManualPlanEditor.sorted(saved, in: manual).last?.minutes, 25)
    XCTAssertEqual(ManualPlanEditor.sorted(plan, in: manual).first?.minutes, 45)
  }

  func testEditsRespectCalendarBuffersAndBounds() throws {
    var p = input()
    p.blocks = [Block(title: "Reserved", start: at(14), end: at(15))]
    let manual = try XCTUnwrap(p.availableToday(from: at(13), until: at(16)))
    let plan = Planner.manualDay(manual, orderedIDs: [p.tasks[0].id])
    let id = try XCTUnwrap(plan.ops.first?.after?.id)
    for (start, end) in [(at(13,30),at(14,5)), (at(14),at(15)), (at(15,30),at(17)), (at(15,30),at(15,25))] {
      XCTAssertThrowsError(try ManualPlanEditor.retime(plan, id: id, start: start, end: end, input: manual))
    }
    XCTAssertThrowsError(try ManualPlanEditor.move(plan, id: id, by: -1, input: manual))
  }
}

extension ManualDayTests {
  func testReviewExistingMoveBeforeAcceptance() throws {
    var p = try XCTUnwrap(input().availableToday(from: at(13), until: at(18)))
    let old = Block(title: "Draft", taskId: p.tasks[0].id, start: at(14), end: at(14,30))
    p.blocks = [old]
    var later = old
    later.start = at(16); later.end = at(16,30)
    let add = Block(title: "Read", taskId: p.tasks[1].id, start: at(17), end: at(17,30))
    let plan = ChangeSet(source: .rule, title: "Review", ops: [
      .init(kind: .move, before: old, after: later, reason: "Moved"),
      .init(kind: .add, before: nil, after: add, reason: "New")])
    let edited = try ManualPlanEditor.retime(plan, id: old.id, start: at(15), end: at(15,45), input: p)
    XCTAssertEqual(edited.ops.first?.before, old)
    XCTAssertEqual(edited.ops.first?.after?.start, at(15))
    XCTAssertEqual(BlockLength.enforce(edited, tasks: p.tasks).ops.first?.after?.minutes, 45)
    XCTAssertEqual(plan.ops.first?.after, later)
    let swapped = try ManualPlanEditor.move(plan, id: old.id, by: 1, input: p)
    XCTAssertEqual(ManualPlanEditor.sorted(swapped, in: p).map(\.id), [add.id,old.id])
    XCTAssertThrowsError(try ManualPlanEditor.retime(plan, id: old.id, start: at(17), end: at(17,30), input: p))
    p.blocks[0].start = at(13)
    XCTAssertThrowsError(try ManualPlanEditor.retime(plan, id: old.id, start: at(15), end: at(15,30), input: p))
  }
}
