import XCTest
@testable import DoBear
@testable import DoBearCore
import DoBearPlanner

/// "Replan missed work automatically" runs every minute with nobody watching. These days are lived minute by minute.
@MainActor final class AutoReplanTests: XCTestCase {
  private var env: AppEnvironment!, folder: URL!, monday: Date!
  private var clock: Date?, prefs: PlannerPreferences!

  override func setUp() async throws {
    (clock, prefs) = (AppClock.override, AppCalendar.preferences)
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("auto-replan-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    monday = AppCalendar.current.date(from: DateComponents(year: 2027, month: 1, day: 11))!
    AppClock.override = at(0, 8)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil; env.sync.notesService = nil
    env.store.mutate(undoable: false) { d in
      d.settings.ai.enabled = false
      d.settings.onboardingCompleted = true
      d.settings.autoApply.replanMissedAutomatically = true
      d.settings.planner = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020),
        deepWorkStartMinute: 540, deepWorkEndMinute: 720, bufferMinutes: 0, freezeHorizonMinutes: 0)
      d.settings.planner.avoidsMeals = false
      d.settings.planner.answerPlanning()
    }
  }
  override func tearDown() async throws {
    env.store.saveNow(); env = nil
    AppClock.override = clock; AppCalendar.preferences = prefs
    try FileManager.default.removeItem(at: folder)
  }

  private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    let c = AppCalendar.current
    return c.date(bySettingHour: hour, minute: minute, second: 0, of: c.date(byAdding: .day, value: day, to: monday)!)!
  }
  @discardableResult private func book(_ title: String, _ start: Date, _ minutes: Int) -> UUID {
    let t = TaskItem(title: title, estimateMinutes: minutes, now: at(-2, 9))
    let b = Block(title: title, taskId: t.id, start: start, end: start.addingTimeInterval(Double(minutes) * 60), now: at(-2, 9))
    env.store.mutate(undoable: false) { $0.tasks.append(t); $0.blocks.append(b) }
    return b.id
  }
  private func start(_ id: UUID) -> Date { env.store.blocks.first { $0.id == id }!.start }
  /// Every five minutes from the clock's time until `end`; returns each move made.
  @discardableResult private func live(until end: Date) -> [String] {
    var log: [String] = []
    while AppClock.now < end {
      AppClock.override = AppClock.now.addingTimeInterval(300)
      let was = Dictionary(uniqueKeysWithValues: env.store.blocks.map { ($0.id, $0.start) })
      env.runAutomatic()
      for b in env.store.blocks where was[b.id] != b.start { log.append("\(TimeFormat.day(AppClock.now, now: monday)) \(TimeFormat.time(AppClock.now)) \(b.title) → \(TimeFormat.day(b.start, now: monday)) \(TimeFormat.time(b.start))") }
      let live = env.store.blocks.filter { !$0.isDeleted && $0.completedAt == nil && $0.end > AppClock.now }.sorted { $0.start < $1.start }
      for (a, b) in zip(live, live.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, "\(a.title) runs into \(b.title) at \(AppClock.now)") }
    }
    return log
  }

  func testEveningWorkStaysWhereItWasPut() {
    let evening = book("Practise guitar", at(0, 19), 60), late = book("Call mum", at(0, 21), 30)
    let log = live(until: at(0, 18, 55))
    XCTAssertEqual(start(evening), at(0, 19), "\(log)")
    XCTAssertEqual(start(late), at(0, 21), "\(log)")
  }

  func testNothingMovesWhileItIsBeingWorkedOn() {
    let a = book("Draft", at(0, 9), 60), b = book("Edit", at(0, 10), 60)
    AppClock.override = at(0, 9)
    var s = FocusSession(title: "Draft", blockId: a, taskId: env.store.blocks[0].taskId, start: at(0, 9), plannedMinutes: 60, blocking: .off, now: at(0, 9))
    env.store.mutate(undoable: false) { $0.sessions.append(s) }
    let log = live(until: at(0, 10, 40))
    XCTAssertEqual(start(a), at(0, 9), "\(log)")
    XCTAssertEqual(start(b), at(0, 10), "\(log)")
    s.end = at(0, 10, 40)
    env.store.mutate(undoable: false) { $0.sessions = [s] }
  }

  func testAMissedDayIsMovedNotShuffled() {
    for (i, t) in ["One", "Two", "Three", "Four", "Five"].enumerated() { book(t, at(0, 9 + i), 60) }
    let log = live(until: at(3, 23))
    // At most once in the day and once after work, for each block.
    XCTAssertLessThanOrEqual(log.count, 5 * 2 * 4, "\(log)")
    for b in env.store.blocks { XCTAssertGreaterThanOrEqual(b.start, at(3, 9)) }
  }

  func testAnUndoneMoveStaysUndone() {
    let a = book("Draft", at(0, 9), 60)
    live(until: at(0, 10, 5))
    XCTAssertGreaterThanOrEqual(start(a), at(0, 10))
    env.undoAutomatic()
    XCTAssertEqual(start(a), at(0, 9))
    let log = live(until: at(0, 23))
    XCTAssertEqual(start(a), at(0, 9), "\(log)")
  }

  func testAPastEventIsLeftAloneWhenAsked() {
    env.store.mutate(undoable: false) { $0.settings.planner.leavePastEventsAlone = true }
    let exam = book("Chemistry exam", at(0, 10), 60)
    env.store.mutate(undoable: false) { $0.tasks[0].dueDate = self.at(0, 10) }
    let log = live(until: at(1, 12))
    XCTAssertEqual(start(exam), at(0, 10), "\(log)")
  }
}
