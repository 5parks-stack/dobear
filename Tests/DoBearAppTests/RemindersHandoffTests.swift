import XCTest
@testable import DoBear
@testable import DoBearCore

/// What the app does with a Reminders sync that takes a moment, while the person keeps working.
@MainActor final class RemindersHandoffTests: XCTestCase {
  /// Reminders in memory. `during` runs after the list is read and before the answer arrives.
  private final class List: RemindersService, @unchecked Sendable {
    var rows: [TaskItem] = [], sent: [TaskItem] = [], fails = false, granted = true
    var during: (@MainActor () async -> Void)?
    private var made = 0
    func add(_ title: String, at date: Date) { made += 1; rows.append(TaskItem(title: title, reminderId: "r\(made)", now: date)) }
    func remindersAccess() -> AccessState { granted ? .granted : .denied }
    func requestRemindersAccess() async -> Bool { granted }
    func lists() -> [CalendarInfo] { [] }
    func sync(tasks: [TaskItem], listId: String?) async throws -> [TaskItem] {
      sent = tasks
      var plan = try ReminderMerge.plan(local: tasks, now: Date()) { rows.map { .init(task: $0) } }
      if let during { self.during = nil; await during() }
      if fails { throw CocoaError(.fileReadUnknown) }
      rows.removeAll { plan.deletes.contains($0.reminderId!) }
      for i in plan.writes {
        if plan.tasks[i].reminderId == nil { made += 1; plan.tasks[i].reminderId = "r\(made)"; rows.append(plan.tasks[i]) }
        let at = rows.firstIndex { $0.reminderId == plan.tasks[i].reminderId }!
        rows[at].title = plan.tasks[i].title; rows[at].completedAt = plan.tasks[i].completedAt; rows[at].dueDate = plan.tasks[i].dueDate
        plan.tasks[i].reminderSyncBase = ReminderSyncBase(local: plan.tasks[i], remote: rows[at])
      }
      return plan.tasks
    }
  }

  private var env: AppEnvironment!, folder: URL!
  private let list = List()
  private var store: DataStore { env.store }
  private func task(_ title: String) -> TaskItem? { store.tasks.first { $0.title == title } }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.sync.notesService = nil; env.remindersService = list
    let old = Date().addingTimeInterval(-3600)
    store.mutate(undoable: false) { d in
      d.settings.ai.enabled = false; d.settings.onboardingCompleted = true; d.settings.syncReminders = true
      d.tasks = ["Buy milk", "Call bank", "Pay rent"].map { TaskItem(title: $0, now: old) }
    }
    await env.syncReminders()
    XCTAssertEqual(list.rows.count, 3)
  }
  override func tearDown() async throws { store.saveNow(); env = nil; try FileManager.default.removeItem(at: folder) }

  func testWorkDoneDuringASyncIsKept() async throws {
    let i = list.rows.firstIndex { $0.title == "Buy milk" }!
    list.rows[i].completedAt = Date(); list.rows[i].updatedAt = Date().addingTimeInterval(1)
    list.add("From the phone", at: Date())
    list.during = { [self] in
      store.mutate { d in
        d.tasks.append(TaskItem(title: "Typed meanwhile"))
        for i in d.tasks.indices where d.tasks[i].title == "Call bank" { d.tasks[i].title = "Call the bank"; d.tasks[i].updatedAt = Date() }
      }
      store.delete(task("Pay rent")!.id, in: \.tasks)
    }
    await env.syncReminders()
    XCTAssertTrue(try XCTUnwrap(task("Buy milk")).isDone)
    XCTAssertNotNil(task("Typed meanwhile")); XCTAssertNotNil(task("Call the bank")); XCTAssertNotNil(task("From the phone"))
    XCTAssertNil(task("Pay rent"))
    XCTAssertEqual(store.tasks.count, 4 + 0)
    await env.syncReminders(); await env.syncReminders()
    XCTAssertEqual(Set(list.rows.map(\.title)), ["Buy milk", "Call the bank", "From the phone", "Typed meanwhile"])
    XCTAssertEqual(store.tasks.count, 4)
    // Undo gives back what the person did, not what the sync did.
    _ = store.undo()
    XCTAssertNotNil(task("Pay rent")); XCTAssertNotNil(task("From the phone"))
  }

  func testPrivateWorkStaysHereAndAFailureChangesNothing() async throws {
    var goal = Goal(title: "Private thing"); goal.isPrivate = true
    store.mutate(undoable: false) { d in
      d.goals = [goal]
      d.tasks.append(TaskItem(title: "Quiet", goalId: goal.id))
      var tagged = TaskItem(title: "Tagged"); tagged.tags = ["secret"]; d.tasks.append(tagged)
      d.settings.ai.privateTags = ["secret"]
    }
    await env.syncReminders()
    XCTAssertEqual(list.rows.count, 3)
    XCTAssertFalse(store.tasks.contains { $0.isPrivate }, "marked for the sync only")
    let before = store.data.tasks
    list.fails = true
    await env.syncReminders()
    XCTAssertEqual(store.data.tasks, before)
    XCTAssertNotNil(env.sync.remindersError)
    list.fails = false; list.granted = false
    await env.syncReminders()
    XCTAssertEqual(store.data.tasks, before)
    XCTAssertFalse(env.syncing)
  }
}

extension RemindersHandoffTests {
  func testLateRemindersCannotRepopulateAnErasedPlanner() async throws {
    list.add("From the old list", at: Date())
    list.during = { [self] in
      store.eraseAll()
      store.upsert(TaskItem(title: "Fresh start"), in: \.tasks)
    }
    await env.syncReminders()
    XCTAssertFalse(env.syncing)
    XCTAssertEqual(store.tasks.map(\.title), ["Fresh start"])
    store.saveNow()
    XCTAssertEqual(DataStore(fileURL: store.fileURL, buildTag: nil).tasks.map(\.title), ["Fresh start"])
  }
}

extension RemindersHandoffTests {
  func testArchivingAPrivateGoalKeepsItsWorkOutOfReminders() async throws {
    let goal = Goal(title: "Quiet", isPrivate: true)
    let hidden = TaskItem(title: "Private pages", goalId: goal.id)
    store.mutate { $0.goals.append(goal); $0.tasks.append(hidden) }
    for archived in [false, true, false] {
      store.mutate { $0.goals[0].archived = archived }
      await env.syncReminders()
      XCTAssertFalse(list.rows.contains { $0.title == hidden.title }, "archived = \(archived)")
      XCTAssertNil(store.task(hidden.id)?.reminderId)
    }
    store.mutate { $0.goals[0].isPrivate = false }
    await env.syncReminders()
    XCTAssertEqual(list.rows.filter { $0.title == hidden.title }.count, 1)
  }
}

extension RemindersHandoffTests {
  func testSyncNowDuringAFetchSendsTheNewTaskOnce() async {
    list.during = { [self] in
      store.upsert(TaskItem(title: "Added during fetch"), in: \.tasks)
      await env.syncReminders()
      await env.syncReminders()
    }
    await env.syncReminders()
    XCTAssertEqual(list.rows.filter { $0.title == "Added during fetch" }.count, 1)
    XCTAssertNotNil(task("Added during fetch")?.reminderId)
    XCTAssertFalse(env.syncing)
  }
}

extension RemindersHandoffTests {
  private final class Notes: AppleNotesService, @unchecked Sendable {
    private var first = true
    func automationAccess(ask: Bool) -> AccessState { .granted }
    func fetchNotes() throws -> [AppleNote] {
      if first { first = false; throw CocoaError(.fileReadUnknown) }
      return []
    }
    func createNote(text: String) throws -> AppleNote { throw CocoaError(.fileWriteUnknown) }
    func updateNote(id: String, text: String) throws -> AppleNote { throw CocoaError(.fileWriteUnknown) }
    func deleteNote(id: String) throws { XCTFail() }
  }

  func testNotesRequestDuringFailedPassRetriesAndClearsError() async throws {
    store.updateSettings { $0.syncAppleNotes = true }
    let sync = env.sync
    sync.notesService = Notes()
    sync.syncNotes()
    sync.syncNotes()
    for _ in 0..<200 where sync.notesBusy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(sync.notesBusy)
    XCTAssertNotNil(sync.lastNotesSync)
    XCTAssertNil(sync.notesError)
  }
}

extension RemindersHandoffTests {
  func testEraseClearsPreviousPlannerSyncStatus() {
    let sync = env.sync
    XCTAssertNotNil(sync.lastReminderSync)
    sync.didSyncReminders(error: "Old list")
    sync.notesError = "Old note"
    store.eraseAll()
    XCTAssertNil(sync.lastReminderSync)
    XCTAssertNil(sync.remindersError)
    XCTAssertNil(sync.notesError)
  }
}
