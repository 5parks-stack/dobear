import DoBearCore
import XCTest
@testable import DoBear
@testable import DoBearAI
import DoBearPlanner

/// The cards under For today: what Book does, and what the day's Top Thing may be.
@MainActor final class TodayCardsTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }
  private var coach: CoachProactive { .shared }

  override func setUp() async throws {
    // Mid-morning, so the room left in the day doesn't depend on when the tests run.
    AppClock.override = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-today-cards-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    store.updateSettings { $0.planner.workDays = Set(1...7) }
  }
  override func tearDown() async throws {
    store.propose(nil)
    AppClock.override = nil
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }

  private func addOverdue(_ titles: [String]) {
    store.mutate { d in
      for (i, title) in titles.enumerated() {
        d.tasks.append(TaskItem(title: title, estimateMinutes: 30, dueDate: AppClock.now.addingTimeInterval(Double(-2 - i) * 86400)))
      }
    }
  }
  private func cards() -> [Nudge] { NudgeRules.withDirectActions(coach.nudges(env)).filter { $0.kind == .overdueTask } }

  func testATaskNameInUnscheduledOpensThatTaskInTheTasksTab() async throws {
    let ws = Workspace.shared, list = UserDefaults.standard.string(forKey: TasksPrefs.list)
    defer { ws.inspectedTask = nil; ws.taskQuery = "is:open"; UserDefaults.standard.set(list, forKey: TasksPrefs.list) }
    let task = TaskItem(title: "Post the parcel", estimateMinutes: 20)
    store.upsert(task, in: \.tasks)
    env.screen = .today
    InboxCard.openTask(task.id, env: env)
    await Task.yield()
    let shown = expectation(description: "after the screen switch")
    DispatchQueue.main.async { shown.fulfill() }
    await fulfillment(of: [shown], timeout: 2)
    XCTAssertEqual(env.screen, .tasks)
    XCTAssertEqual(ws.inspectedTask, task.id)
    XCTAssertEqual(ws.taskQuery, "is:unscheduled")
    XCTAssertNil(ws.detail)
  }

  private func unscheduled(missed: Bool, filter: String = "") -> [String] {
    InboxCard.rows(env: env, missed: missed ? TaskRules.missed(blocks: store.blocks, sessions: store.sessions, now: AppClock.now) : [:],
                   topThing: false, anytime: false, sort: InboxSorting.defaultSort.rawValue, filter: filter).map(\.title)
  }

  func testUnscheduledPutsTheMostPressingWorkFirst() {
    let now = AppClock.now
    store.mutate { d in
      func add(_ title: String, due: Double?, age: Double, waits: [UUID] = []) -> UUID {
        var t = TaskItem(title: title, estimateMinutes: 30, dueDate: due.map { now.addingTimeInterval($0 * 86400) })
        t.createdAt = now.addingTimeInterval(-age * 86400)
        t.dependsOn = waits
        d.tasks.append(t)
        return t.id
      }
      _ = add("New idea", due: nil, age: 0)
      _ = add("Old idea", due: nil, age: 9)
      let first = add("Next week", due: 6, age: 1)
      _ = add("Waits for next week", due: -3, age: 1, waits: [first])
      _ = add("Overdue", due: -2, age: 1)
    }
    XCTAssertEqual(unscheduled(missed: false), ["Overdue", "Next week", "Old idea", "New idea", "Waits for next week"])
  }

  func testMissedWorkJoinsUnscheduledOnlyWhenShownAndMovesItsOwnBooking() throws {
    let now = AppClock.now
    let missed = TaskItem(title: "Missed essay", estimateMinutes: 45), later = TaskItem(title: "Booked later", estimateMinutes: 30)
    // Due today, so without its booking it would sit under Anytime today.
    let today = TaskItem(title: "Missed call", estimateMinutes: 15, dueDate: now)
    let loose = TaskItem(title: "Loose", estimateMinutes: 30, dueDate: now.addingTimeInterval(3 * 86400))
    func block(_ t: TaskItem, _ hours: Double) -> Block {
      let start = now.addingTimeInterval(hours * 3600)
      return Block(title: t.title, taskId: t.id, start: start, end: start.addingTimeInterval(Double(t.estimateMinutes) * 60))
    }
    let old = block(missed, -26)
    store.mutate { d in
      d.tasks += [missed, later, today, loose]
      d.blocks += [old, block(later, 30), block(today, -1)]
    }
    XCTAssertEqual(unscheduled(missed: false), ["Loose"])
    XCTAssertEqual(unscheduled(missed: true), ["Missed essay", "Missed call", "Loose"])
    XCTAssertEqual(unscheduled(missed: true, filter: "is:overdue"), ["Missed essay", "Missed call"])

    let dragged = try XCTUnwrap(ScheduleTodayDrop.missedBlock("block:" + old.id.uuidString, store: store))
    ScheduleTodayDrop.rebook(dragged, env: env)
    let mine = store.blocks.filter { $0.taskId == missed.id }
    XCTAssertEqual(mine.map(\.id), [old.id], "the old booking is not left behind")
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(mine.first).start, now)
    XCTAssertEqual(mine.first?.minutes, 45)
    XCTAssertEqual(unscheduled(missed: true), ["Missed call", "Loose"])
    XCTAssertNil(ScheduleTodayDrop.missedBlock("block:" + old.id.uuidString, store: store), "a booking still ahead isn't missed")
  }

  func testANameInTheScheduleOpensThatTaskInTheTasksTab() async throws {
    let ws = Workspace.shared, list = UserDefaults.standard.string(forKey: TasksPrefs.list)
    defer { ws.inspectedTask = nil; ws.detail = nil; ws.taskQuery = "is:open"; UserDefaults.standard.set(list, forKey: TasksPrefs.list) }
    let task = TaskItem(title: "Post the parcel", estimateMinutes: 30), loose = TaskItem(title: "Loose", estimateMinutes: 20)
    let start = AppClock.now.addingTimeInterval(3600)
    let block = Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(1800))
    let free = Block(title: "Reading", start: start.addingTimeInterval(3600), end: start.addingTimeInterval(5400))
    store.mutate { $0.tasks += [task, loose]; $0.blocks += [block, free] }
    env.screen = .today
    XCTAssertTrue(TodayBlockName.open(block, env: env))
    let shown = expectation(description: "after the screen switch")
    DispatchQueue.main.async { shown.fulfill() }
    await fulfillment(of: [shown], timeout: 2)
    XCTAssertEqual(env.screen, .tasks)
    XCTAssertEqual(ws.inspectedTask, task.id)
    XCTAssertEqual(UserDefaults.standard.string(forKey: TasksPrefs.list), TaskRailKey.today, "beside a list it is on")
    XCTAssertNil(ws.detail)
    XCTAssertEqual(TaskRailKey.home(of: loose.id, env: env), TaskRailKey.inbox)
    XCTAssertFalse(TodayBlockName.open(free, env: env), "a booking with no task shows its own details")

    // Over an open window the task opens as a window, so what was open isn't lost.
    env.screen = .today; env.sheet = .daily
    let before = env.screen
    ws.openTask(task.id, env: env)
    XCTAssertEqual(env.screen, before)
    XCTAssertNotNil(ws.detail)
    env.sheet = nil
  }

  func testSuggestChangesOnWhatsChangedGoesToTheChat() throws {
    env.screen = .today
    defer { coach.pendingAsk = nil }
    coach.suggestChanges(env: env)
    XCTAssertEqual(env.screen, .coach)
    let ask = try XCTUnwrap(coach.pendingAsk)
    XCTAssertFalse(ChatIntent.isDayPlanRequest(ask.question), "Coach answers it, not the offline planner")
    store.mutate { $0.settings.ai.enabled = true; $0.settings.ai.provider = .codex }
    env.coachChat.converse(ask.shown, question: ask.question, facts: ask.facts, env: env)
    guard case .user(_, let shown)? = env.coachChat.items.first else { return XCTFail("the request shows in the chat") }
    XCTAssertEqual(shown, "Suggest changes for today")
    XCTAssertNotNil(env.coachChat.runner.preview, "asks before sending, over the chat")
    // Closed without sending: the request stays with a retry, and a second try asks again.
    env.coachChat.runner.preview = nil
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    let id = try XCTUnwrap(env.coachChat.items.first?.id)
    XCTAssertTrue(env.coachChat.failed.contains(id))
    let retry = try XCTUnwrap(env.coachChat.retries[id])
    env.coachChat.converse(retry.shown, question: retry.question, facts: retry.facts, retryOf: id, env: env)
    XCTAssertNotNil(env.coachChat.runner.preview)
    XCTAssertEqual(env.coachChat.items.count, 1, "shown once")
    env.coachChat.clear()
  }

  func testAPastExamIsNotOfferedTimeButALateEssayIs() {
    store.updateSettings { $0.planner.leavePastEventsAlone = true }
    addOverdue(["Economics – Final exam", "Economics essay"])
    XCTAssertEqual(cards().map(\.title), ["Schedule Economics essay"])
  }

  func testBookingSeveralCardsAddsThemUpAndKeepSavesThemAll() throws {
    addOverdue(["Essay", "Tax form", "Call the bank"])
    for left in [3, 2, 1] {
      XCTAssertEqual(cards().count, left)
      coach.perform(.bookSlot, try XCTUnwrap(cards().first), env: env)
    }
    let plan = try XCTUnwrap(store.pendingChangeSet)
    XCTAssertEqual(plan.ops.count, 3)
    XCTAssertEqual(Set(plan.ops.compactMap(\.after?.taskId)).count, 3)
    let times = plan.ops.compactMap(\.after).sorted { $0.start < $1.start }
    for (a, b) in zip(times, times.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, "two bookings share a time") }
    XCTAssertTrue(env.accept(plan, kept: true))
    XCTAssertEqual(store.blocks.count, 3)
    XCTAssertTrue(cards().isEmpty)
  }

  func testDiscardBringsTheCardsBack() throws {
    addOverdue(["Essay", "Tax form"])
    for _ in 0..<2 { coach.perform(.bookSlot, try XCTUnwrap(cards().first), env: env) }
    XCTAssertTrue(cards().isEmpty)
    store.propose(nil)
    XCTAssertEqual(cards().count, 2)
    XCTAssertTrue(store.blocks.isEmpty)
  }

  private func coachPlan(_ title: String, _ change: (inout ChangeSet) -> Void) -> ChangeSet {
    var plan = ChangeSet(source: .ai, title: title, ops: [])
    change(&plan)
    return plan
  }
  private func drop(_ t: TaskItem) -> EditOp {
    var e = EditOp(kind: .drop, subject: t.title, before: "On your list", after: "Deleted", reason: "")
    e.taskId = t.id
    return e
  }

  func testBookJoinsAnotherPlanWaitingForReview() throws {
    addOverdue(["Essay"])
    let start = AppClock.now.addingTimeInterval(86400)
    store.propose(coachPlan("Week") {
      $0.ops = [ChangeOp(kind: .add, before: nil, after: Block(title: "Read", start: start, end: start.addingTimeInterval(1800)), reason: "")]
    })
    coach.perform(.bookSlot, try XCTUnwrap(cards().first), env: env)
    XCTAssertEqual(store.pendingChangeSet?.ops.compactMap { $0.after?.title }, ["Read", "Essay"])
    XCTAssertTrue(cards().isEmpty)
  }

  func testASecondRequestInTheChatAddsToTheFirst() throws {
    addOverdue(["Workout", "Essay", "Tax form"])
    let chat = env.coachChat
    defer { chat.clear() }
    chat.clear()
    let task = Dictionary(uniqueKeysWithValues: store.tasks.map { ($0.title, $0) })
    let start = AppClock.now.addingTimeInterval(86400)
    let first = coachPlan("Move") {
      $0.ops = [ChangeOp(kind: .add, before: nil, after: Block(title: "Essay", taskId: task["Essay"]!.id, start: start, end: start.addingTimeInterval(1800)), reason: "")]
    }
    chat.deliver("Booked.", plan: first, env: env)
    chat.deliver("Deleting.", plan: coachPlan("Delete") { $0.edits = [drop(task["Workout"]!)] }, env: env)
    // Both baskets are one card.
    XCTAssertEqual(chat.decisions.count, 1)
    let card = try XCTUnwrap(chat.items.compactMap { if case .plan(_, let p) = $0 { p } else { nil } }.first)
    XCTAssertEqual(card.changeCount, 2)
    // Review opened, then a third request: it joins what is under review.
    env.proposeCoachPlan(card)
    chat.items.removeAll { if case .plan = $0 { true } else { false } }
    chat.deliver("And this.", plan: coachPlan("Delete") { $0.edits = [drop(task["Tax form"]!)] }, env: env)
    let all = try XCTUnwrap(store.pendingChangeSet)
    XCTAssertEqual(all.changeCount, 3)
    XCTAssertTrue(all.covers(first.id))
    XCTAssertTrue(env.accept(all, kept: true))
    XCTAssertEqual(store.tasks.map(\.title), ["Essay"])
    XCTAssertEqual(store.blocks.map(\.title), ["Essay"])
    XCTAssertTrue(chat.history(in: store).allSatisfy { !$0.text.contains("did not keep") })
  }

  func testTheNewerChangeWinsForTheSameTaskOnly() throws {
    addOverdue(["Essay", "Tax form"])
    let essay = try XCTUnwrap(store.tasks.first { $0.title == "Essay" }), tax = try XCTUnwrap(store.tasks.first { $0.title == "Tax form" })
    let start = AppClock.now.addingTimeInterval(86400)
    func add(_ t: TaskItem, _ from: Date) -> ChangeOp {
      ChangeOp(kind: .add, before: nil, after: Block(title: t.title, taskId: t.id, start: from, end: from.addingTimeInterval(1800)), reason: "")
    }
    store.propose(coachPlan("A") { $0.ops = [add(essay, start), add(tax, start.addingTimeInterval(7200))] })
    store.propose(coachPlan("B") { $0.ops = [add(essay, start.addingTimeInterval(7200))] })
    let ops = try XCTUnwrap(store.pendingChangeSet).ops.compactMap(\.after)
    XCTAssertEqual(ops.count, 2)
    let e = try XCTUnwrap(ops.first { $0.taskId == essay.id }), t = try XCTUnwrap(ops.first { $0.taskId == tax.id })
    XCTAssertEqual(e.start, start.addingTimeInterval(7200))
    XCTAssertTrue(t.start >= e.end || t.end <= e.start, "the waiting change was given another time")
    store.propose(nil)
    XCTAssertNil(store.pendingChangeSet)
  }

  func testAWeekPlannedTwiceDoesNotDoubleGoalTime() throws {
    let goal = Goal(title: "Piano")
    store.mutate { $0.goals = [goal] }
    let start = AppClock.now.addingTimeInterval(86400)
    func week(_ offset: Double) -> ChangeSet {
      ChangeSet(source: .rule, title: "Week", ops: [ChangeOp(kind: .add, before: nil,
        after: Block(title: "Piano", goalId: goal.id, start: start.addingTimeInterval(offset), end: start.addingTimeInterval(offset + 3600)), reason: "")])
    }
    store.propose(week(0), whole: true)
    store.propose(week(7200), whole: true)
    XCTAssertEqual(store.pendingChangeSet?.ops.count, 1)
    // One more hour asked for on its own is an addition.
    store.propose(week(20_000))
    XCTAssertEqual(store.pendingChangeSet?.ops.count, 2)
  }

  func testDeletingTasksWithCoachSurvivesReviewAndDeletes() throws {
    addOverdue(["Workout", "Workout", "Essay"])
    let gone = store.tasks.filter { $0.title == "Workout" }
    let edits = gone.map { t in
      var e = EditOp(kind: .drop, subject: t.title, before: "On your list", after: "Deleted", reason: "")
      e.taskId = t.id
      return e
    }
    var plan = ChangeSet(source: .ai, title: "Delete overdue", ops: [])
    plan.edits = edits
    env.proposeCoachPlan(plan)
    // The window clears a review that changes nothing: this one must stay.
    XCTAssertNotNil(ChangeSetHygiene.effective(store.pendingChangeSet))
    XCTAssertTrue(env.accept(try XCTUnwrap(store.pendingChangeSet), only: CoachProposalText.defaultSelection(plan), kept: true))
    XCTAssertEqual(store.tasks.map(\.title), ["Essay"])
  }

  func testARepeatingReminderAsksOnce() {
    addOverdue(["Workout", "Workout", "workout", "Essay"])
    XCTAssertEqual(cards().count, 2)
  }

  func testTopThingWaitsForTheSeasonToStart() {
    let now = AppClock.now
    let season = Season(title: "Season 1", start: now.addingTimeInterval(4 * 86400), end: now.addingTimeInterval(40 * 86400))
    var goal = Goal(title: "Gym")
    goal.seasonId = season.id
    goal.priority = .must
    let task = TaskItem(title: "Check the plan with a doctor", goalId: goal.id, estimateMinutes: 30)
    store.mutate { d in d.seasons = [season]; d.goals = [goal]; d.tasks = [task] }
    XCTAssertNil(TopThingLogic.suggest(env))
    XCTAssertEqual(TopThingLogic.suggest(env, onlyGoal: goal.id)?.taskId, task.id)
    // Brought forward to today by hand: then it can be today's Top Thing.
    let start = AppClock.now.addingTimeInterval(60)
    store.mutate { $0.blocks = [Block(title: task.title, taskId: task.id, goalId: goal.id, start: start, end: start.addingTimeInterval(1800))] }
    XCTAssertEqual(TopThingLogic.suggest(env)?.taskId, task.id)
    store.mutate { $0.blocks = [] }
    XCTAssertEqual(TopThingLogic.suggest(env, on: now.addingTimeInterval(5 * 86400))?.taskId, task.id)
  }
}

extension TodayCardsTests {
  func testCoachReplanWithOnlyUnplacedWork() {
    let now = AppClock.now, task = TaskItem(title: "Send", estimateMinutes: 30, dueDate: now.addingTimeInterval(3600))
    store.mutate {
      $0.tasks = [task]
      $0.blocks = [
        Block(title: task.title, taskId: task.id, start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-1800)),
        Block(title: "Busy", kind: .hold, start: now, end: now.addingTimeInterval(30 * 86400))
      ]
    }
    let chat = env.coachChat
    chat.clear()
    defer { chat.clear() }
    chat.appendPlan(env.replanDayPlan().changeSet, message: "", whole: true, env: env)
    XCTAssertEqual(store.data.notPlaced, [task.id])
    guard case .coach(_, let answer) = chat.items.last else { return XCTFail("Missing answer") }
    XCTAssertEqual(answer, "Nothing fits · 1 not placed")
  }
}

extension TodayCardsTests {
  func testLocalDayAnswerCountsMovedGoalTime() {
    let now = AppClock.now, goal = Goal(title: "Study")
    store.mutate {
      $0.goals = [goal]
      $0.blocks = [Block(title: goal.title, goalId: goal.id, start: now.addingTimeInterval(-86400), end: now.addingTimeInterval(-84600))]
    }
    let chat = env.coachChat
    chat.clear()
    defer { chat.clear() }
    let words = "Plan today!"
    guard ChatIntent.isDayPlanRequest(words) else { return XCTFail("Expected a local request") }
    chat.converse(words, question: words, env: env)
    XCTAssertTrue(chat.items.contains { if case .coach(_, let answer) = $0 { return answer.contains("1 block today") }; return false })
  }
}

extension TodayCardsTests {
  func testMissedCardBooksReviewBalance() throws {
    let now = AppClock.now, task = TaskItem(title: "Draft", estimateMinutes: 60)
    let b = Block(title: task.title, taskId: task.id, start: now - 4500, end: now - 900)
    var session = FocusSession(title: task.title, blockId: b.id, start: b.start, plannedMinutes: 60)
    session.end = b.start + 3000
    store.mutate { $0.tasks = [task]; $0.blocks = [b]; $0.sessions = [session] }
    let card = try XCTUnwrap(NudgeRules.evaluate(coach.context(env)).first { $0.kind == .missedBlock })
    XCTAssertEqual(card.slot?.duration, 600)
    XCTAssertEqual(card.slot?.duration, env.missedItems.first?.suggested?.duration)
    let moved = try XCTUnwrap(coach.bookChange(card, env: env)?.ops.first?.after)
    XCTAssertEqual(moved.start, card.slot?.start)
    XCTAssertEqual(moved.end, card.slot?.end)
  }
}

extension TodayCardsTests {
  func testLooseReplanKeepsTitleOutOfChat() {
    let now = AppClock.now
    store.mutate { $0.blocks = [Block(title: "Secret", start: now - 86400, end: now - 84600)] }
    let chat = env.coachChat
    defer { chat.clear() }
    chat.replanOffline(env)
    guard case .coach(_, let reply) = chat.items.last else { return XCTFail() }
    XCTAssertTrue(reply.contains("no task or goal"))
    XCTAssertFalse(reply.contains("Secret"))
  }
}

extension TodayCardsTests {
  func testStaleFillWhenBusy() {
    let now = AppClock.now
    store.mutate { $0.blocks = [Block(title: "Busy", kind: .hold, start: now, end: now + 86400)] }
    coach.perform(.fillDay, nil, env: env)
    XCTAssertEqual(env.notice, "No longer enough spare time")
  }
}

extension TodayCardsTests {
  /// "Plan my week again" books what the Plan week button would, not just the one missed block.
  func testTypedWeekPlanMatchesThePlanWeekButton() {
    let now = AppClock.now, goal = Goal(title: "Study")
    store.mutate {
      $0.goals = [goal]
      $0.tasks = ["Research", "Slides", "Pay rent"].map { TaskItem(title: $0, goalId: $0 == "Pay rent" ? nil : goal.id, estimateMinutes: 30) }
      $0.blocks = [Block(title: "Slides", taskId: $0.tasks[1].id, goalId: goal.id, start: now - 86400, end: now - 84600)]
    }
    let button = env.planner.plan(.week(now), .pick).changeSet.ops.compactMap(\.after).filter { $0.start >= now }.count
    let chat = env.coachChat
    chat.clear()
    defer { chat.clear() }
    let words = "Plan my week again"
    guard ChatIntent.isWeekPlanRequest(words), button > 0 else { return XCTFail("Expected a local request with room this week") }
    chat.converse(words, question: words, env: env)
    XCTAssertTrue(chat.items.contains { if case .coach(_, let answer) = $0 { return answer.contains("room for \(button) ") }; return false })
    for other in ["plan my week around the exam", "plan next week", "how do I plan my week?", "don't plan my week", "plan my week but keep Friday free"] {
      XCTAssertFalse(ChatIntent.isWeekPlanRequest(other), other)
    }
  }

  func testLocalPlanPointsToLaterMove() {
    let now = AppClock.now, t = TaskItem(title: "Outline")
    store.mutate {
      $0.tasks = [t]
      $0.blocks = [Block(title: t.title, taskId: t.id, start: now - 86400, end: now - 84600),
                   Block(title: "Shift", kind: .hold, start: now, end: now + 43200)]
    }
    let chat = env.coachChat
    defer { chat.clear() }
    guard ChatIntent.isDayPlanRequest("Plan today!") else { return XCTFail() }
    chat.converse("Plan today!", question: "Plan today!", env: env)
    guard case .coach(_, let reply) = chat.items.last else { return XCTFail() }
    XCTAssertTrue(reply.contains("Replan can move"))
  }
}
