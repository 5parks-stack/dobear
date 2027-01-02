import DoBearCore
@testable import DoBearFocus
import XCTest

@testable import DoBear

/// "Start next" starts the block's session at once: no Start focus sheet, the task's own settings, and an Undo that
/// credits nothing. Uses a scratch store and the inline toast instead of the floating panel.
@MainActor final class StartNextTests: XCTestCase {
  private var folder: URL!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-start-next-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  private func environment() -> (AppEnvironment, Block) {
    let store = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
    let task = TaskItem(title: "Mix episode 2", estimateMinutes: 45)
    let block = Block(title: task.title, taskId: task.id, start: Date().addingTimeInterval(600), end: Date().addingTimeInterval(600 + 45 * 60))
    store.mutate(undoable: false) { d in
      d.settings.focus.showFloatingWidget = false
      d.settings.focus.defaultBlocking = .off
      d.tasks = [task]
      d.blocks = [block]
    }
    return (AppEnvironment(store: store, engine: FocusEngine(chime: { _ in })), block)
  }

  func testStartNextRunsTheSessionWithoutASheet() throws {
    let (env, block) = environment()
    defer { env.engine.cancel() }
    env.startNext(block)
    let session = try XCTUnwrap(env.engine.session)
    XCTAssertEqual(session.blockId, block.id)
    XCTAssertEqual(session.taskId, block.taskId)
    XCTAssertEqual(session.plannedMinutes, 45)
    XCTAssertNil(env.sheet, "no Start focus sheet")
    XCTAssertEqual(env.startedNext, session.id, "Undo is on offer")
  }

  func testUndoEndsTheSessionAndCreditsNothing() {
    let (env, block) = environment()
    env.startNext(block)
    env.undoStartedNext()
    XCTAssertNil(env.engine.session)
    XCTAssertNil(env.startedNext)
    XCTAssertTrue(env.store.sessions.isEmpty)
    XCTAssertNil(env.store.blocks.first?.completedAt)
    XCTAssertFalse(env.store.tasks[0].isDone)
  }

  /// "Keep going" on the Block ended card: a click proposes 15 min straight away, for review. When the time is taken,
  /// nothing is proposed and the owner is told.
  func testKeepGoingProposesFifteenMinutesOrSaysItIsBusy() throws {
    let (env, _) = environment()
    let now = AppCalendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    AppClock.override = now
    defer { AppClock.override = nil }
    let task = try XCTUnwrap(env.store.tasks.first)
    let ended = Block(title: task.title, taskId: task.id, start: now.addingTimeInterval(-3600), end: now)
    env.store.mutate(undoable: false) { $0.blocks = [ended] }
    XCTAssertNil(EndOfBlockFlow.keepGoing(ended, minutes: 15, env: env))
    let after = try XCTUnwrap(env.store.pendingChangeSet?.ops.first?.after)
    XCTAssertEqual(after.end, now.addingTimeInterval(15 * 60))
    XCTAssertEqual(env.store.blocks.first?.end, now, "nothing changes before Keep")

    let (busy, _) = environment()
    let other = Block(title: "Call", start: now.addingTimeInterval(300), end: now.addingTimeInterval(1800), isPinned: true)
    busy.store.mutate(undoable: false) { $0.blocks = [ended, other] }
    let why = try XCTUnwrap(EndOfBlockFlow.keepGoing(ended, minutes: 15, env: busy))
    XCTAssertTrue(why.contains("Call") && why.contains(TimeFormat.time(other.start)), why)
    XCTAssertNil(busy.store.pendingChangeSet)
  }

  /// Back-to-back days are normal: what comes next moves back instead of the button doing nothing.
  func testKeepGoingMovesTheNextTasksBackAndKeepsThem() throws {
    let (env, _) = environment()
    let now = AppCalendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    AppClock.override = now.addingTimeInterval(20)
    defer { AppClock.override = nil }
    env.calendarService = nil; env.remindersService = nil
    let tasks = ["Past paper", "Revise", "Read", "Later"].map { TaskItem(title: $0, estimateMinutes: 30) }
    func block(_ i: Int, _ from: Double) -> Block { Block(title: tasks[i].title, taskId: tasks[i].id, start: now.addingTimeInterval(from * 60), end: now.addingTimeInterval(from * 60 + 1800)) }
    let blocks = [block(0, -30), block(1, 0), block(2, 30), block(3, 120)]
    env.store.mutate(undoable: false) { d in
      d.settings.planner.workDays = Set(1...7)
      d.tasks = tasks; d.blocks = blocks
    }
    XCTAssertNil(EndOfBlockFlow.keepGoing(blocks[0], minutes: 15, env: env))
    XCTAssertTrue(env.accept(try XCTUnwrap(env.store.pendingChangeSet), kept: true))
    func at(_ i: Int) -> [Double] { env.store.blocks.filter { $0.taskId == tasks[i].id }.flatMap { [$0.start.timeIntervalSince(now) / 60, $0.end.timeIntervalSince(now) / 60] } }
    XCTAssertEqual([at(0), at(1), at(2), at(3)], [[-30, 15], [15, 45], [45, 75], [120, 150]])
  }
}

extension StartNextTests {
  func testTickUndoThenStartIgnoresQueuedCompletion() async throws {
    let (env, block) = environment()
    FocusCompletionWatcher.install(env)
    let task = try XCTUnwrap(env.store.task(block.taskId))
    Actions.toggle(task, store: env.store)
    env.store.undo()
    env.startNext(block)
    defer { env.engine.cancel() }
    let id = try XCTUnwrap(env.engine.session?.id)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(env.engine.session?.id, id)
    Actions.toggle(task, store: env.store)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertNil(env.engine.session)
  }
}

extension StartNextTests {
  func testDeliveredReminderCannotRestartFinishedWork() {
    let (env, block) = environment()
    let reminders = BlockNotifications()
    reminders.env = env
    let id = block.id.uuidString
    XCTAssertEqual(reminders.openBlock(id)?.id, block.id)
    Actions.setDone(true, block: block, env: env)
    XCTAssertNil(reminders.openBlock(id))
    env.store.undo()
    XCTAssertEqual(reminders.openBlock(id)?.id, block.id)
    env.store.delete(block.id, in: \.blocks)
    XCTAssertNil(reminders.openBlock(id))
  }
}
