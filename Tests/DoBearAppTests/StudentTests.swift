import DoBearCore
import DoBearPlanner
import SwiftUI
import XCTest
@testable import DoBear

/// Random exam terms: topics rated, past papers, exams moved, dropped and passed, marks entered late, goals finished and
/// reopened, and the week planned in between. Study is booked before the exam's day and never for an exam that is over.
/// `DOBEAR_TERM_RUNS` / `DOBEAR_TERM_FIRST` choose the seeds.
@MainActor final class StudentTests: XCTestCase {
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
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-term-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() async throws { AppClock.override = nil; env = nil; try? FileManager.default.removeItem(at: folder) }

  private func seed(_ r: inout Dice, _ n: Int) {
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("s\(n).json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil; env.sync.notesService = nil
    monday = AppCalendar.current.date(from: DateComponents(year: 2028, month: 3, day: 6))!
    AppClock.override = at(0, 8).addingTimeInterval(7); env.selectedDate = AppClock.now
    let season = Season(title: "Spring", start: at(0), end: at(84))
    var goals = [Goal](), marks = [Milestone](), tasks = [TaskItem]()
    for (i, name) in ["Physics", "Maths", "French"].enumerated() {
      var g = Goal(seasonId: season.id, title: name, now: at(0)); g.kind = .outcome; g.targetText = ["80%", "A", nil][i]
      if i == 2, r.next(2) == 0 { g.endDate = at(30 + r.next(40)) }
      goals.append(g)
      for t in 0..<3 { marks.append(Milestone(goalId: g.id, title: "Topic \(t)", order: t)) }
      if i < 2 { for e in 0...r.next(2) { marks.append(Milestone(goalId: g.id, title: "Paper \(e + 1)", dueDate: at(6 + r.next(45) + e * 5, 9 + r.next(6)), isPinned: true, order: 9 + e)) } }
      for t in 0..<4 { tasks.append(TaskItem(title: "\(name) past paper \(t)", goalId: g.id, milestoneId: t < 3 ? marks.last { $0.goalId == g.id && $0.title == "Topic \(t)" }?.id : nil,
                                             estimateMinutes: [45, 60, 90][r.next(3)], dueDate: r.next(3) == 0 ? at(3 + r.next(40)) : nil, now: at(0))) }
    }
    tasks += (0..<3).map { TaskItem(title: "Laundry \($0)", estimateMinutes: 30, now: at(0)) }
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true; d.settings.ai.enabled = false; d.settings.planner.answerPlanning()
      d.seasons = [season]; d.goals = goals; d.milestones = marks; d.tasks = tasks
    }
  }

  func testRandomTerms() throws {
    let vars = ProcessInfo.processInfo.environment
    let runs = Int(vars["DOBEAR_TERM_RUNS"] ?? "") ?? 10, first = Int(vars["DOBEAR_TERM_FIRST"] ?? "") ?? 1
    var checked = 0
    for n in first..<(first + runs) {
      var r = Dice(state: UInt64(n) &* 0x9E37_79B9_7F4A_7C15 | 1), story = [String]()
      seed(&r, n)
      steps: for step in 0..<40 {
        let now = AppClock.now, old = Dictionary(store.data.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let exams = store.milestones.filter(\.isPinned), goal = r.pick(store.goals)
        var planned = false, result = false
        func keep() { if let p = store.pendingChangeSet { env.accept(p, kept: true) }; planned = true }
        switch r.next(16) {
        case 0, 1, 2: env.planWeek(); keep(); story.append("plan week")
        case 3: env.present(env.planDay()); keep(); story.append("plan today")
        case 4: env.replan(); keep(); story.append("replan")
        case 5, 6: AppClock.override = now.addingTimeInterval(Double([2, 24, 24, 80, 200][r.next(5)]) * 3600); env.selectedDate = AppClock.now; story.append("time passes to \(AppClock.now)")
        case 7: if let e = r.pick(exams) { let to = at(r.next(80), 9 + r.next(6)); GoalKindFlow.update(milestone: e.id, store: store) { $0.dueDate = to }; story.append("\(e.title) moved to \(to)") }
        case 8: if let e = r.pick(exams) { store.delete(e.id, in: \.milestones); story.append("exam dropped") }
        case 9: if let g = goal { GoalKindFlow.setResult(g.result == nil ? GoalResult(text: "82%", percent: 82, hit: true, noResult: false, date: now) : nil, goal: g.id, store: store); result = true; story.append("result \(g.title) \(g.result == nil)") }
        case 10: if let m = r.pick(store.milestones.filter { !$0.isPinned }) { GoalKindFlow.rate(m, 1 + r.next(5), store: store); story.append("rate") }
        case 11: if let e = r.pick(exams.filter { $0.dueDate! < now }) { GoalKindFlow.update(milestone: e.id, store: store) { $0.result = GoalResult(text: "61", percent: 61, date: now); $0.isDone = true }; story.append("late mark") }
        case 12: if let g = goal { store.upsert(Milestone(goalId: g.id, title: "New paper", dueDate: at(r.next(80), 10), isPinned: true, order: 20), in: \.milestones); story.append("new exam for \(g.title)") }
        case 13: if let b = r.pick(store.blocks.filter { $0.completedAt == nil && $0.start < now }) { Actions.setDone(true, block: b, env: env); story.append("tick") }
        case 14: if let g = goal { Actions.setGoal(g, done: !g.isCompleted, store: store); story.append("finish or reopen \(g.title)") }
        default: _ = store.undo(); story.append("undo")
        }
        var bad = FiguresCheck(env).wrong
        let at = AppClock.now
        if planned { for b in store.blocks where b.completedAt == nil && old[b.id].map({ $0.isDeleted || $0.start != b.start }) ?? true {
          guard let g = store.goal(b.goalId ?? store.task(b.taskId)?.goalId), g.goalKind == .outcome else { continue }
          checked += 1
          let new = old[b.id].map(\.isDeleted) ?? true
          if new, g.isCompleted || OutcomeTimeline.blocksPlanning(goal: g, milestones: store.milestones, now: at, calendar: cal) { bad.append("\(b.title) booked \(b.start) though \(g.title) is over") }
          if let last = OutcomeTimeline.workDeadline(goal: g, milestones: store.milestones, now: at, calendar: cal), b.end > last { bad.append("\(b.title) booked \(b.start), after its exam \(last)") }
        } }
        for g in store.goals {
          let t = env.trajectory(g)
          if !t.progressFraction.isFinite || !t.expectedFraction.isFinite || t.progressFraction < 0 || t.progressFraction > 1.0001 { bad.append("\(g.title) progress \(t.progressFraction) of \(t.expectedFraction)") }
          if g.result == nil, t.labelOverride == "Awaiting result", OutcomeTimeline.nextExam(goal: g, milestones: store.milestones, now: at, calendar: cal) != nil, !g.isCompleted { bad.append("\(g.title) awaits a result with an exam ahead") }
          if (g.result != nil) != g.isCompleted, result, goal?.id == g.id { bad.append("result and done disagree for \(g.title)") }
        }
        if !bad.isEmpty { XCTFail("seed \(n) step \(step) now \(at): " + story.suffix(6).joined(separator: " → ") + "\n" + bad.prefix(5).joined(separator: "\n")); break steps }
      }
    }
    XCTAssertGreaterThan(checked, runs * 5, "too little was planned to prove anything")
  }
}
