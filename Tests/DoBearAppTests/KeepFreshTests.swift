import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear
@testable import DoBearAI

/// At Keep the newest thing the person did wins, a card's Book never double-books, and split parts stay as shown.
@MainActor final class KeepFreshTests: XCTestCase {
  private var folder: URL!, env: AppEnvironment!, monday: Date!
  private var store: DataStore { env.store }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-keep-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    monday = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21))!
    AppClock.override = at(0, 8)
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 9 * 60, endMinute: 18 * 60))
      d.settings.planner.answerPlanning()
    }
  }
  override func tearDown() async throws { store.propose(nil); AppClock.override = nil; env = nil; try? FileManager.default.removeItem(at: folder) }

  private func at(_ day: Int, _ hour: Double) -> Date {
    env.calendar.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: env.calendar.date(byAdding: .day, value: day, to: monday)!)!
  }
  private func task(_ title: String, _ minutes: Int = 60) -> TaskItem {
    let t = TaskItem(title: title, estimateMinutes: minutes)
    store.mutate(undoable: false) { $0.tasks.append(t) }
    return t
  }
  private func change(_ id: UUID, _ body: (inout TaskItem) -> Void) {
    store.mutate(undoable: false) { d in body(&d.tasks[d.tasks.firstIndex { $0.id == id }!]) }
  }
  private func add(_ t: TaskItem, _ from: Double, _ minutes: Int = 60, day: Int = 0) -> ChangeOp {
    ChangeOp(kind: .add, before: nil, after: Block(title: t.title, taskId: t.id, start: at(day, from),
                                                   end: at(day, from).addingTimeInterval(Double(minutes) * 60)), reason: "Fits")
  }
  private func propose(_ ops: [ChangeOp], source: ChangeSource = .rule) {
    store.propose(ChangeSet(source: source, title: "Plan", ops: ops, createdAt: AppClock.now))
  }
  @discardableResult private func keep(only: Set<UUID>? = nil) -> Bool {
    env.accept(store.pendingChangeSet!, only: only, kept: true)
  }
  private func booked(_ t: TaskItem) -> [Block] { store.blocks.filter { $0.taskId == t.id }.sorted { $0.start < $1.start } }

  // MARK: Stale work

  func testFinishedDeletedAndWaitingTasksAreSkippedAndTheRestKept() {
    let bank = task("Bank call"), old = task("Old form"), reply = task("Reply"), essay = task("Essay")
    propose([add(bank, 9), add(old, 10), add(reply, 11), add(essay, 12)])
    change(bank.id) { $0.status = .done; $0.completedAt = self.at(0, 8) }
    change(old.id) { $0.deletedAt = self.at(0, 8) }
    change(reply.id) { $0.status = .waiting }
    change(essay.id) { $0.title = "Essay draft" }
    XCTAssertTrue(keep())
    XCTAssertEqual(booked(essay).count, 1, "a rename alone is not stale")
    XCTAssertTrue(booked(bank).isEmpty && booked(old).isEmpty && booked(reply).isEmpty)
    for line in ["Bank call is already done", "Old form was deleted", "Reply is waiting"] {
      XCTAssertTrue(env.notice?.contains(line) == true, env.notice ?? "")
    }
  }

  func testAlreadyBookedByHandIsSkippedButMoreSessionsMayStillBeAdded() {
    let call = task("Call"), report = task("Report", 180)
    propose([add(call, 9), add(report, 10, 180)])
    store.mutate(undoable: false) { d in
      d.blocks.append(self.add(call, 14).after!)
      d.blocks.append(self.add(report, 15).after!)
    }
    XCTAssertTrue(keep())
    XCTAssertEqual(booked(call).count, 1)
    XCTAssertEqual(booked(report).count, 2)
    XCTAssertTrue(env.notice?.contains("Call is already booked") == true, env.notice ?? "")
  }

  func testRestDayHoursAndRulesChangedSinceAreSkipped() {
    let rest = task("Rest item"), late = task("Late item"), hand = task("Hand item")
    var placed = add(hand, 16)
    placed.handPlaced = true
    propose([add(rest, 9, 60, day: 1), add(late, 17), placed])
    store.mutate(undoable: false) { d in
      d.settings.planner.restDays = [self.at(1, 0)]
      d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 16 * 60)
    }
    XCTAssertTrue(keep())
    XCTAssertTrue(booked(rest).isEmpty && booked(late).isEmpty)
    XCTAssertEqual(booked(hand).count, 1, "placed by hand")
    XCTAssertTrue(env.notice?.contains("Rest item falls on a rest day") == true, env.notice ?? "")
    XCTAssertTrue(env.notice?.contains("Late item is outside your work hours") == true, env.notice ?? "")
  }

  func testATimeAlreadyOutsideHoursWhenProposedIsKept() {
    let evening = task("Evening")
    propose([add(evening, 20)], source: .ai)
    XCTAssertTrue(keep())
    XCTAssertEqual(booked(evening).count, 1)
  }

  func testAStepMovedAheadOfWhatItNeedsIsSkipped() {
    let first = task("Draft"), second = task("Send")
    change(second.id) { $0.dependsOn = [first.id] }
    let draft = add(first, 9)
    propose([draft, add(second, 11)])
    store.mutate(undoable: false) { $0.blocks.append(self.add(first, 14).after!) }
    XCTAssertTrue(keep(only: Set(store.pendingChangeSet!.ops.dropFirst().map(\.id))) == false)
    XCTAssertTrue(booked(second).isEmpty)
    XCTAssertTrue(env.notice?.contains("Send would come before Draft") == true, env.notice ?? "")
  }

  func testKeepingOnlyTheEarlierStepNeverPutsItAfterTheNextOne() {
    let first = task("Draft"), second = task("Send")
    change(second.id) { $0.dependsOn = [first.id] }
    let a = add(first, 9).after!, b = add(second, 11).after!
    store.mutate(undoable: false) { $0.blocks = [a, b] }
    func move(_ old: Block, _ hour: Double, _ day: Int = 0) -> ChangeOp {
      var new = old; new.start = at(day, hour); new.end = new.start.addingTimeInterval(old.duration)
      return ChangeOp(kind: .move, before: old, after: new, reason: "Didn’t fit")
    }
    let moves = [move(a, 13), move(b, 15)]
    propose(moves)
    XCTAssertFalse(keep(only: [moves[0].id]))
    XCTAssertEqual(booked(first).first?.start, a.start)
    XCTAssertTrue(env.notice?.contains("Draft would end after Send starts") == true, env.notice ?? "")
    propose(moves)
    XCTAssertTrue(keep())
    XCTAssertEqual([booked(first)[0].start, booked(second)[0].start], [at(0, 13), at(0, 15)])
    // A later step that was itself missed is no reason to hold the first one back.
    AppClock.override = at(1, 8)
    let again = [move(booked(first)[0], 9, 1), move(booked(second)[0], 11, 1)]
    propose(again)
    XCTAssertTrue(keep(only: [again[0].id]))
    XCTAssertEqual(booked(first).first?.start, at(1, 9))
  }

  func testARefusedStepHoldsBackTheStepsAfterIt() {
    let steps = ["One", "Two", "Three", "Four"].map { task($0) }
    for i in 1..<4 { change(steps[i].id) { $0.dependsOn = [steps[i - 1].id] } }
    let old = (0..<4).map { add(steps[$0], 14 + Double($0)).after! }
    store.mutate(undoable: false) { $0.blocks = old }
    let moves = old.map { b in
      var new = b; new.start = b.start.addingTimeInterval(-5 * 3600); new.end = b.end.addingTimeInterval(-5 * 3600)
      return ChangeOp(kind: .move, before: b, after: new, reason: "Earlier")
    }
    propose(moves)
    XCTAssertFalse(keep(only: Set(moves.dropFirst().map(\.id))), "without the first, none of them can come forward")
    XCTAssertEqual(steps.map { booked($0)[0].start }, old.map(\.start))
    propose(moves)
    XCTAssertTrue(keep())
    XCTAssertEqual(steps.map { booked($0)[0].start }, moves.map { $0.after!.start })
  }

  // MARK: Card bookings

  private func cardBook(_ t: TaskItem, _ hour: Double) throws -> ChangeSet {
    var nudge = Nudge(id: "n." + t.title, kind: .overdueTask, title: t.title, detail: "", actions: [.bookSlot],
                      fact: CoachFact(text: "", plainText: "", goalIDs: [], taskIDs: [t.id], blockIDs: []),
                      blockID: nil, taskID: t.id, goalID: nil, weight: 1)
    nudge.slot = DateInterval(start: at(0, hour), duration: 3600)
    return try XCTUnwrap(CoachProactive.shared.bookChange(nudge, env: env))
  }

  func testACardBookingWhoseTimeWasTakenOffersTheNextOne() throws {
    let call = task("Call")
    store.propose(try cardBook(call, 9))
    store.mutate(undoable: false) { $0.blocks.append(Block(title: "Meeting", start: self.at(0, 9), end: self.at(0, 10))) }
    XCTAssertFalse(keep())
    XCTAssertTrue(booked(call).isEmpty, "never double-booked")
    XCTAssertEqual(store.pendingChangeSet?.ops.first?.after?.start, at(0, 10), env.notice ?? "")
    XCTAssertTrue(keep())
    XCTAssertEqual(booked(call).count, 1)
  }

  func testACardBookingWithNoTimeLeftBeforeItIsDueSaysSo() throws {
    let call = task("Call")
    change(call.id) { $0.dueDate = self.at(0, 10) }
    store.propose(try cardBook(call, 9))
    store.mutate(undoable: false) { $0.blocks.append(Block(title: "Meeting", start: self.at(0, 9), end: self.at(0, 10))) }
    XCTAssertFalse(keep())
    XCTAssertNil(store.pendingChangeSet)
    XCTAssertTrue(env.notice?.contains("that time has gone") == true, env.notice ?? "")
  }

  func testHandChangesMayStillOverlap() {
    let call = task("Call")
    store.mutate(undoable: false) { $0.blocks.append(Block(title: "Meeting", start: self.at(0, 9), end: self.at(0, 10))) }
    env.applyChangeSet(ChangeSet(source: .user, title: "Drag", ops: [add(call, 9)]))
    XCTAssertEqual(booked(call).count, 1)
  }

  // MARK: Split parts

  private func plan(_ t: TaskItem) -> ChangeSet {
    Planner.planWeek(input: env.input(DateInterval(start: at(0, 0), end: at(7, 0)))).changeSet
  }
  /// Three free hours a day until Wednesday night, so a long task has to be split.
  private func fragmented(_ minutes: Int, choice: SplitChoice?, auto: Bool) -> TaskItem {
    var t = TaskItem(title: "Long essay", estimateMinutes: minutes, dueDate: at(2, 0))
    t.splitChoice = choice
    store.mutate(undoable: false) { d in
      d.settings.planner.splitLongTasksAutomatically = auto
      d.settings.planner.bufferMinutes = 0
      d.tasks.append(t)
      for day in 0..<3 {
        d.blocks.append(Block(title: "Busy", start: self.at(day, 10), end: self.at(day, 11)))
        d.blocks.append(Block(title: "Busy", start: self.at(day, 12), end: self.at(day, 18)))
      }
    }
    return t
  }

  private func checkPartsKeptAsShown(_ minutes: Int, choice: SplitChoice?, auto: Bool, atLeast: Int) {
    let t = fragmented(minutes, choice: choice, auto: auto)
    let shown = plan(t)
    store.propose(shown)
    let parts = shown.ops.compactMap(\.after).sorted { $0.start < $1.start }
    XCTAssertGreaterThanOrEqual(parts.count, atLeast)
    XCTAssertTrue(keep())
    XCTAssertEqual(booked(t).map(\.minutes), parts.map(\.minutes))
    XCTAssertEqual(booked(t).reduce(0) { $0 + $1.minutes }, minutes)
  }
  func testTheTasksOwnSplitKeepsTheShownParts() { checkPartsKeptAsShown(100, choice: .split, auto: false, atLeast: 2) }
  func testAutomaticSplitKeepsThreeShownParts() { checkPartsKeptAsShown(170, choice: nil, auto: true, atLeast: 3) }

  func testOneTakenPartDropsAllUnlessPartsWerePicked() {
    let t = fragmented(170, choice: nil, auto: true)
    let shown = plan(t)
    let first = shown.ops[0].after!
    store.propose(shown)
    store.mutate(undoable: false) { $0.blocks.append(Block(title: "New", start: first.start, end: first.end)) }
    XCTAssertFalse(keep())
    XCTAssertTrue(booked(t).isEmpty)
    XCTAssertTrue(env.notice?.contains("Long essay was not booked") == true, env.notice ?? "")
    store.propose(shown)
    XCTAssertTrue(keep(only: Set(shown.ops.dropFirst().map(\.id))))
    XCTAssertEqual(booked(t).map(\.minutes), shown.ops.dropFirst().compactMap(\.after).sorted { $0.start < $1.start }.map(\.minutes))
  }
}

private final class ChangingCalendar: CalendarService, @unchecked Sendable {
  var access = AccessState.granted
  var read: () -> [ExternalEvent] = { [] }
  func calendarAccess() -> AccessState { access }
  func requestCalendarAccess() async -> Bool { false }
  func calendars() -> [CalendarInfo] {
    [CalendarInfo(id: "c", title: "Work", sourceTitle: "", colorHex: "", isWritable: false)]
  }
  func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] { read() }
  func ensureDoBearCalendar(existingId: String?) throws -> String { "d" }
  func upsertMirror(of block: Block, calendarId: String) throws -> String { "m" }
  func deleteMirror(eventId: String) throws {}
  func onChange(_ handler: @escaping @Sendable () -> Void) {}
}

extension KeepFreshTests {
  func testWithdrawingCalendarAccessInvalidatesAnOutstandingFetch() async throws {
    let service = ChangingCalendar()
    env.calendarService = service
    env.selectedDate = AppClock.now
    var leave = ExternalEvent(id: "leave", calendarId: "c", calendarTitle: "Work", title: "Leave",
                              start: at(0, 0), end: at(1, 0), isAllDay: true, isPrivate: false)
    leave.busyAllDay = true
    env.events = [leave]
    env.allDayQuestion = leave
    let read = expectation(description: "Calendar read finished")
    service.read = { read.fulfill(); return [leave] }
    env.refreshEvents()
    // The main actor cannot publish the in-flight read until this test yields.
    service.access = .denied
    env.refreshEvents()
    XCTAssertTrue(env.calendars.isEmpty)
    XCTAssertNil(env.allDayQuestion)
    await fulfillment(of: [read], timeout: 2)
    try await Task.sleep(for: .milliseconds(100))
    let range = DateInterval(start: leave.start, end: leave.end)
    XCTAssertTrue(env.input(range).events.isEmpty)
    XCTAssertTrue(env.busyForCoach(range).isEmpty)
    XCTAssertTrue(env.events.isEmpty)
    XCTAssertNil(env.allDayQuestion)
  }

  func testMovedOccurrenceAtKeepOnlyCancelsTheClashingBooking() {
    let service = ChangingCalendar()
    env.calendarService = service
    let a = task("One"), b = task("Two")
    var meeting = ExternalEvent(id: "series/2", calendarId: "c", calendarTitle: "Work", title: "Meeting",
                                start: at(0, 15), end: at(0, 16), isAllDay: false, isPrivate: false)
    env.events = [meeting]
    propose([add(a, 10), add(b, 13)])
    meeting.start = at(0, 10)
    meeting.end = at(0, 11)
    service.read = { [meeting] }
    XCTAssertTrue(keep())
    XCTAssertTrue(booked(a).isEmpty)
    XCTAssertEqual(booked(b).map(\.start), [at(0, 13)])
  }
}

extension KeepFreshTests {
  func testEraseDropsBusyTimesAndOutstandingCalendarReads() async throws {
    let service = ChangingCalendar()
    env.calendarService = service
    env.selectedDate = AppClock.now
    let meeting = ExternalEvent(id: "old", calendarId: "c", calendarTitle: "Work", title: "Meeting",
                                start: at(0, 11), end: at(0, 12), isAllDay: false, isPrivate: false)
    let range = DateInterval(start: at(0, 0), end: at(1, 0))
    service.read = { [meeting] }
    env.refreshEvents()
    for _ in 0..<100 where env.input(range).events.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(env.input(range).events.map(\.id), [meeting.id])
    let read = expectation(description: "Second read")
    service.read = { read.fulfill(); return [meeting] }
    env.refreshEvents()
    SetupReset.erase(env, removeEvents: false)
    XCTAssertTrue(env.input(range).events.isEmpty)
    XCTAssertTrue(env.calendars.isEmpty)
    await fulfillment(of: [read], timeout: 2)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertTrue(env.events.isEmpty)
    XCTAssertTrue(env.input(range).events.isEmpty)
  }

  func testAccessChangeAlsoClearsPreviouslyLoadedMeetings() async throws {
    let service = ChangingCalendar()
    env.calendarService = service
    env.remindersService = nil
    env.sync.refreshAccess()
    env.selectedDate = AppClock.now
    let meeting = ExternalEvent(id: "series/1", calendarId: "c", calendarTitle: "Work", title: "Meeting",
                                start: at(0, 11), end: at(0, 12), isAllDay: false, isPrivate: false)
    let range = DateInterval(start: at(0, 0), end: at(1, 0))
    service.read = { [meeting] }
    env.refreshEvents()
    for _ in 0..<50 where env.input(range).events.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(env.input(range).events.map(\.id), [meeting.id])
    service.access = .denied
    XCTAssertTrue(env.busyForCoach(range).isEmpty)
    env.sync.refreshAccess()
    XCTAssertTrue(env.input(range).events.isEmpty)
    XCTAssertTrue(env.calendars.isEmpty)
  }
}

extension KeepFreshTests {
  func testCoachCannotFileWorkInAListDeletedBeforeKeep() throws {
    let old = TaskLists.create("Original", store: store)
    let gone = TaskLists.create("Gone", store: store)
    let existing = task("Already here")
    change(existing.id) { $0.listId = old.id }
    var move = EditOp(kind: .list, subject: existing.title, before: old.name, after: gone.name, reason: "Move")
    move.taskId = existing.id
    move.listId = gone.id
    var new = TaskItem(title: "New")
    new.listId = gone.id
    var create = EditOp(kind: .create, subject: new.title, before: "", after: new.title, reason: "Add")
    create.parts = [new]
    var plan = ChangeSet(source: .ai, title: "File", ops: [])
    plan.edits = [move, create]
    store.propose(plan)
    TaskLists.delete(gone.id, store: store)
    XCTAssertTrue(keep())
    XCTAssertEqual(store.task(existing.id)?.listId, old.id)
    XCTAssertNil(try XCTUnwrap(store.task(new.id)).listId)
    XCTAssertFalse(move.stillValid(in: store.data))
    move.listId = nil
    XCTAssertTrue(move.stillValid(in: store.data), "Taking a task out of its list is still allowed")
  }
}

extension KeepFreshTests {
  func testCoachSplitFollowsTaskUpFromADeletedList() throws {
    let parent = TaskLists.create("Parent", store: store)
    let gone = TaskLists.create("Gone", parent: parent.id, store: store)
    let original = task("Essay", 120)
    change(original.id) { $0.listId = gone.id }
    var split = EditOp(kind: .split, subject: original.title, before: "", after: "Two tasks", reason: "Plan")
    split.taskId = original.id
    split.parts = ["Draft", "Proof"].map { name in
      var part = TaskItem(title: name)
      part.listId = gone.id
      return part
    }
    var plan = ChangeSet(source: .ai, title: "Split", ops: [])
    plan.edits = [split]
    store.propose(plan)
    TaskLists.delete(gone.id, store: store)
    XCTAssertTrue(keep())
    XCTAssertEqual(store.tasks.map(\.listId), [parent.id, parent.id])
  }
}
