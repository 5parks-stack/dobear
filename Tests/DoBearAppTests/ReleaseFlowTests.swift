import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

@MainActor final class ReleaseFlowTests: XCTestCase {
  private var folder: URL!
  private var url: URL { folder.appendingPathComponent("store.json") }
  private var env: AppEnvironment!
  private var store: DataStore { env.store }
  private func at(_ hour: Int) -> Date {
    env.calendar.date(from: DateComponents(year: 2040, month: 5, day: 16, hour: hour))!
  }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: url, buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    AppClock.override = at(9)
  }

  override func tearDown() async throws {
    store.flushPendingSaves()
    env = nil
    AppClock.override = nil
    try FileManager.default.removeItem(at: folder)
  }

  func testReplanIsHonestAboutMissedTimeItLeaves() {
    env.replan()
    XCTAssertEqual(env.notice, "Nothing was missed, so nothing moved")
    store.mutate(undoable: false) { d in
      d.blocks = [Block(title: "Gym", start: at(9).addingTimeInterval(-15 * 3600), end: at(9).addingTimeInterval(-14 * 3600))]
      d.missedReviewedThrough = env.calendar.startOfDay(for: at(9))
    }
    env.replan()
    XCTAssertTrue(env.notice?.hasPrefix("Gym from ") == true, env.notice ?? "none")
    XCTAssertNil(store.pendingChangeSet)
  }

  /// Goal time with no task, missed two days ago: Replan offers it new time, even after the daily review was closed.
  func testReplanOffersMissedGoalTime() throws {
    let job = Goal(title: "Get a Job"), done = { var g = Goal(title: "Finished"); g.completedAt = self.at(8); return g }()
    func block(_ g: Goal, _ days: Double) -> Block {
      Block(title: g.title, goalId: g.id, start: at(19).addingTimeInterval(-days * 86400), end: at(20).addingTimeInterval(-days * 86400))
    }
    let missed = block(job, 2), old = block(job, 12), finished = block(done, 1)
    var ticked = block(job, 1); ticked.completedAt = at(8)
    store.mutate(undoable: false) { d in
      d.goals = [job, done]
      d.blocks = [missed, old, finished, ticked]
      d.missedReviewedThrough = env.calendar.startOfDay(for: at(9))
    }
    env.replan()
    let ops = try XCTUnwrap(store.pendingChangeSet).ops
    XCTAssertEqual(ops.map { $0.before?.id }, [missed.id])
    XCTAssertEqual(ops.first?.kind, .move)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(ops.first?.after).start, at(9))
    XCTAssertEqual(ops.first?.after?.duration, missed.duration)
  }

  /// Replan moves what it can and names loose time it leaves; an exam already sat is never called missed.
  func testReplanNamesWhatItLeavesBehind() {
    let task = TaskItem(title: "Draft", estimateMinutes: 60), loose = at(9).addingTimeInterval(-15 * 3600)
    store.mutate(undoable: false) { d in
      d.tasks = [task]
      d.blocks = [Block(title: "Draft", taskId: task.id, start: at(9).addingTimeInterval(-20 * 3600), end: at(9).addingTimeInterval(-19 * 3600)),
                  Block(title: "Gym", start: loose, end: loose.addingTimeInterval(3600))]
    }
    env.replan()
    XCTAssertEqual(store.pendingChangeSet?.ops.compactMap { $0.before?.title }, ["Draft"])
    XCTAssertTrue(env.notice?.hasPrefix("Not moved: Gym from ") == true, env.notice ?? "none")

    store.propose(nil)
    let exam = TaskItem(title: "Economics exam", estimateMinutes: 60, dueDate: loose)
    store.updateSettings { $0.planner.leavePastEventsAlone = true }
    store.mutate(undoable: false) { d in
      d.tasks = [exam]
      d.blocks = [Block(title: exam.title, taskId: exam.id, start: loose, end: loose.addingTimeInterval(3600))]
    }
    env.replan()
    XCTAssertEqual(env.notice, "Nothing was missed, so nothing moved")
  }

  /// "Send" was missed before "Draft", but it follows it, so the review offers it a later time.
  func testMissedReviewKeepsStepsInOrder() throws {
    let draft = TaskItem(title: "Draft", estimateMinutes: 60)
    var send = TaskItem(title: "Send", estimateMinutes: 30); send.dependsOn = [draft.id]
    let y = at(9).addingTimeInterval(-86400)
    store.mutate(undoable: false) { d in
      d.tasks = [draft, send]
      d.blocks = [Block(title: "Send", taskId: send.id, start: y, end: y.addingTimeInterval(1800)),
                  Block(title: "Draft", taskId: draft.id, start: y.addingTimeInterval(7200), end: y.addingTimeInterval(10800))]
    }
    let items = env.missedItems
    XCTAssertEqual(items.map(\.block.title), ["Send", "Draft"])
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(items[0].suggested).start, try XCTUnwrap(items[1].suggested).end)
  }

  private func reopen() -> DataStore {
    store.saveNow()
    store.flushPendingSaves()
    let next = DataStore(fileURL: url, buildTag: nil)
    XCTAssertNil(next.safeMode)
    XCTAssertFalse(next.canUndo)
    return next
  }

  func testKeepOneCoachMove() throws {
    let a = Block(title: "A", start: at(10), end: at(11))
    let b = Block(title: "B", start: at(11), end: at(12))
    store.mutate(undoable: false) { $0.blocks = [a, b] }
    let ops = [a, b].map { block in
      var next = block
      next.start.addTimeInterval(14400)
      next.end.addTimeInterval(14400)
      return ChangeOp(kind: .move, before: block, after: next, reason: "Later")
    }
    env.proposeCoachPlan(ChangeSet(source: .ai, title: "Later", ops: ops))
    let plan = try XCTUnwrap(store.pendingChangeSet)
    XCTAssertEqual(store.data.blocks, [a, b])
    XCTAssertTrue(env.accept(plan, only: [ops[0].id], kept: true))
    XCTAssertNil(store.pendingChangeSet)
    XCTAssertEqual(store.block(a.id)?.start, at(14))
    XCTAssertEqual(store.block(b.id), b)
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.data.blocks, [a, b])
    XCTAssertNil(store.redo())
    let next = reopen()
    XCTAssertEqual(next.block(a.id)?.start, at(14))
    XCTAssertEqual(next.block(b.id)?.start, at(11))
  }

  func testUndoAfterCalendarWrite() throws {
    let b = Block(title: "Read", start: at(10), end: at(11))
    store.mutate(undoable: false) { $0.blocks = [b] }
    store.mutate { $0.blocks[0].title = "Read chapter" }
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    store.mutate(undoable: false) { $0.blocks[0].calendarEventId = "event" }
    let synced = store.blocks
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.block(b.id)?.title, "Read")
    let write = try XCTUnwrap(BlockMirror.changes(from: synced, to: store.blocks).upserts.first)
    XCTAssertEqual(write.calendarEventId, "event")
    XCTAssertNil(store.redo())
    XCTAssertEqual(store.block(b.id)?.calendarEventId, "event")
  }

  func testClearTaskArea() throws {
    var g = Goal(title: "Study")
    g.areaId = UUID()
    var task = TaskItem(title: "Read", goalId: g.id)
    task.areaId = UUID()
    let b = Block(title: task.title, taskId: task.id, start: at(10), end: at(11))
    store.mutate(undoable: false) { $0.goals = [g]; $0.tasks = [task]; $0.blocks = [b] }
    func area() throws -> UUID? {
      let resolver = AreaStats.Resolver(goals: store.goals, tasks: store.tasks, blocks: store.blocks)
      return resolver.area(try XCTUnwrap(store.block(b.id)))
    }
    XCTAssertEqual(try area(), task.areaId)
    store.mutate { $0.tasks[0].areaId = nil }
    XCTAssertEqual(try area(), g.areaId)
    XCTAssertNil(store.undo())
    XCTAssertEqual(try area(), task.areaId)
    XCTAssertNil(store.redo())
    XCTAssertNil(reopen().block(b.id)?.areaId)
  }

  func testJournalAndLinkedNote() throws {
    let task = TaskItem(title: "Essay", reminderId: "r1")
    var note = Note(text: "Draft 🐻")
    note.links = [.task(task.id)]
    note.subjectTitle = task.title
    let entry = Reflection(kind: .note, date: at(9), text: "First day")
    store.mutate { $0.tasks = [task]; $0.notes = [note]; $0.reflections = [entry] }
    store.mutate { $0.tasks[0].title = "Draft essay" }
    XCTAssertEqual(store.notes.first?.subjectTitle, "Draft essay")
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.notes.first?.subjectTitle, "Essay")
    XCTAssertNil(store.redo())
    let next = reopen()
    XCTAssertEqual(next.notes.first?.links, [.task(task.id)])
    XCTAssertEqual(next.notes.first?.text, note.text)
    XCTAssertEqual(next.notes.first?.subjectTitle, "Draft essay")
    XCTAssertEqual(next.reflections.first?.text, entry.text)
    XCTAssertEqual(next.task(task.id)?.reminderId, "r1")
  }

  func testCarryOneGoal() {
    let old = Season(title: "Old", start: at(0), end: at(8))
    let new = Season(title: "New", start: at(8), end: at(23))
    let a = Goal(seasonId: old.id, title: "Read")
    let b = Goal(seasonId: old.id, title: "Rest")
    let t = TaskItem(title: "Chapter", goalId: a.id)
    store.mutate(undoable: false) { $0.seasons = [old]; $0.goals = [a, b]; $0.tasks = [t] }
    store.mutate {
      $0.seasons.append(new)
      _ = SeasonCarryOver.apply([a.id], to: new, in: &$0, now: at(9))
    }
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.data.seasons, [old])
    XCTAssertEqual(store.data.goals, [a, b])
    XCTAssertNil(store.redo())
    let next = reopen()
    XCTAssertEqual(next.data.goals.map(\.seasonId), [new.id, old.id])
    XCTAssertEqual(next.task(t.id)?.goalId, a.id)
  }
}

extension ReleaseFlowTests {
  func testHabitAcrossLaunch() throws {
    let habit = Habit(title: "Read")
    store.upsertHabit(habit)
    Actions.toggleHabitToday(habit, env: env)
    let day = at(0)
    XCTAssertEqual(store.habits.first?.completions[day], 1)
    XCTAssertNil(store.undo())
    XCTAssertNil(store.habits.first?.completions[day])
    XCTAssertNil(store.redo())
    XCTAssertEqual(reopen().habits.first?.completions[day], 1)
  }

  func testV1LinksAcrossTwoLaunches() throws {
    let task = TaskItem(title: "Read", reminderId: "r")
    var note = Note(text: "Old")
    note.taskId = task.id
    let b = Block(title: task.title, taskId: task.id, start: at(10), end: at(11), calendarEventId: "e")
    store.mutate { $0.tasks = [task]; $0.blocks = [b]; $0.notes = [note] }
    store.flushPendingSaves()
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: store.exportJSON()) as? [String: Any])
    json["schemaVersion"] = 1
    json.removeValue(forKey: "habits")
    let bytes = try JSONSerialization.data(withJSONObject: json)
    try bytes.write(to: url)
    for _ in 0..<2 {
      let loaded = DataStore(fileURL: url, buildTag: nil)
      XCTAssertNil(loaded.safeMode)
      XCTAssertEqual(loaded.data.schemaVersion, StoreMigrations.currentSchemaVersion)
      XCTAssertEqual(loaded.notes.first?.links, [.task(task.id)])
      XCTAssertEqual(loaded.task(task.id)?.reminderId, "r")
      XCTAssertEqual(loaded.block(b.id)?.calendarEventId, "e")
      loaded.saveNow()
      loaded.flushPendingSaves()
    }
    let dir = folder.appendingPathComponent("backups")
    let backups = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix("store-v1-") }
    XCTAssertEqual(backups.count, 1)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), bytes)
  }

  func testSecondPlanKeepsOneAlternative() throws {
    let group = UUID()
    var a = TaskItem(title: "Read", estimateMinutes: 30), b = TaskItem(title: "Listen", estimateMinutes: 30)
    a.choiceGroupId = group
    b.choiceGroupId = group
    store.mutate(undoable: false) {
      $0.tasks = [a, b]
      $0.settings.planner.hours = WorkHours(startMinute: 540, endMinute: 1020)
    }
    let span = DateInterval(start: at(9), end: at(17))
    let first = Planner.planWeek(input: env.input(span)).changeSet
    XCTAssertEqual(first.ops.compactMap { $0.after?.taskId }.count, 1)
    store.propose(first)
    XCTAssertTrue(env.accept(first, kept: true))
    XCTAssertEqual(store.blocks.count, 1)
    let chosen = try XCTUnwrap(store.blocks.first?.taskId)
    var window = Block(title: "Quiet", kind: .protected, start: at(15), end: at(16))
    window.protectedTaskId = chosen == a.id ? b.id : a.id
    store.mutate { $0.blocks.append(window) }
    let second = Planner.planWeek(input: env.input(span)).changeSet
    XCTAssertFalse(second.ops.contains { $0.kind == .add && $0.after?.taskId != nil })
  }
}

extension ReleaseFlowTests {
  func testReplanAroundHold() throws {
    AppClock.override = at(11)
    let task = TaskItem(title: "Read", estimateMinutes: 60)
    let b = Block(title: task.title, taskId: task.id, start: at(9), end: at(10))
    let hold = Block(title: "Call", kind: .hold, start: at(11), end: at(12))
    var focus = FocusSession(title: task.title, blockId: b.id, taskId: task.id, start: at(9), plannedMinutes: 60)
    focus.end = at(9) + 22 * 60
    store.mutate(undoable: false) {
      $0.tasks = [task]; $0.sessions = [focus]; $0.blocks = [b, hold]
      $0.settings.planner.hours = WorkHours(startMinute: 540, endMinute: 1020)
      $0.settings.planner.avoidsMeals = false
    }
    let plan = env.replanDayPlan().changeSet
    let move = try XCTUnwrap(plan.ops.first { $0.before?.id == b.id })
    XCTAssertEqual(move.after?.minutes, 38)
    XCTAssertEqual(store.block(b.id), b)
    store.propose(plan)
    XCTAssertTrue(env.accept(plan, kept: true))
    XCTAssertEqual(store.block(b.id)?.minutes, 38)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(store.block(b.id)).start, hold.end)
    XCTAssertEqual(store.block(hold.id), hold)
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.block(b.id), b)
    XCTAssertNil(store.redo())
    let next = reopen()
    XCTAssertEqual(next.block(b.id)?.minutes, 38)
    XCTAssertEqual(next.sessions.map(\.id), [focus.id])
    XCTAssertEqual(next.task(task.id)?.isDone, false)
  }

  func testReviewKindsStaySeparate() {
    let g = Goal(title: "Learn")
    var daily = Reflection(kind: .daily, date: at(9), text: "Today")
    daily.goalRatings = [g.id: .mixed]
    let weekly = Reflection(kind: .weekly, date: at(9), text: "This week")
    store.mutate { $0.goals = [g]; $0.reflections = [daily] }
    store.upsert(weekly, in: \.reflections)
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.reflections, [daily])
    XCTAssertNil(store.redo())
    let next = reopen()
    XCTAssertEqual(next.reflections.filter { $0.kind == .daily }.first?.goalRatings[g.id], .mixed)
    XCTAssertEqual(next.reflections.filter { $0.kind == .weekly }.map(\.text), ["This week"])
  }
}

extension ReleaseFlowTests {
  func testPinnedMissTodayIsNamedEvenAfterReview() {
    let task = TaskItem(title: "Draft")
    var block = Block(title: task.title, taskId: task.id, start: at(10), end: at(11))
    block.isPinned = true
    AppClock.override = at(12)
    store.mutate(undoable: false) {
      $0.tasks = [task]
      $0.blocks = [block]
      $0.missedReviewedThrough = self.at(0)
    }
    env.replan()
    XCTAssertNil(store.pendingChangeSet)
    XCTAssertTrue(env.notice?.hasPrefix("Draft is pinned to ") == true && env.notice?.hasSuffix("so Replan left it there") == true, env.notice ?? "")
    // One press unpins it and offers the new time. The booking itself waits for Keep.
    XCTAssertTrue(env.canUnpinMissed)
    env.unpinMissedAndReplan()
    XCTAssertFalse(env.canUnpinMissed)
    XCTAssertEqual(env.store.blocks.first { $0.title == "Draft" }?.isPinned, false)
    let move = env.store.pendingChangeSet?.ops.first { $0.before?.title == "Draft" }
    XCTAssertEqual(move?.kind, .move)
    XCTAssertGreaterThanOrEqual(move?.after?.start ?? .distantPast, AppClock.now)
  }
}

extension ReleaseFlowTests {
  func testNoReviewSlotAfterImpossibleStep() {
    let a = TaskItem(title: "Draft", estimateMinutes: 120)
    var b = TaskItem(title: "Send", estimateMinutes: 30)
    b.dependsOn = [a.id]
    let y = at(10) - 86400
    store.mutate {
      $0.settings.planner.hours = WorkHours(startMinute: 540, endMinute: 600)
      $0.tasks = [a, b]
      $0.blocks = [Block(title: a.title, taskId: a.id, start: y, end: y + 7200),
                   Block(title: b.title, taskId: b.id, start: y + 7200, end: y + 9000)]
    }
    XCTAssertEqual(env.missedItems.count, 2)
    XCTAssertTrue(env.missedItems.allSatisfy { $0.suggested == nil && $0.tomorrow == nil })
  }
}

extension ReleaseFlowTests {
  func testPlanTodayPointsToReplanOnDayOff() {
    let goal = Goal(title: "Reading"), y = at(10) - 86400, today = at(0)
    store.mutate {
      $0.settings.planner.restDays = [today]
      $0.goals = [goal]
      $0.blocks = [Block(title: goal.title, goalId: goal.id, start: y, end: y + 3600)]
    }
    env.present(env.planDay())
    XCTAssertNil(store.pendingChangeSet)
    XCTAssertEqual(env.notice, "Replan can move missed work to a later day")
  }
}

extension ReleaseFlowTests {
  func testOrdinaryExamMoveClearsPreviousMissNotice() {
    let y = at(9) - 86400
    let t = TaskItem(title: "Economics exam", estimateMinutes: 60, dueDate: y)
    store.mutate {
      $0.tasks = [t]
      $0.blocks = [Block(title: t.title, taskId: t.id, start: y, end: y + 3600)]
    }
    env.notice = "Not moved: Gym"
    env.replan()
    XCTAssertEqual(store.pendingChangeSet?.ops.first?.after?.taskId, t.id)
    XCTAssertNil(env.notice)
  }
}

extension ReleaseFlowTests {
  func testDeletedTaskAndGoalLinksDisappearUntilRestored() throws {
    let goal = Goal(title: "Read")
    let task = TaskItem(title: "Chapter", goalId: goal.id)
    var note = Note(text: "Keep these words")
    note.links = [.task(task.id), .goal(goal.id)]
    var entry = Reflection(kind: .note, date: at(9), text: "Keep this entry")
    entry.taskId = task.id
    entry.goalId = goal.id
    store.mutate { $0.goals = [goal]; $0.tasks = [task]; $0.notes = [note]; $0.reflections = [entry] }
    func links() -> [NoteItemRef] { NoteLinks.links(note, store: store, env: env).map(\.ref) }
    XCTAssertEqual(links(), note.links)
    store.delete(task.id, in: \.tasks)
    XCTAssertEqual(links(), [.goal(goal.id)])
    XCTAssertEqual(NoteLinks.label(note, store: store, env: env), "Goal · Read")
    store.delete(goal.id, in: \.goals)
    XCTAssertTrue(links().isEmpty)
    XCTAssertNil(NoteLinks.label(note, store: store, env: env))
    let line = try XCTUnwrap(Journal.items(store).first)
    XCTAssertNil(line.taskId)
    XCTAssertTrue(line.goalIds.isEmpty)
    XCTAssertEqual(line.text, entry.text)
    XCTAssertEqual(store.notes.first?.links, note.links)
    store.restore(goal.id, in: \.goals)
    store.restore(task.id, in: \.tasks)
    XCTAssertEqual(links(), note.links)
    XCTAssertEqual(Journal.items(store).first?.taskId, task.id)
    XCTAssertEqual(Journal.items(store).first?.goalIds, [goal.id])
  }
}

extension ReleaseFlowTests {
  func testWeeklyTickChangesOnlyTodaysSessionAndKeepsEarlierCredit() throws {
    let habit = Habit(title: "Swim", schedule: .timesPerWeek, timesPerWeek: 3, now: at(0))
    store.upsertHabit(habit)
    env.syncHabitTasks()
    let tasks = store.tasks
    XCTAssertEqual(tasks.count, 3)
    let last = try XCTUnwrap(tasks.first?.dueDate)
    let prior = env.calendar.date(byAdding: .day, value: -1, to: last)!
    let booked = try XCTUnwrap(tasks.last)
    let block = Block(title: habit.title, taskId: booked.id, start: last + 36000, end: last + 37800)
    store.mutate { $0.tasks[0].completedAt = prior; $0.blocks.append(block) }
    AppClock.override = last + 40000
    Actions.toggleHabitToday(habit, env: env)
    XCTAssertEqual(store.tasks.filter(\.isDone).map(\.id), [tasks[0].id, booked.id])
    XCTAssertNotNil(store.block(block.id)?.completedAt)
    XCTAssertEqual(env.habitAuto(habit)[last], 1)
    Actions.toggleHabitToday(try XCTUnwrap(store.habits.first), env: env)
    XCTAssertEqual(store.tasks.filter(\.isDone).map(\.id), [tasks[0].id])
    XCTAssertEqual(store.tasks[0].completedAt, prior)
    XCTAssertNil(store.block(block.id)?.completedAt)
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.tasks.filter(\.isDone).map(\.id), [tasks[0].id, booked.id])
  }
}

extension ReleaseFlowTests {
  func testWeeklyTickFollowsTodaysBookingBeforeTheDueDay() throws {
    let habit = Habit(title: "Write", schedule: .timesPerWeek, timesPerWeek: 2, now: at(0))
    store.upsertHabit(habit)
    env.syncHabitTasks()
    let second = try XCTUnwrap(store.tasks.last)
    XCTAssertGreaterThan(try XCTUnwrap(second.dueDate), AppClock.now)
    let b = Block(title: habit.title, taskId: second.id, start: at(8), end: at(9))
    store.mutate { $0.blocks = [b] }
    Actions.toggleHabitToday(habit, env: env)
    XCTAssertEqual(store.tasks.filter(\.isDone).map(\.id), [second.id])
    XCTAssertEqual(store.block(b.id)?.completedAt, AppClock.now)
    Actions.toggleHabitToday(try XCTUnwrap(store.habits.first), env: env)
    XCTAssertFalse(store.tasks.contains(where: \.isDone))
    XCTAssertNil(store.block(b.id)?.completedAt)
  }
}

extension ReleaseFlowTests {
  func testMilestoneLinksCannotReopenADeletedGoal() {
    let goal = Goal(title: "Read")
    let mark = Milestone(goalId: goal.id, title: "Chapter")
    var note = Note(text: "Keep")
    note.links = [.milestone(mark.id)]
    store.mutate { $0.goals = [goal]; $0.milestones = [mark]; $0.notes = [note] }
    func check(_ visible: Bool) {
      let rows = SearchIndex.build(data: store.data, events: [])
      XCTAssertEqual(rows.contains { $0.refId == mark.id }, visible)
      XCTAssertEqual(rows.contains { $0.refId == note.id && $0.body.contains(mark.title) }, visible)
      XCTAssertEqual(NoteLinks.links(note, store: store, env: env).count, visible ? 1 : 0)
      XCTAssertEqual(store.notes.first?.links, note.links)
    }
    check(true)
    store.delete(goal.id, in: \.goals)
    check(false)
    _ = store.undo()
    check(true)
  }
}
