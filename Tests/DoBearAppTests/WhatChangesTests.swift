import DoBearAI
@testable import DoBearFocus
import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// What each action does to every figure on every screen. Each test does one thing the way the app
/// does it, then lists all the figures that moved: a figure that should have moved and didn't, or moved and shouldn't,
/// fails. After every step the figures are also worked out a second way (`FiguresCheck.wrong`).
@MainActor final class WhatChangesTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }
  private var cal: Calendar { env.calendar }
  private var monday = Date()
  private var goal: Goal!, other: Goal!

  /// Day 0 is Monday. "Now" is Wednesday 10:00, far enough ahead that deleting work never meets the real clock.
  private func at(_ day: Int, _ hour: Double) -> Date {
    cal.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: cal.date(byAdding: .day, value: day, to: monday)!)!
  }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-changes-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    monday = cal.dateInterval(of: .weekOfYear, for: cal.date(from: DateComponents(year: 2040, month: 5, day: 16))!)!.start
    while cal.component(.weekday, from: monday) != 2 { monday = cal.date(byAdding: .day, value: 1, to: monday)! }
    AppClock.override = at(2, 10)
    let season = Season(title: "Season", start: at(-14, 0), end: at(70, 0))
    goal = Goal(seasonId: season.id, title: "Exam", now: season.start)
    goal.progressMeasure = .hours; goal.targetHours = 10
    other = Goal(seasonId: season.id, title: "Gym", now: season.start)
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
      d.settings.planner.avoidsMeals = false
      d.settings.planner.workDays = [2, 3, 4, 5, 6]
      d.seasons = [season]
      d.goals = [self.goal, self.other]
    }
    env.selectedDate = AppClock.now
  }
  override func tearDown() async throws {
    AppClock.override = nil
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }

  // MARK: Helpers

  /// Does `action`, and checks that exactly `expected` moved (names may leave out what every screen shares: see `spread`).
  private func expect(_ expected: [String: Double], undo: Bool = true, file: StaticString = #filePath, line: UInt = #line, _ action: () -> Void) {
    let before = FiguresCheck(env)
    action()
    let after = FiguresCheck(env)
    XCTAssertEqual(after.wrong, [], "worked out a second way", file: file, line: line)
    let moved = after.changes(since: before)
    for key in Set(moved.keys).union(expected.keys).sorted() where abs((moved[key] ?? 0) - (expected[key] ?? 0)) > 1.01 {
      XCTFail("\(key) moved by \(FiguresCheck.text(moved[key] ?? 0)), should move by \(FiguresCheck.text(expected[key] ?? 0))", file: file, line: line)
    }
    guard undo else { return }
    XCTAssertNil(store.undo(), file: file, line: line)
    XCTAssertEqual(FiguresCheck(env).changes(since: before), [:], "undo puts every figure back", file: file, line: line)
    XCTAssertNil(store.redo(), file: file, line: line)
    XCTAssertEqual(FiguresCheck(env).changes(since: after), [:], "redo", file: file, line: line)
  }
  /// The same change on every screen that shows the figure.
  private func planned(_ minutes: Double, soFar: Double = 0, goal name: String? = "Exam", today: Bool = true) -> [String: Double] {
    var out = ["Weekly review: planned", "Insights: planned this week", "Insights chart: planned this week", "Insights areas: planned this week"]
      .reduce(into: [String: Double]()) { $0[$1] = minutes }
    if today { out["Daily review: planned"] = minutes }
    if let name { out["Goals: \(name): planned this week"] = minutes; out["Insights: \(name): planned so far this week"] = soFar }
    return out.filter { $0.value != 0 }
  }
  private func done(_ minutes: Double, goal name: String? = "Exam", today: Bool = true) -> [String: Double] {
    var out = ["Weekly review: done", "Insights chart: done this week", "Insights areas: done this week"].reduce(into: [String: Double]()) { $0[$1] = minutes }
    if today { out["Daily review: done"] = minutes }
    if let name {
      for key in ["Goals: \(name): done this week", "Goals: \(name): done in all", "Support area: \(name): done this week", "Insights: \(name): done this week",
                  "Goal page: \(name): done this season", "Season recap: \(name): done this season"] { out[key] = minutes }
      if name == "Exam" { out["Goals: Exam: progress %"] = minutes / 6 }  // of 10 hours
    }
    return out
  }
  private func focus(_ minutes: Double) -> [String: Double] {
    ["Weekly review: focus", "Daily review: focus", "Insights: focus this week", "Insights chart: focus by hour", "Season recap: focus"].reduce(into: [:]) { $0[$1] = minutes }
  }
  private func day(_ name: String, _ parts: [String: Double]) -> [String: Double] {
    var out = [String: Double]()
    for (part, v) in parts { out["Calendar \(name): \(part)"] = v; if name == "Wed" { out["Today: \(part)"] = v } }
    return out
  }
  private func all(_ parts: [String: Double]...) -> [String: Double] { parts.reduce(into: [:]) { $0.merge($1) { $0 + $1 } }.filter { $0.value != 0 } }

  @discardableResult private func addTask(_ title: String = "Revise", minutes: Int = 60, due: Date? = nil, goal: Goal? = nil) -> TaskItem {
    let task = TaskItem(title: title, goalId: (goal ?? self.goal).id, estimateMinutes: minutes, dueDate: due)
    store.upsert(task, in: \.tasks)
    return task
  }
  @discardableResult private func book(_ task: TaskItem?, _ start: Date, minutes: Double = 60, kind: BlockKind = .task) -> Block {
    let b = Block(title: task?.title ?? "Block", taskId: task?.id, goalId: task?.goalId ?? (kind == .task ? goal.id : nil), kind: kind, start: start, end: start.addingTimeInterval(minutes * 60))
    env.apply(.add, before: nil, after: b, reason: "Add block")
    return b
  }
  private func event(_ start: Date, minutes: Double = 60, id: String = "e") -> ExternalEvent {
    ExternalEvent(id: id, calendarId: "c", calendarTitle: "Work", title: "Meeting", start: start, end: start.addingTimeInterval(minutes * 60), isAllDay: false, isPrivate: false)
  }
  /// What the focus engine and `TimeRuleFlow` do when a session ends.
  private func focused(_ block: Block, minutes: Double, from: Date, paused: Double = 0, rounds: Bool = false) {
    var s = FocusSession(title: block.title, blockId: block.id, taskId: block.taskId, goalId: block.goalId, start: from, plannedMinutes: Int(minutes))
    s.end = from.addingTimeInterval(minutes * 60)
    s.subtaskId = block.subtaskId
    s.pausedSeconds = paused * 60
    if rounds { s.pomodoro = .classic }
    store.mutate(undoable: false) { $0.sessions.append(s) }
    TimeRuleFlow.sessionEnded(s, env: env)
  }
  private let openTasks = "Tasks: open"
  private func listChange(_ before: FiguresCheck) -> [String: Double] { FiguresCheck(env).changes(since: before).filter { $0.key.hasPrefix("Sidebar") } }

  // MARK: Meetings

  func testAnEventTakesFreeTimeAndNothingElse() {
    expect(day("Wed", ["free": -60, "work hours left after meetings": -60]), undo: false) { env.events = [event(at(2, 14))] }
    expect(day("Wed", ["free": -30, "work hours left after meetings": -30]), undo: false) { env.events = [event(at(2, 14), minutes: 90)] }
    expect(all(day("Wed", ["free": 90, "work hours left after meetings": 90]), day("Thu", ["free": -90, "work hours left after meetings": -90])), undo: false) {
      env.events = [event(at(3, 14), minutes: 90)]
    }
    expect(day("Thu", ["free": 90, "work hours left after meetings": 90]), undo: false) { env.events = [] }
  }
  func testOverlappingEventsCountOnceAndOutsideWorkHoursNotAtAll() {
    expect(day("Wed", ["free": -90, "work hours left after meetings": -90]), undo: false) {
      env.events = [event(at(2, 14)), event(at(2, 14.5), id: "f"), event(at(2, 19), id: "g")]
    }
  }

  // MARK: Planning

  func testPlanningATask() {
    let task = addTask()
    expect(all(planned(60), day("Wed", ["free": -60, "planned": 60]), ["Today: blocks": 1])) { book(task, at(2, 14)) }
  }
  func testPlanningOverAMeetingTakesNoMoreFreeTime() {
    env.events = [event(at(2, 14))]
    let task = addTask()
    expect(all(planned(60), ["Today: blocks": 1])) { book(task, at(2, 14)) }
  }
  func testMovingStretchingAndDeletingABlock() {
    let task = addTask(), b = book(task, at(2, 14))
    var longer = b
    longer.end = at(2, 15.5)
    expect(all(planned(30), day("Wed", ["free": -30, "planned": 30]))) { env.apply(.edit, before: b, after: longer, reason: "Resize block") }
    expect(all(day("Wed", ["free": 90, "planned": -90]), day("Thu", ["free": -90, "planned": 90]), ["Daily review: planned": -90, "Today: blocks": -1])) {
      BlockActions.shift(longer, days: 1, env: env)
    }
    expect(all(planned(-90, today: false), day("Thu", ["free": 90, "planned": -90]))) { BlockActions.delete(store.block(b.id)!, env: env) }
  }
  func testAHoldIsBusyNotWork() {
    expect(day("Wed", ["free": -60, "work hours left after meetings": -60])) { book(nil, at(2, 14), kind: .hold) }
  }

  // MARK: Ticking off

  func testTickingAPastBlock() {
    let b = book(addTask(), at(2, 9))
    let lists = FiguresCheck(env)
    Actions.setDone(true, block: b, env: env)
    let sidebar = listChange(lists)
    Actions.setDone(false, block: store.block(b.id)!, env: env)
    expect(all(done(60), sidebar, day("Wed", ["planned": -60, "done": 60]),
               ["Today: blocks done": 1, "Weekly review: blocks done": 1, "Daily review: blocks done": 1, "Weekly review: finished tasks": 1, "Daily review: finished tasks": 1,
                "Weekly review: rolled over": -1, "Daily review: rolled over": -1, openTasks: -1])) { Actions.setDone(true, block: store.block(b.id)!, env: env) }
  }
  /// Ticked before its time: every screen counts it now, not when the clock gets there.
  func testTickingABlockEarly() {
    let task = addTask()
    book(task, at(2, 15))
    let lists = FiguresCheck(env)
    Actions.toggle(task, store: store)
    let sidebar = listChange(lists)
    Actions.toggle(task, store: store)
    let ticked = all(done(60), sidebar, ["Insights: Exam: planned so far this week": 60], day("Wed", ["planned": -60, "done": 60]),
                     ["Today: blocks done": 1, "Weekly review: blocks done": 1, "Daily review: blocks done": 1, "Weekly review: blocks counted": 1, "Daily review: blocks counted": 1,
                      "Weekly review: finished tasks": 1, "Daily review: finished tasks": 1, openTasks: -1])
    expect(ticked) { Actions.toggle(task, store: store) }
    expect(ticked.mapValues { -$0 }) { Actions.toggle(task, store: store) }
  }
  func testTickingTheTaskOrItsBlockGivesTheSameFigures() {
    let a = addTask()
    let block = book(a, at(2, 15))
    Actions.toggle(a, store: store)
    let byTask = FiguresCheck(env)
    XCTAssertNil(store.undo())
    Actions.setDone(true, block: block, env: env)
    XCTAssertEqual(FiguresCheck(env).changes(since: byTask), [:])
    XCTAssertEqual(FiguresCheck(env).wrong, [])
  }
  func testTickingATaskThatWasNeverPlanned() {
    let task = addTask(minutes: 45)
    let moved = { () -> [String: Double] in let b = FiguresCheck(self.env); Actions.toggle(task, store: self.store); let c = self.listChange(b); Actions.toggle(task, store: self.store); return c }()
    expect(all(done(45), moved, ["Weekly review: finished tasks": 1, "Daily review: finished tasks": 1, openTasks: -1])) { Actions.toggle(task, store: store) }
  }

  // MARK: Focus

  func testFocusingPartOfABlock() {
    let b = book(addTask(minutes: 120), at(2, 8), minutes: 120)
    let before = FiguresCheck(env)
    focused(b, minutes: 45, from: at(2, 9))
    let after = FiguresCheck(env)
    XCTAssertEqual(after.wrong, [])
    let moved = after.changes(since: before), should = all(done(45), focus(45))
    for (key, v) in should { XCTAssertEqual(moved[key] ?? 0, v, accuracy: 1.01, key) }
    XCTAssertNil(moved["Goals: Exam: planned this week"], "the plan stays")
    XCTAssertNil(moved["Tasks: open"], "the task stays open")
  }
  func testFocusingThenTickingCountsThePlanNotBoth() {
    let task = addTask(), b = book(task, at(2, 9))
    focused(b, minutes: 30, from: at(2, 9))
    XCTAssertEqual(FiguresCheck(env).shown["Goals: Exam: done this week"] ?? 0, 30, accuracy: 0.1)
    Actions.setDone(true, task: store.task(task.id)!, store: store)
    let end = FiguresCheck(env)
    XCTAssertEqual(end.shown["Goals: Exam: done this week"] ?? 0, 60, accuracy: 0.1)
    XCTAssertEqual(end.shown["Insights: focus this week"] ?? 0, 30, accuracy: 0.1, "ticking is never focus")
    XCTAssertEqual(end.wrong, [])
  }

  /// Minutes really focused never leave the goal: not when parts are added later, nor when "Done so far" is unticked.
  func testFocusSurvivesPartsAndUnticking() {
    let task = addTask(minutes: 120), b = book(task, at(2, 8), minutes: 120)
    focused(b, minutes: 45, from: at(2, 8))
    let part = store.task(task.id)!.subtasks.first { $0.progressRole == .doneSoFar }!
    Actions.setPartDone(false, taskId: task.id, partId: part.id, store: store)
    XCTAssertEqual(FiguresCheck(env).shown["Goals: Exam: done this week"] ?? 0, 45, accuracy: 0.1)
    let whole = addTask("Whole", minutes: 30, goal: other), c = book(whole, at(2, 6), minutes: 30)
    focused(c, minutes: 30, from: at(2, 6))
    var t = store.task(whole.id)!
    t.subtasks.append(Subtask(title: "Extra", estimateMinutes: 30))
    store.upsert(t, in: \.tasks)
    let end = FiguresCheck(env)
    XCTAssertEqual(end.shown["Goals: Gym: done this week"] ?? 0, 30, accuracy: 0.1)
    XCTAssertEqual(end.wrong, [])
  }

  // MARK: Tasks

  func testDeletingAPlannedTaskFreesItsTime() {
    let task = addTask()
    book(task, at(2, 14))
    let lists = FiguresCheck(env)
    store.delete(task.id, in: \.tasks)
    let sidebar = listChange(lists)
    XCTAssertNil(store.undo())
    expect(all(planned(-60), sidebar, day("Wed", ["free": 60, "planned": -60]), ["Today: blocks": -1, openTasks: -1])) { store.delete(task.id, in: \.tasks) }
  }
  func testMovingATaskToAnotherGoalMovesItsHours() {
    let task = addTask()
    book(task, at(2, 9))
    Actions.toggle(task, store: store)
    let before = FiguresCheck(env)
    var t = store.task(task.id)!
    t.goalId = other.id
    store.upsert(t, in: \.tasks)
    let after = FiguresCheck(env), moved = after.changes(since: before)
    XCTAssertEqual(after.wrong, [])
    for screen in ["Goals", "Insights", "Support area"] {
      XCTAssertEqual(moved["\(screen): Exam: done this week"] ?? 0, -60, accuracy: 0.1); XCTAssertEqual(moved["\(screen): Gym: done this week"] ?? 0, 60, accuracy: 0.1)
    }
    XCTAssertEqual(moved["Goals: Exam: planned this week"] ?? 0, -60, accuracy: 0.1); XCTAssertEqual(moved["Goals: Gym: planned this week"] ?? 0, 60, accuracy: 0.1)
    XCTAssertNil(moved["Weekly review: done"], "the total stays")
  }

  // MARK: Milestones and habits

  func testAMilestoneMovesItsGoalOnly() {
    var g = store.goal(other.id)!
    g.progressMeasure = .milestones
    store.upsert(g, in: \.goals)
    let a = Milestone(goalId: g.id, title: "Half way"), b = Milestone(goalId: g.id, title: "All the way")
    store.mutate(undoable: false) { $0.milestones = [a, b] }
    expect(["Goals: milestones reached": 1, "Goals: Gym: progress %": 50]) { Actions.setMilestone(a, done: true, store: store) }
  }
  func testAHabitCheckMovesTheHabitOnly() {
    let habit = Habit(title: "Read")
    store.upsertHabit(habit)
    expect(["Habits: Read: today": 1, "Habits: Read: streak": 1]) { Actions.toggleHabitToday(store.habits.first { $0.id == habit.id }!, env: env) }
  }

  // MARK: Settings

  func testShorterHoursTakeFreeTimeOnly() {
    var each = [String: Double]()
    for d in ["Mon", "Tue", "Wed", "Thu", "Fri"] { each["Calendar \(d): work hours left after meetings"] = -60; each["Calendar \(d): \(d == "Mon" || d == "Tue" ? "passed" : "free")"] = -60 }
    each["Today: work hours left after meetings"] = -60; each["Today: free"] = -60
    expect(each, undo: false) { store.updateSettings { $0.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 16 * 60) } }
  }

  // MARK: The checking build's diary

  func testTheDiarySaysWhatHappenedAndWhatMoved() throws {
    let log = FiguresLog()
    log.attach(env, folder: folder)
    log.note(env)
    book(addTask(), at(2, 14))
    log.note(env)
    env.events = [event(at(2, 11))]
    log.note(env)
    let lines = try String(contentsOf: folder.appendingPathComponent("figures-log.jsonl"), encoding: .utf8).split(separator: "\n")
      .map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    XCTAssertEqual(lines.count, 3)
    XCTAssertEqual(lines[1]["did"] as? [String], ["Task added: Revise 60 min for Exam", "Block added: Revise Wed 14:00-15:00, task for Exam"])
    XCTAssertEqual((lines[1]["moved"] as? [String: Double])?["Today: free"], -60)
    XCTAssertEqual(lines[2]["did"] as? [String], ["Event added: Wed 11:00-12:00"])
    XCTAssertEqual(lines[2]["wrong"] as? [String], [])
  }

  // MARK: Anything, in any order

  /// Hundreds of random actions. After each: every figure matches the second calculation, and undo and redo are exact.
  func testRandomDays() {
    let runs = Int(ProcessInfo.processInfo.environment["DOBEAR_RANDOM_RUNS"] ?? "") ?? 12
    let first = Int(ProcessInfo.processInfo.environment["DOBEAR_RANDOM_FIRST"] ?? "") ?? 1
    for seed in first..<(first + runs) {
      var r = Dice(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15)
      // A different person each time: now, work hours, work days and meals.
      AppClock.override = at(r.next(7), Double(r.next(96)) / 4 + 1.0 / 90)
      env.selectedDate = AppClock.now
      let hours = [(9, 17), (6, 12), (12, 20), (18, 26), (0, 24)][r.next(5)], meals = r.next(2) == 0, days: Set<Int> = r.next(3) == 0 ? Set(1...7) : [2, 3, 4, 5, 6]
      store.mutate(undoable: false) { d in
        d.tasks = []; d.blocks = []; d.sessions = []; d.milestones = []
        d.settings.planner.hours = WorkHours(startMinute: hours.0 * 60, endMinute: hours.1 == 26 ? 120 : hours.1 * 60)
        d.settings.planner.avoidsMeals = meals
        d.settings.planner.workDays = days
      }
      env.events = []
      var story = [String]()
      for step in 0..<25 {
        let before = FiguresCheck(env), depth = store.canUndo
        let events = env.events, original = store.data
        let undoable = randomAction(&r, &story)
        let after = FiguresCheck(env)
        let ctx = "seed \(seed), step \(step): " + story.suffix(6).joined(separator: " → ")
        if !after.wrong.isEmpty { XCTFail("\(ctx)\n" + after.wrong.joined(separator: "\n")); break }
        if undoable, depth || store.canUndo, r.next(3) == 0, env.events == events {
          let changed = store.data
          XCTAssertNil(store.undo())
          XCTAssertEqual(store.data.tasks, original.tasks, ctx)
          XCTAssertEqual(store.data.blocks, original.blocks, ctx)
          let back = FiguresCheck(env).changes(since: before)
          if !back.isEmpty { XCTFail("\(ctx)\nundo left \(back)"); break }
          XCTAssertNil(store.redo())
          XCTAssertEqual(store.data.tasks, changed.tasks, ctx)
          XCTAssertEqual(store.data.blocks, changed.blocks, ctx)
          let again = FiguresCheck(env).changes(since: after)
          if !again.isEmpty { XCTFail("\(ctx)\nredo left \(again)"); break }
        }
      }
    }
  }

  /// One random thing a user can do. Returns whether it is a single undo step.
  private func randomAction(_ r: inout Dice, _ story: inout [String]) -> Bool {
    let tasks = store.tasks, blocks = store.blocks
    let slot = at(r.next(7), 7 + Double(r.next(48)) / 4), length = Double([15, 30, 45, 60, 90, 120][r.next(6)])
    func say(_ s: String) { story.append(s) }
    switch r.next(17) {
    case 0, 1:
      say("add task \(Int(length))m"); addTask("T\(tasks.count)", minutes: Int(length), due: r.next(2) == 0 ? slot : nil, goal: r.next(2) == 0 ? goal : other); return true
    case 2, 3, 4:
      guard let t = tasks.isEmpty ? nil : tasks[r.next(tasks.count)], !t.isDone else { return false }
      say("book \(t.title) \(slot) \(Int(length))m"); book(t, slot, minutes: length); return true
    case 5:
      let kind: BlockKind = [.task, .hold, .protected][r.next(3)]
      say("add \(kind) block \(slot) \(Int(length))m"); book(nil, slot, minutes: length, kind: kind); return true
    case 6:
      guard let b = blocks.isEmpty ? nil : blocks[r.next(blocks.count)] else { return false }
      var m = b; m.start = slot; m.end = slot.addingTimeInterval(b.duration)
      say("move \(b.title) to \(slot)"); env.apply(.move, before: b, after: m, reason: "Move"); return true
    case 7:
      guard let b = blocks.isEmpty ? nil : blocks[r.next(blocks.count)] else { return false }
      var m = b; m.end = b.start.addingTimeInterval(length * 60)
      say("resize \(b.title) to \(Int(length))m"); env.apply(.edit, before: b, after: m, reason: "Resize"); return true
    case 8:
      guard let b = blocks.isEmpty ? nil : blocks[r.next(blocks.count)] else { return false }
      say("delete block \(b.title)"); BlockActions.delete(b, env: env); return true
    case 9:
      guard let b = blocks.isEmpty ? nil : blocks[r.next(blocks.count)], b.kind != .hold else { return false }
      say("tick block \(b.title) \(b.completedAt == nil)"); Actions.setDone(b.completedAt == nil, block: b, env: env); return true
    case 10:
      guard let t = tasks.isEmpty ? nil : tasks[r.next(tasks.count)] else { return false }
      say("tick task \(t.title) \(!t.isDone)"); Actions.toggle(t, store: store); return true
    case 11:
      guard let b = blocks.isEmpty ? nil : blocks[r.next(blocks.count)], b.completedAt == nil, b.kind == .task else { return false }
      let from = at(r.next(3), 7 + Double(r.next(10)) / 4), m = Double(5 + r.next(60))
      let paused = r.next(3) == 0 ? m / 3 : 0, rounds = r.next(4) == 0
      say("focus \(b.title) \(Int(m))m from \(from), paused \(Int(paused))\(rounds ? ", Pomodoro" : "")"); focused(b, minutes: m, from: from, paused: paused, rounds: rounds); return false
    case 12:
      guard let t = tasks.isEmpty ? nil : tasks[r.next(tasks.count)] else { return false }
      say("delete task \(t.title)"); store.delete(t.id, in: \.tasks); return true
    case 13:
      let from = at(r.next(3), 7 + Double(r.next(40)) / 4), m = 10 + r.next(80), g = [goal.id, other.id, nil][r.next(3)]
      say("focus without a task \(m)m from \(from)")
      var s = FocusSession(title: "Focus", goalId: g, start: from, plannedMinutes: m)
      s.end = from.addingTimeInterval(Double(m) * 60)
      store.mutate(undoable: false) { $0.sessions.append(s) }
      return false
    case 14:
      guard var t = tasks.isEmpty ? nil : tasks[r.next(tasks.count)], !t.isDone, t.subtasks.count < 4 else { return false }
      var part = Subtask(title: "Part")
      part.estimateMinutes = r.next(3) == 0 ? nil : Int(length)
      t.subtasks.append(part)
      say("add part to \(t.title) \(part.estimateMinutes ?? 0)m"); store.upsert(t, in: \.tasks); return true
    case 15:
      guard let t = tasks.filter({ !$0.subtasks.isEmpty }).first else { return false }
      let part = t.subtasks[r.next(t.subtasks.count)]
      say("tick part \(part.title) of \(t.title) \(!part.isDone)"); Actions.setPartDone(!part.isDone, taskId: t.id, partId: part.id, store: store); return true
    default:
      if env.events.count > 2 { say("remove event"); env.events.removeFirst() } else { say("event \(slot) \(Int(length))m"); env.events.append(event(slot, minutes: length, id: UUID().uuidString)) }
      return false
    }
  }
}

/// The same "random" numbers every run, so a failure can be repeated.
private struct Dice {
  var state: UInt64
  mutating func next(_ n: Int) -> Int {
    state ^= state << 13; state ^= state >> 7; state ^= state << 17
    return Int(state % UInt64(n))
  }
}

extension WhatChangesTests {
  func testSeededCalendarJourneys() throws {
    let options = ProcessInfo.processInfo.environment
    let first = Int(options["DOBEAR_CHAIN_FIRST"] ?? "") ?? 1
    let count = Int(options["DOBEAR_CHAIN_COUNT"] ?? "") ?? 3
    let initial = store.data
    for seed in first..<(first + count) {
      var dice = Dice(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15)
      let file = folder.appendingPathComponent("chain-\(seed).json")
      func open() {
        env = AppEnvironment(store: DataStore(fileURL: file, buildTag: nil), engine: FocusEngine(chime: { _ in }))
        env.calendarService = nil
        env.remindersService = nil
        env.sync.notesService = nil
        env.selectedDate = AppClock.now
      }
      AppClock.override = at(2, 9)
      open()
      store.mutate(undoable: false) { d in
        d = initial
        d.settings.focus.showFloatingWidget = false
        d.settings.focus.defaultBlocking = .off
        d.settings.planner.answerPlanning()
      }
      let list = TaskLists.create("Course", store: store)
      for n in 0..<9 {
        var t = addTask("Lesson \(n)", minutes: 30, goal: n % 2 == 0 ? goal : other)
        t.listId = list.id
        store.upsert(t, in: \.tasks)
      }
      let habit = Habit(title: "Read")
      store.upsertHabit(habit)
      let generated = HabitTasks.plan(habits: [habit], tasks: [], today: AppClock.now, calendar: cal, now: AppClock.now)
      for t in generated { store.upsert(t, in: \.tasks) }
      var trace = ["seed \(seed)"]
      func check(_ label: String) {
        trace.append(label)
        let message = trace.joined(separator: " > ")
        XCTAssertEqual(FiguresCheck(env).wrong, [], message)
        for b in store.blocks where b.completedAt == nil && b.kind == .task {
          if let id = b.taskId {
            XCTAssertTrue(store.tasks.contains { $0.id == id } || store.sessions.contains {
              $0.blockId == b.id && ($0.end == nil || TimeCredit.workSeconds($0) >= 60)
            }, message + " orphan " + b.title)
          } else if let id = b.goalId {
            XCTAssertTrue(store.goals.contains { $0.id == id }, message + " orphan " + b.title)
          }
        }
        for waiting in env.notPlacedItems {
          XCTAssertTrue(store.tasks.contains { $0.id == waiting.id && !$0.isDone }, message)
        }
        for row in env.missedItems {
          let removal = MissedWork.park(row.block, now: AppClock.now)
          XCTAssertEqual(removal.ops.first?.before?.id, row.id, message)
          XCTAssertTrue(store.blocks.contains { $0.id == row.id && $0.completedAt == nil }, message)
          if let slot = row.suggested { XCTAssertGreaterThanOrEqual(slot.start, AppClock.now, message) }
        }
        if let s = env.engine.session {
          XCTAssertFalse(FocusEngine.workDone(s, blocks: store.data.blocks, tasks: store.data.tasks), message)
        }
      }
      func keep(_ some: Bool = false) {
        if let plan = store.pendingChangeSet {
          let ids = some ? Set(plan.ops.prefix(2).map(\.id)) : nil
          _ = env.accept(plan, only: ids, kept: true)
          store.propose(nil)
        }
      }
      func drop(_ task: TaskItem) throws {
        var edit = EditOp(kind: .drop, subject: task.title, before: "On your list", after: "Deleted", reason: "")
        edit.taskId = task.id
        var plan = ChangeSet(source: .ai, title: "Delete", ops: [])
        plan.edits = [edit]
        env.proposeCoachPlan(plan)
        XCTAssertTrue(env.accept(try XCTUnwrap(store.pendingChangeSet), only: CoachProposalText.defaultSelection(plan), kept: true), trace.description)
        XCTAssertFalse(store.tasks.contains { $0.id == task.id }, trace.description)
      }
      env.present(env.planDay())
      keep(seed % 2 == 0)
      check("today")
      AppClock.override = at(2, 19)
      check("evening")
      let missed = try XCTUnwrap(env.missedItems.first { store.task($0.block.taskId)?.habitId == nil }, trace.description)
      try drop(try XCTUnwrap(store.task(missed.block.taskId), trace.description))
      check("Coach delete")
      XCTAssertFalse(store.blocks.contains { $0.id == missed.id }, trace.description)
      store.undo()
      check("undo")
      XCTAssertTrue(store.blocks.contains { $0.id == missed.id }, trace.description)
      store.redo()
      check("redo")
      let names = ["advance", "week", "replan", "review", "untick", "resize", "end focus", "remove list",
                   "archive habit", "bulk delete", "hours", "pull deletion", "reopen", "pause goal", "finish goal", "undo goal", "redo"]
      var actions = Array(0...16) + [0, 1, 2, 3, 4, 5, 6, 10, 12, 16]
      while !actions.isEmpty {
        let action = actions.remove(at: dice.next(actions.count))
        let tasks = store.tasks.filter { !$0.isDone && $0.habitId == nil }
        let task = tasks.isEmpty ? addTask("Extra \(actions.count)") : tasks[dice.next(tasks.count)]
        switch action {
        case 0:
          AppClock.override = AppClock.now.addingTimeInterval(Double(1 + dice.next(25)) * 3600)
          env.selectedDate = AppClock.now
        case 1:
          env.planWeek()
          keep(dice.next(2) == 0)
        case 2:
          let missedWork = env.missedItems.filter { row in
            guard let t = store.task(row.block.taskId), t.habitId == nil, t.goalId == goal.id else { return false }
            return row.block.end <= AppClock.now && row.block.start >= cal.startOfDay(for: AppClock.now).addingTimeInterval(-86400)
          }
          env.replan()
          let proposal = store.pendingChangeSet
          for row in missedWork {
            let moved = proposal?.ops.contains { $0.before?.id == row.id && !$0.reason.isEmpty } == true
            let parked = proposal?.notPlaced?.contains(row.block.taskId!) == true || env.notPlacedItems.contains { $0.id == row.block.taskId }
            XCTAssertTrue(moved || parked || env.notice?.contains(row.block.title) == true,
                          trace.description + " unexplained " + row.block.title)
          }
          keep()
        case 3:
          if let row = env.missedItems.first, let slot = row.suggested {
            env.moveMissed(row.block, to: slot, reason: "Catch up")
          } else { book(task, AppClock.now.addingTimeInterval(-3600), minutes: 30) }
        case 4:
          Actions.toggle(task, store: store)
          check("tick " + task.title)
          Actions.toggle(try XCTUnwrap(store.task(task.id)), store: store)
        case 5:
          var t = task
          t.estimateMinutes = 20 + dice.next(60)
          t.dueDate = AppClock.now.addingTimeInterval(86400)
          store.upsert(t, in: \.tasks)
        case 6:
          let b = book(task, AppClock.now, minutes: 25)
          check("book")
          env.startNext(b)
          defer { env.engine.cancel() }
          let id = try XCTUnwrap(env.engine.session?.id, trace.description)
          check("start")
          env.engine.pause()
          check("pause")
          env.engine.resume()
          XCTAssertEqual(env.engine.session?.id, id, trace.description)
          check("resume")
          if dice.next(2) == 0 { env.engine.complete() } else { env.engine.cancel() }
          XCTAssertNil(env.engine.session, trace.description)
        case 7:
          TaskLists.delete(list.id, store: store)
          XCTAssertFalse(store.tasks.contains { $0.listId == list.id }, trace.description)
        case 8:
          var h = habit
          h.archived = true
          store.upsertHabit(h)
          XCTAssertTrue(HabitTasks.plan(habits: [h], tasks: store.tasks, today: at(8, 9), calendar: cal).isEmpty, trace.description)
        case 9:
          let ids = Set(tasks.prefix(2).map(\.id))
          store.mutate { d in
            for i in d.tasks.indices where ids.contains(d.tasks[i].id) { d.tasks[i].deletedAt = Date() }
          }
        case 10:
          store.updateSettings { $0.planner.hours.endMinute = 840 + dice.next(120); $0.planner.workDays = [2, 3, 5, 6] }
        case 11:
          var t = task
          t.reminderId = "gone"
          var peer = TaskItem(title: "Peer")
          peer.reminderId = "kept"
          store.upsert(t, in: \.tasks)
          let pull = try ReminderMerge.plan(local: [t, peer], now: AppClock.now) { [.init(task: peer)] }
          XCTAssertTrue(pull.tasks[0].isDeleted, trace.description)
          store.upsert(pull.tasks[0], in: \.tasks)
        case 12:
          let figures = FiguresCheck(env)
          let before = store.data
          store.saveNow()
          open()
          XCTAssertEqual(store.data.tasks.map(\.id), before.tasks.map(\.id), trace.description)
          XCTAssertEqual(store.blocks.map(\.id), before.blocks.filter { !$0.isDeleted }.map(\.id), trace.description)
          XCTAssertEqual(FiguresCheck(env).changes(since: figures), [:], trace.description)
        case 13:
          var changed = try XCTUnwrap(store.goal(other.id))
          changed.targetHours = 5
          store.upsert(changed, in: \.goals)
          check("edit goal")
          GoalKindFlow.pause(changed, true, store: store)
        case 14:
          Actions.setGoal(try XCTUnwrap(store.goal(other.id)), done: true, store: store)
        case 15:
          let g = Goal(title: "Trip", now: AppClock.now)
          store.upsert(g, in: \.goals)
          var b = Block(title: g.title, goalId: g.id, start: AppClock.now, end: AppClock.now.addingTimeInterval(1800))
          b.kind = .task
          store.upsert(b, in: \.blocks)
          check("goal time")
          store.delete(g.id, in: \.goals)
          check("delete goal")
          store.undo()
          XCTAssertTrue(store.blocks.contains { $0.id == b.id }, trace.description)
        default:
          let blocks = store.blocks
          store.delete(task.id, in: \.tasks)
          check("delete " + task.title)
          store.undo()
          XCTAssertEqual(store.blocks, blocks, trace.description)
          check("undo")
          store.redo()
        }
        check(names[action] + " " + task.title)
      }
    }
  }
}

extension WhatChangesTests {
  /// Cross several day and week boundaries. Check the saved records themselves after each action,
  /// including changes the loader can make to linked blocks when it opens a planner.
  func testSeededRestartsAcrossReviews() throws {
    let seed = Int(ProcessInfo.processInfo.environment["DOBEAR_RESTART_SEED"] ?? "") ?? 1029
    print("Restart journey seed \(seed)")
    var rng = Dice(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15)
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    store.updateSettings { $0.planner.answerPlanning() }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let file = folder.appendingPathComponent("store.json")
    var ids = Set<UUID>()
    var history = [String]()
    for step in 0..<120 {
      let now = AppClock.now
      let tasks = store.tasks
      let task = tasks.isEmpty ? nil : tasks[rng.next(tasks.count)]
      let blocks = store.blocks.filter { $0.completedAt == nil && $0.kind == .task }
      let block = blocks.isEmpty ? nil : blocks[rng.next(blocks.count)]
      let action = tasks.count < 3 ? 0 : rng.next(14)
      history.append("\(action)")
      let context = "seed \(seed), step \(step), last actions \(history.suffix(10))"
      let before = store.data
      var singleStep = true
      switch action {
      case 0, 1, 2:
        let added = addTask("درس 📖 \(step)", minutes: 15 * (1 + rng.next(6)), due: now.addingTimeInterval(172800))
        ids.insert(added.id)
      case 3:
        if var t = task {
          t.title += " 更新"
          t.goalId = t.goalId == goal.id ? other.id : goal.id
          store.upsert(t, in: \.tasks)
        }
      case 4:
        if let t = task { Actions.toggle(t, store: store) }
      case 5:
        if let b = block { Actions.setDone(true, block: b, env: env) }
      case 6:
        if let t = task { store.delete(t.id, in: \.tasks) }
      case 7:
        if let t = task, !t.isDone { book(t, now, minutes: Double(t.estimateMinutes)) }
      case 8:
        if var b = block {
          let original = b
          b.start.addTimeInterval(900)
          b.end.addTimeInterval(900)
          env.apply(.move, before: original, after: b, reason: "Move")
        }
      case 9:
        singleStep = false
        if let b = block { focused(b, minutes: 12, from: now.addingTimeInterval(-720), paused: 2) }
      case 10:
        singleStep = false
        env.finishMissedReview()
        AppClock.override = now.addingTimeInterval(Double(2 + rng.next(42)) * 3600)
        env.selectedDate = AppClock.now
      default:
        if action == 11 { env.replan() }
        else if action == 12 { env.planWeek() }
        else { env.present(env.planDay()) }
        if let proposal = store.pendingChangeSet {
          if rng.next(4) != 0 {
            env.accept(proposal, kept: true)
            for b in store.blocks where b.completedAt == nil && !b.kind.isReservation {
              if let prior = before.blocks.first(where: { $0.id == b.id }), prior.start == b.start, prior.end == b.end { continue }
              XCTAssertFalse(store.blocks.contains { $0.id != b.id && !$0.kind.isReservation && $0.start < b.end && $0.end > b.start }, context)
            }
          }
          store.propose(nil)
        }
      }
      let after = store.data
      XCTAssertEqual(Set(after.tasks.map(\.id)), ids, context)
      XCTAssertEqual(FiguresCheck(env).wrong, [], context)
      for b in store.blocks where b.completedAt == nil {
        if let id = b.taskId {
          XCTAssertTrue(store.task(id)?.isDeleted == false || store.sessions.contains {
            $0.blockId == b.id && TimeCredit.workSeconds($0) >= 60
          }, context)
        }
      }
      if singleStep && (before.tasks != after.tasks || before.blocks != after.blocks) {
        XCTAssertNil(store.undo(), context)
        XCTAssertEqual(store.data.tasks, before.tasks, context)
        XCTAssertEqual(store.data.blocks, before.blocks, context)
        XCTAssertEqual(store.data.sessions, before.sessions, context)
        XCTAssertNil(store.redo(), context)
        XCTAssertEqual(store.data.tasks, after.tasks, context)
        XCTAssertEqual(store.data.blocks, after.blocks, context)
        XCTAssertEqual(store.data.sessions, after.sessions, context)
      }
      store.saveNow()
      let saved = try decoder.decode(AppData.self, from: store.exportJSON())
      let reopened = DataStore(fileURL: file, buildTag: nil)
      XCTAssertNil(reopened.safeMode, context)
      XCTAssertEqual(reopened.data.tasks, saved.tasks, context)
      XCTAssertEqual(reopened.data.blocks, saved.blocks, context)
      XCTAssertEqual(reopened.data.sessions, saved.sessions, context)
      XCTAssertEqual(reopened.settings, saved.settings, context)
      XCTAssertEqual(reopened.data.missedReviewedThrough, saved.missedReviewedThrough, context)
      if testRun?.failureCount ?? 0 > 0 { break }
    }
  }
}

extension WhatChangesTests {
  func testSeasonLifeWithWeeklyHabitsAndProtection() throws {
    let seed = Int(ProcessInfo.processInfo.environment["DOBEAR_SEASON_SEED"] ?? "") ?? 27101
    print("Season life seed \(seed)")
    var rng = Dice(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15)
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    // The Insights chart only includes weeks that have begun. Sample one minute into each hour.
    AppClock.override = AppClock.now + 60
    let now = AppClock.now
    var protected = ProtectedRule(weekdays: [2, 5], startMinute: 540, endMinute: 600, startDay: now, now: now)
    protected.protectedGoalId = goal.id
    store.mutate(undoable: false) { d in
      d.settings.ai.enabled = false
      d.settings.planner.answerPlanning()
      d.protectedRules = [protected]
      d.habits = [Habit(title: "Read", goalId: self.goal.id, now: now),
                  Habit(title: "Stretch", goalId: self.other.id, schedule: .timesPerWeek, timesPerWeek: 3, now: now)]
    }
    env.syncProtectedTime()
    env.syncHabitTasks()
    var story: [String] = []
    let file = store.fileURL
    for step in 0..<180 {
      let before = store.data
      let action = rng.next(19)
      let now = AppClock.now
      var undoable = true
      story.append(String(action))
      let ctx = "seed \(seed), step \(step), actions \(story.suffix(8))"
      switch action {
      case 0, 1:
        undoable = false
        AppClock.override = now.addingTimeInterval(Double(5 + rng.next(38)) * 3600)
        env.selectedDate = AppClock.now
        env.syncHabitTasks()
        env.syncProtectedTime()
      case 2, 3:
        let habits = store.habits
        if !habits.isEmpty { Actions.toggleHabitToday(habits[rng.next(habits.count)], env: env) }
      case 4:
        var h = try XCTUnwrap(before.habits?[rng.next(2)])
        h.archived.toggle()
        store.upsertHabit(h)
      case 5:
        let day = ReviewSchedule.reviewedWeekDate(now: now, prefs: store.settings.planner, reflections: store.reflections, calendar: cal)
        store.upsert(Reflection(kind: .weekly, date: day, text: "Week \(step)", now: now), in: \.reflections)
      case 6:
        undoable = false
        env.finishMissedReview()
        env.finishMissedReview()
      case 7:
        let season = try XCTUnwrap(before.seasons.first)
        var change = ChangeSet(source: .user, title: "Extend", ops: [])
        change.edits = [season.edit(start: season.start, end: season.end + 86400, moveWork: false)]
        env.accept(change, kept: true)
      case 8:
        let start = cal.date(bySettingHour: 10 + rng.next(6), minute: 0, second: 0, of: now)!
        book(nil, start, minutes: 30, kind: .hold)
      case 9, 10:
        addTask("Work \(step)", minutes: 15 * (1 + rng.next(5)), due: now + 172800)
      case 11, 12, 13:
        if action == 11 { env.planWeek() } else if action == 12 { env.replan() } else { env.present(env.planDay()) }
        if let plan = store.pendingChangeSet, rng.next(4) != 0 {
          env.accept(plan, kept: true)
          for b in store.blocks where !b.kind.isReservation && b.completedAt == nil {
            if let old = before.blocks.first(where: { $0.id == b.id && !$0.isDeleted }), b.start == old.start && b.end == old.end { continue }
            XCTAssertFalse(store.blocks.contains { $0.id != b.id && $0.kind != .protected && $0.start < b.end && b.start < $0.end }, ctx)
          }
        }
        store.propose(nil)
        undoable = false
      default:
        undoable = randomAction(&rng, &story)
      }
      let after = store.data
      XCTAssertEqual(Set(after.tasks.map(\.id)).count, after.tasks.count, ctx)
      XCTAssertEqual(Set(after.blocks.map(\.id)).count, after.blocks.count, ctx)
      XCTAssertTrue(Set(before.tasks.map(\.id)).isSubset(of: Set(after.tasks.map(\.id))), ctx)
      XCTAssertEqual(FiguresCheck(env).wrong, [], ctx)
      for b in store.blocks where b.completedAt == nil {
        if let id = b.taskId {
          XCTAssertTrue(store.task(id)?.isDeleted == false || store.sessions.contains {
            $0.blockId == b.id && TimeCredit.workSeconds($0) >= 60
          }, ctx)
        }
      }
      func same(_ a: AppData, _ b: AppData) -> Bool {
        a.tasks == b.tasks && a.blocks == b.blocks && a.goals == b.goals && a.sessions == b.sessions
          && a.habits == b.habits && a.seasons == b.seasons && a.reflections == b.reflections
          && a.protectedRules == b.protectedRules && a.settings == b.settings
      }
      if undoable && !same(before, after) {
        XCTAssertNil(store.undo(), ctx)
        XCTAssertTrue(same(before, store.data), "Undo " + ctx)
        XCTAssertNil(store.redo(), ctx)
        XCTAssertTrue(same(after, store.data), "Redo " + ctx)
      }
      store.saveNow()
      XCTAssertNil(store.saveProblem, ctx)
      let reopened = DataStore(fileURL: file, buildTag: nil)
      XCTAssertNil(reopened.safeMode, ctx)
      XCTAssertEqual(try reopened.exportJSON(), try store.exportJSON(), ctx)
      if testRun?.failureCount ?? 0 > 0 { break }
    }
  }
}
