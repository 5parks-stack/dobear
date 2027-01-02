import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Someone who joined halfway with a big backlog, or comes back after weeks away, and presses Replan or Plan week.
@MainActor final class BacklogTests: XCTestCase {
  private var folder: URL!, env: AppEnvironment!, monday: Date!
  private var store: DataStore { env.store }
  private let core = "Pass economics", side = "Learn the piano"

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-backlog-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    monday = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21))!
    AppClock.override = at(2, 10)
    env.selectedDate = AppClock.now
  }
  override func tearDown() async throws { AppClock.override = nil; try? FileManager.default.removeItem(at: folder) }

  private func at(_ day: Int, _ hour: Double) -> Date {
    env.calendar.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: env.calendar.date(byAdding: .day, value: day, to: monday)!)!
  }
  private func fill(missed: Int, unbooked: Int, spread: Int = 20) {
    let season = Season(title: "Season 1", start: at(-28, 0), end: at(56, 0))
    let econ = Goal(seasonId: season.id, title: core, now: season.start), piano = Goal(seasonId: season.id, title: side, priority: .worth, now: season.start)
    var tasks = [TaskItem](), blocks = [Block]()
    func add(_ title: String, _ goal: Goal? = nil, _ minutes: Int = 45, due: Date? = nil, _ booked: (Int, Double)? = nil) {
      let t = TaskItem(title: title, goalId: goal?.id, estimateMinutes: minutes, dueDate: due, now: at(-40, Double(tasks.count) / 10)); tasks.append(t)
      if let (d, h) = booked { blocks.append(Block(title: title, taskId: t.id, goalId: goal?.id, start: at(d, h), end: at(d, h + Double(minutes) / 60), now: at(-40, 9))) }
    }
    for i in 0..<missed { let d = -1 - i * spread / max(1, missed); add(i % 6 == 0 ? "Workout" : "Old errand \(i)", nil, 60, due: at(d, 0), (d, 9 + Double(i % 4) * 2)) }
    for i in 0..<unbooked { add("Leftover \(i)", nil, 30, due: at(-3 - i, 0)) }
    add("Hand in lab report", econ, 120, due: at(3, 18), (1, 14))
    add("Problem set 4", econ, 90, due: at(4, 12), (1, 16.5))
    add("Read chapter 9", econ, 60, (0, 15))
    add("Practise scales", piano, 30, (1, 19))
    add("Revise week 5", econ, 90, (3, 9)); add("Revise week 6", econ, 90, (4, 9))
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 9 * 60, endMinute: 21 * 60))
      d.settings.planner.answerPlanning()
      d.seasons = [season]; d.goals = [econ, piano]; d.tasks = tasks; d.blocks = blocks
    }
  }
  private func open(_ title: String) -> TaskItem { store.tasks.first { $0.title == title }! }
  /// The plan waiting for review, checked for what must hold for every backlog.
  private func plan(_ what: String, line: UInt = #line) throws -> (ops: [ChangeOp], booked: [Block]) {
    let p = try XCTUnwrap(store.pendingChangeSet, what, line: line)
    let byId = Dictionary(store.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let all = store.blocks.filter { b in !p.ops.contains { $0.before?.id == b.id } } + p.ops.compactMap(\.after)
    let ahead = all.filter { $0.end > AppClock.now }.sorted { $0.start < $1.start }
    for (a, b) in zip(ahead, ahead.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, "\(what): \(a.title) overlaps \(b.title)", line: line) }
    for day in 2...20 {
      let hours = ahead.filter { $0.start >= at(day, 0) && $0.start < at(day + 1, 0) }.reduce(0) { $0 + Double($1.minutes) / 60 }
      XCTAssertLessThanOrEqual(hours, 8, "\(what): day \(day)", line: line)
    }
    for op in p.ops {
      guard let b = op.after, let due = b.taskId.flatMap({ byId[$0]?.dueDate }), due > AppClock.now else { continue }
      XCTAssertLessThanOrEqual(b.end, due, "\(what): \(b.title) is late", line: line)
    }
    return (p.ops, ahead)
  }

  /// Fifty blocks missed over three weeks used to fill five days with 12 hours each, with the lab report after its due date.
  func testReplanAfterWeeksAway() throws {
    fill(missed: 50, unbooked: 0)
    env.replan()
    let (ops, booked) = try plan("Replan")
    XCTAssertEqual(booked.prefix(4).map(\.title), ["Hand in lab report", "Problem set 4", "Read chapter 9", "Practise scales"])
    let back = ops.filter { $0.kind == .remove }.compactMap(\.before)
    XCTAssertTrue(back.count > 30 && back.allSatisfy { $0.start < at(-5, 9) && $0.goalId == nil }, "\(back.count)")
    for day in 2...20 { XCTAssertLessThanOrEqual(booked.filter { $0.title == "Workout" && $0.start >= at(day, 0) && $0.start < at(day + 1, 0) }.count, 1) }
    XCTAssertTrue(env.accept(try XCTUnwrap(store.pendingChangeSet), kept: true))
    XCTAssertEqual(store.tasks.filter { !$0.isDeleted }.count, 56, "every task is still on the list")
    env.replan()
    XCTAssertNil(store.pendingChangeSet, "a second Replan has nothing left to do")
  }

  func testPlanWeekAndPlanTodayStartWithMissedDueWork() throws {
    for (missed, unbooked) in [(50, 0), (0, 50), (25, 25)] {
      fill(missed: missed, unbooked: unbooked)
      for (name, press) in [("Plan week", { self.env.planWeek() }), ("Plan today", { self.env.present(self.env.planDay()) })] {
        press()
        let (ops, booked) = try plan("\(name) \(missed)")
        XCTAssertEqual(booked.prefix(2).map(\.title), ["Hand in lab report", "Problem set 4"], name)
        if name == "Plan today" { XCTAssertTrue(ops.compactMap(\.after).allSatisfy { $0.start < at(3, 0) }) }
        store.propose(nil)
      }
    }
  }

  /// Due work with no free time before its date takes the place of work that can wait; that work moves.
  func testDueWorkTakesTheTimeOfWorkThatCanWait() throws {
    fill(missed: 0, unbooked: 0)
    let report = open("Hand in lab report"), piano = store.goals.first { $0.title == side }!
    store.mutate(undoable: false) { d in
      d.tasks = d.tasks.filter { $0.id == report.id }; d.blocks = d.blocks.filter { $0.taskId == report.id }
      for (day, from) in [(2, 10.0), (3, 9.0)] {
        var h = from
        while h < 21 { let t = TaskItem(title: "Practice \(day) \(h)", goalId: piano.id, estimateMinutes: 60, now: at(-5, 9)); d.tasks.append(t)
          d.blocks.append(Block(title: t.title, taskId: t.id, goalId: piano.id, start: at(day, h), end: at(day, h + 1), now: at(-5, 9))); h += 1 }
      }
    }
    env.replan()
    let ops = try XCTUnwrap(store.pendingChangeSet).ops
    let moved = try XCTUnwrap(ops.first { $0.after?.taskId == report.id }?.after)
    XCTAssertLessThanOrEqual(moved.end, at(3, 18))
    XCTAssertEqual(Set(ops.filter { $0.after?.taskId != report.id }.map(\.reason)), ["Makes room for due work"])
    XCTAssertLessThanOrEqual(ops.count, 4, "only what is in the way moves")
  }

  /// Nothing useful comes from preparing after the test: it is shown as not placed instead.
  func testNothingIsBookedAfterItsDueDate() throws {
    fill(missed: 0, unbooked: 0)
    let report = open("Hand in lab report")
    env.events = (2...3).map { ExternalEvent(id: "\($0)", calendarId: "c", calendarTitle: "College", title: "Course", start: at($0, 9), end: at($0, 21), isAllDay: false, isPrivate: false) }
    env.replan()
    let p = try XCTUnwrap(store.pendingChangeSet)
    XCTAssertFalse(p.ops.contains { $0.after?.taskId == report.id })
    XCTAssertEqual(p.notPlaced, [report.id])
  }

  /// Work that gave up its time and finds no other goes back to the list; it never stays under the due work.
  func testWorkThatMadeRoomNeverOverlaps() throws {
    fill(missed: 0, unbooked: 0)
    let report = open("Hand in lab report")
    let song = TaskItem(title: "Long practice", estimateMinutes: 660, now: at(-5, 9))
    store.mutate(undoable: false) { d in
      d.tasks = d.tasks.filter { $0.id == report.id } + [song]
      d.blocks = d.blocks.filter { $0.taskId == report.id } + [Block(title: song.title, taskId: song.id, start: at(3, 9), end: at(3, 20), now: at(-5, 9))]
    }
    env.events = [2, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17].map { ExternalEvent(id: "\($0)", calendarId: "c", calendarTitle: "Trip", title: "Away", start: at($0, 9), end: at($0, 21), isAllDay: false, isPrivate: false) }
    env.replan()
    let (ops, booked) = try plan("No room")
    XCTAssertEqual(booked.map(\.title), ["Hand in lab report"])
    XCTAssertEqual(ops.first { $0.before?.taskId == song.id }?.kind, .remove)
  }

  /// "Do after": a step is never booked while the one before it is left without a time.
  func testStepsStayTogetherAfterWeeksAway() throws {
    fill(missed: 0, unbooked: 0)
    let first = TaskItem(title: "Outline", estimateMinutes: 60, now: at(-20, 9))
    var second = TaskItem(title: "Write up", estimateMinutes: 60, now: at(-20, 9)); second.dependsOn = [first.id]
    store.mutate(undoable: false) { d in
      d.tasks += [first, second]
      d.blocks += [(first, -12), (second, -2)].map { Block(title: $0.0.title, taskId: $0.0.id, start: at($0.1, 9), end: at($0.1, 10), now: at(-20, 9)) }
    }
    env.replan()
    let (_, booked) = try plan("Steps")
    let a = try XCTUnwrap(booked.first { $0.title == "Outline" }), b = try XCTUnwrap(booked.first { $0.title == "Write up" })
    XCTAssertLessThanOrEqual(a.end, b.start)
  }

  /// Clearing the next days and pressing Replan used to answer "Nothing was missed".
  func testReplanOffersNewTimeForDaysJustCleared() throws {
    fill(missed: 0, unbooked: 0)
    let econ = store.goals.first { $0.title == core }!
    let names = ["Syllabus", "Past paper", "Mark it", "Weak topic", "Second topic"], days = [2, 3, 3, 4, 6]
    var tasks = names.map { TaskItem(title: $0, goalId: econ.id, estimateMinutes: 90, now: at(-5, 9)) }
    tasks[4].dependsOn = [tasks[3].id]
    store.mutate(undoable: false) { d in
      d.tasks = tasks
      d.blocks = zip(tasks, days).enumerated().map { i, x in Block(title: x.0.title, taskId: x.0.id, goalId: econ.id, start: at(x.1, 11 + Double(i)), end: at(x.1, 12.5 + Double(i)), now: at(-5, 9)) }
    }
    env.replan()
    XCTAssertNil(store.pendingChangeSet, "nothing missed, nothing cleared")
    let ids = store.blocks.prefix(4).map(\.id)
    store.mutate { d in for i in d.blocks.indices where ids.contains(d.blocks[i].id) { d.blocks[i].deletedAt = AppClock.now } }
    env.replan()
    let (ops, booked) = try plan("Cleared")
    XCTAssertEqual(Set(ops.map(\.kind)), [.add])
    XCTAssertEqual(booked.map(\.title), names, "all back once, before the step that follows")
    XCTAssertTrue(env.accept(try XCTUnwrap(store.pendingChangeSet), kept: true))
    XCTAssertEqual(store.blocks.count, 5)
    env.replan()
    XCTAssertNil(store.pendingChangeSet, "not offered twice")
  }

  /// A day made lighter keeps some work, so what came off it is not pushed back on.
  func testReplanLeavesALightenedDayAlone() {
    fill(missed: 0, unbooked: 0)
    store.mutate(undoable: false) { d in d.blocks = [3.0, 9, 12].enumerated().map { i, h in Block(title: d.tasks[i].title, taskId: d.tasks[i].id, start: at(3, h + 8), end: at(3, h + 9), now: at(-5, 9)) } }
    let id = store.blocks[0].id
    store.mutate { d in d.blocks[d.blocks.firstIndex { $0.id == id }!].deletedAt = AppClock.now }
    env.replan()
    XCTAssertNil(store.pendingChangeSet)
  }

  /// Two missed gym sessions with different names once landed on the same day.
  func testOneSessionADayForAGoalWithAWeeklyRhythm() throws {
    fill(missed: 0, unbooked: 0)
    var gym = Goal(title: "Gym 4x a week", now: at(-10, 9)); gym.weekRhythm = WeekRhythm(sessions: 4, minutes: 75)
    let tasks = [("Upper body", 75), ("Session 2", 75), ("Plan meals", 30)].map { TaskItem(title: $0.0, goalId: gym.id, estimateMinutes: $0.1, now: at(-5, 9)) }
    store.mutate(undoable: false) { d in
      d.goals.append(gym); d.tasks = tasks
      d.blocks = tasks.enumerated().map { i, t in Block(title: t.title, taskId: t.id, goalId: gym.id, start: at(1, 9 + Double(i) * 2), end: at(1, 9 + Double(i) * 2 + Double(t.estimateMinutes) / 60), now: at(-5, 9)) }
    }
    env.replan()
    let (_, booked) = try plan("Gym")
    let days = Dictionary(uniqueKeysWithValues: booked.map { ($0.title, env.calendar.startOfDay(for: $0.start)) })
    XCTAssertEqual(days["Upper body"], at(2, 0)); XCTAssertEqual(days["Session 2"], at(3, 0)); XCTAssertEqual(days["Plan meals"], at(2, 0))
  }
}
