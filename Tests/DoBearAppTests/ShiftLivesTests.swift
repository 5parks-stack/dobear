import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBear

/// People with odd hours who are badly behind: shifts past midnight, other hours on some days, days off mid-week, meals,
/// time kept free, 60 late tasks and a week away. Plans are often left waiting while work is deleted, finished, moved and
/// undone, and only then kept. `DOBEAR_SHIFT_RUNS` / `DOBEAR_SHIFT_FIRST` choose the seeds.
@MainActor final class ShiftLivesTests: XCTestCase {
  private struct Dice {
    var state: UInt64
    mutating func next(_ n: Int) -> Int {
      state ^= state << 13; state ^= state >> 7; state ^= state << 17
      return Int(state % UInt64(max(1, n)))
    }
    mutating func pick<T>(_ a: [T]) -> T? { a.isEmpty ? nil : a[next(a.count)] }
  }
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }
  private var cal: Calendar { env.calendar }
  private var monday = Date()
  private func at(_ day: Int, _ hour: Int = 0) -> Date { cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: day, to: monday)!)! }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-shift-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() async throws { AppClock.override = nil; env = nil; try? FileManager.default.removeItem(at: folder) }

  private func hours(_ r: inout Dice) -> WorkHours {
    let h = [(1320, 360), (1200, 120), (540, 1020), (840, 1320), (1080, 1440), (360, 840), (1020, 60)][r.next(7)]
    return WorkHours(startMinute: h.0, endMinute: h.1)
  }

  private func seed(_ r: inout Dice, _ n: Int) throws {
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("s\(n).json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil; env.sync.notesService = nil
    monday = AppCalendar.current.date(from: DateComponents(year: 2028, month: 5, day: 1))!
    AppClock.override = at(0, 7).addingTimeInterval(7); env.selectedDate = AppClock.now
    var p = PlannerPreferences(workDays: Set((1...7).filter { _ in r.next(3) > 0 } + [2]), hours: hours(&r))
    for d in 1...7 where r.next(4) == 0 { p.weekdayHours = (p.weekdayHours ?? [:]).merging([d: hours(&r)]) { $1 } }
    if r.next(3) == 0 { p.restDays = [at(2 + r.next(5))] }
    p.lateHoursCountForPreviousDay = r.next(2) == 0
    if r.next(2) == 0 { p.meals = try JSONDecoder().decode([MealBreak].self, from: Data(#"[{"title":"Break","minute":30,"minutes":30},{"title":"Lunch","minute":780,"minutes":45},{"title":"Supper","minute":1380,"minutes":30}]"#.utf8)) }
    p.answerPlanning()
    let goal = Goal(title: "Course", now: at(-10))
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true; d.settings.ai.enabled = false; d.settings.planner = p
      d.goals = [goal]
      d.tasks = (0..<60).map { TaskItem(title: "Late \($0)", goalId: $0 % 3 == 0 ? goal.id : nil, estimateMinutes: [15, 30, 45, 90, 180][$0 % 5], dueDate: at(-1 - $0 % 7), now: at(-10)) }
    }
  }

  func testRandomShifts() throws {
    let vars = ProcessInfo.processInfo.environment
    let runs = Int(vars["DOBEAR_SHIFT_RUNS"] ?? "") ?? 8, first = Int(vars["DOBEAR_SHIFT_FIRST"] ?? "") ?? 1
    var checked = 0
    for n in first..<(first + runs) {
      var r = Dice(state: UInt64(n) &* 0x9E37_79B9_7F4A_7C15 | 1), story = [String]()
      try seed(&r, n)
      steps: for step in 0..<30 {
        let now = AppClock.now
        var old: [UUID: Block]?
        let open = store.blocks.filter { $0.completedAt == nil }
        switch r.next(15) {
        case 0, 1: env.planWeek(); story.append("propose week")
        case 2: env.replan(); story.append("propose replan")
        case 3: env.present(env.planDay()); story.append("propose today")
        case 4, 5, 6:
          guard let p = store.pendingChangeSet else { continue }
          let before = store.data
          old = Dictionary(before.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
          env.accept(p, kept: true); story.append("keep \(p.ops.count)")
          if store.data.blocks != before.blocks {
            let kept = store.blocks
            _ = store.undo()
            func live(_ b: [Block]) -> [String] { b.filter { !$0.isDeleted }.map { "\($0.id) \($0.start) \($0.end)" }.sorted() }
            if live(store.data.blocks) != live(before.blocks) { XCTFail("seed \(n) step \(step): undoing a kept plan left something: \(story.suffix(6))") }
            _ = store.redo()
            if live(store.blocks) != live(kept) { XCTFail("seed \(n) step \(step): redo of a kept plan differs: \(story.suffix(6))") }
          }
        case 7: AppClock.override = now.addingTimeInterval(Double([1, 5, 24, 60, 170][r.next(5)]) * 3600); env.selectedDate = AppClock.now; story.append("time passes to \(AppClock.now)")
        case 8: for _ in 0..<5 { if let t = r.pick(store.tasks) { store.delete(t.id, in: \.tasks) } }; story.append("delete five")
        case 9: if let t = r.pick(store.tasks.filter { !$0.isDone }) { Actions.toggle(t, store: store); story.append("finish \(t.title)") }
        case 10: if let b = r.pick(open.filter { $0.start > now }) { var m = b; m.start = b.start.addingTimeInterval(Double(r.next(9) - 2) * 1800); m.end = m.start.addingTimeInterval(b.duration); env.apply(.move, before: b, after: m, reason: "Move"); story.append("drag \(b.title) to \(m.start)") }
        case 11: if let t = r.pick(store.tasks.filter { !$0.isDone }) { let s = now.addingTimeInterval(Double(2 + r.next(60)) * 1800); let b = Block(title: t.title, taskId: t.id, start: s, end: s.addingTimeInterval(1800)); env.apply(.add, before: nil, after: b, reason: "Add"); story.append("book \(t.title) by hand \(s)") }
        case 12: for _ in 0..<(1 + r.next(4)) { _ = store.undo() }; story.append("undo a few")
        case 13: _ = store.redo(); story.append("redo")
        default: if let b = r.pick(open.filter { $0.start < now }) { Actions.setDone(true, block: b, env: env); story.append("tick") }
        }
        var bad = FiguresCheck(env).wrong
        if let old {
          let p = store.settings.planner, live = store.blocks.filter { $0.completedAt == nil }
          for b in live where old[b.id].map({ $0.isDeleted || $0.start != b.start }) ?? true {
            checked += 1
            if b.start < now.addingTimeInterval(-300) { bad.append("\(b.title) in the past \(b.start)") }
            if !p.isWorkTime(b.start, calendar: cal) || !p.isWorkTime(b.end.addingTimeInterval(-1), calendar: cal) { bad.append("\(b.title) outside work hours \(b.start) to \(b.end)") }
            for o in live where o.id != b.id && o.start < b.end && o.end > b.start { bad.append("\(b.title) \(b.start) on \(o.title) \(o.start)") }
            if let t = b.taskId { if store.task(t).map({ $0.isDone || $0.isDeleted }) ?? true { bad.append("\(b.title) booked though finished or deleted") } }
            // A plan kept after its start has passed begins now, and the meal moves up to 90 minutes around it.
            if b.start < now.addingTimeInterval(300) { continue }
            for m in p.protectedMeals(in: DateInterval(start: b.start.addingTimeInterval(-86_400), end: b.end.addingTimeInterval(86_400)), calendar: cal) where m.1.start < b.end && m.1.end > b.start { bad.append("\(b.title) \(b.start) over \(m.0)") }
          }
        }
        if !bad.isEmpty { XCTFail("seed \(n) step \(step) now \(now): " + story.suffix(7).joined(separator: " → ") + "\nhours \(store.settings.planner.hours) by day \(store.settings.planner.weekdayHours ?? [:]) days \(store.settings.planner.workDays) late \(store.settings.planner.lateHoursCountForPreviousDay as Any)\n" + Array(Set(bad)).sorted().prefix(5).joined(separator: "\n")); break steps }
      }
    }
    XCTAssertGreaterThan(checked, runs * 5, "too little was planned to prove anything")
  }
}
