import DoBearCore
import DoBearPlanner
import SwiftUI
import XCTest

@testable import DoBear

/// Invented new people go through setup without the Coach or any permission: odd days and hours, vague or strange words,
/// going back, leaving and coming back. Then they use their first two days.
/// `DOBEAR_NEW_RUNS` / `DOBEAR_NEW_FIRST` choose the people.
@MainActor final class NewPeopleTests: XCTestCase {
  private struct Dice {
    var state: UInt64
    mutating func next(_ n: Int) -> Int {
      state ^= state << 13; state ^= state >> 7; state ^= state << 17
      return Int(state % UInt64(max(1, n)))
    }
    mutating func pick<T>(_ a: [T]) -> T { a[next(a.count)] }
  }

  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }

  override func tearDown() async throws { AppClock.override = nil; env = nil }

  private func open() {
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
  }

  private static let words = [
    "Get a job", "learn spanish and go to the gym 4x a week", "Pass my Maths A-level on 14 June. Also run a 5k", "idk", "...",
    "Write my thesis\nLearn guitar\nSave £3000\nSleep better", "减肥、学英语", "عايز أتعلم برمجة", "🏋️ gym\n📚 read 12 books", "launch my startup by March",
    "finish 40 maths exercises, revise biology, driving test on 3/2", "Read 3 times per week\nSwim 7x a week\nCode 20 hours a week", "be happier",
    "I want to stop procrastinating and actually finish my portfolio, my exam is on 20 January, and I need to clean the house",
    String(repeating: "I want to do a lot of things this season and ", count: 60), "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl", "Goal, goal, goal\nGoal", "5km",
  ]

  /// What is wrong with what setup or the planner just booked.
  private func broken(since old: Set<UUID>) -> [String] {
    var out = FiguresCheck(env).wrong
    let cal = env.calendar, now = AppClock.now, prefs = store.settings.planner
    let live = store.blocks.filter { !$0.kind.isReservation && $0.completedAt == nil }
    let kept = store.blocks.filter { $0.kind == .protected }
    for b in live where !old.contains(b.id) {
      if b.start < now.addingTimeInterval(-300) { out.append("\(b.title) in the past: \(b.start)") }
      if b.minutes < 5 || b.minutes > 240 { out.append("\(b.title) is \(b.minutes) minutes") }
      let day = cal.startOfDay(for: b.start), eve = cal.date(byAdding: .day, value: -1, to: day)!
      if ![day, eve].contains(where: { d in
        let w = prefs.hours(on: d, calendar: cal).window(on: d, calendar: cal)
        return prefs.isWorking(d, calendar: cal) && w.start <= b.start && b.end <= w.end
      }) { out.append("\(b.title) outside work hours: \(b.start)") }
      for o in live where o.id != b.id && o.start < b.end && o.end > b.start { out.append("\(b.title) on \(o.title) at \(b.start)") }
      for o in kept where o.start < b.end && o.end > b.start { out.append("\(b.title) during \(o.title) at \(b.start)") }
      if b.goalId.map({ store.goal($0)?.isDeleted ?? true }) ?? false { out.append("\(b.title) is for a goal that isn’t there") }
      if b.taskId.map({ store.task($0)?.isDeleted ?? true }) ?? false { out.append("\(b.title) is for a task that isn’t there") }
    }
    return out
  }

  /// Mealtimes off in setup, then back on in Settings before coming back: the last button still starts the season.
  func testMealtimesSwitchedBackOnBeforeFinishingSetup() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-new-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    AppClock.override = AppCalendar.current.date(from: DateComponents(year: 2027, month: 1, day: 11, hour: 8))!
    open()
    store.updateSettings { $0.userName = "Sam"; $0.planner.avoidsMeals = true; $0.planner.workDays = Set(1...7); $0.planner.hours = WorkHours(startMinute: 11 * 60, endMinute: 14 * 60) }
    var flow = OnboardingFlow()
    flow.attach(env)
    flow.journey.welcomed = true
    flow.advance()
    flow.journey.coachChosen = true; flow.journey.ramble = "Write my thesis\nLearn guitar"
    flow.advance(); flow.advance()
    XCTAssertEqual(flow.journey.step, .week)
    store.updateSettings { $0.planner.avoidsMeals = false }
    flow.setUpLater()
    store.updateSettings { $0.planner.avoidsMeals = true; $0.onboardingCompleted = false }
    flow = OnboardingFlow(); flow.attach(env); flow.enter(flow.journey.step)
    flow.advance(); flow.advance()
    flow.journey.drawSignature = false; flow.journey.signature = "Sam"
    flow.advance()
    XCTAssertEqual(flow.journey.step, .launch)
    flow.advance()
    XCTAssertTrue(store.settings.onboardingCompleted, flow.notice ?? "")
    XCTAssertFalse(store.blocks.isEmpty)
  }

  func testNewPeopleGetAWorkingWeek() throws {
    let vars = ProcessInfo.processInfo.environment
    let runs = Int(vars["DOBEAR_NEW_RUNS"] ?? "") ?? 40, first = Int(vars["DOBEAR_NEW_FIRST"] ?? "") ?? 0
    for n in first..<(first + runs) {
      var r = Dice(state: UInt64(n &* 2_654_435_761 &+ 88_172_645))
      for _ in 0..<5 { _ = r.next(9) }
      folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-new-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let cal = AppCalendar.current
      let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 30))!
      AppClock.override = cal.date(byAdding: .minute, value: r.pick([5, 200, 480, 545, 700, 960, 1130, 1290, 1435]), to: cal.date(byAdding: .day, value: r.next(400), to: start)!)
      open()
      var story = ["\(AppClock.now)"]
      var flow = OnboardingFlow()
      flow.attach(env)
      store.updateSettings { s in
        s.userName = "Sam"
      }
      flow.journey.welcomed = true
      if r.next(3) == 0 { flow.journey.weeks = 1 + r.next(26); story.append("\(flow.journey.weeks) weeks") }
      if r.next(4) == 0 { flow.journey.start = cal.date(byAdding: .day, value: r.next(12), to: flow.journey.start)!; story.append("starts \(flow.journey.start)") }
      let text = r.pick(Self.words)
      story.append(String(text.prefix(40)))
      var earlier = Set<UUID>(), steps = 0, been = Set<OnboardingStep>()
      while !(store.settings.onboardingCompleted && !env.showOnboarding && steps > 0), steps < 60 {
        steps += 1
        let step = flow.journey.step, fresh = been.insert(step).inserted
        if step == .dream, fresh { flow.journey.coachChosen = true; flow.journey.ramble = text }
        if step == .questions {
          for q in flow.journey.questions where r.next(2) == 0 {
            flow.journey.notes[q.prompt] = r.pick(q.options + ["14 June", "yesterday", "no idea", "31/2", "next friday"])
          }
          if flow.journey.keptGoals.isEmpty { flow.journey.goals.append(DraftGoal(title: "Something")) }
        }
        if step == .week, fresh {
          store.updateSettings { s in
            switch r.next(6) {
            case 0: s.planner.hours = WorkHours(startMinute: 18 * 60, endMinute: 2 * 60)
            case 1: s.planner.workDays = [r.next(7) + 1]
            case 2: s.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 10 * 60)
            case 3: s.planner.workDays = Set(1...7)
            default: break
            }
          }
          if r.next(2) == 0 { flow.addCommitment(r.pick(["School", "Job", "Church"])); story.append("commitment") }
          // As the mealtimes switch on this page does.
          let meals = r.pick([nil, true, false])
          if let meals, meals != store.settings.planner.avoidsMeals { store.updateSettings { $0.planner.avoidsMeals = meals }; flow.measureFreeTime() }
          story.append("meals \(store.settings.planner.avoidsMeals)")
        }
        if step == .goals, r.next(5) == 0, let g = flow.journey.focusGoals.last { flow.removeGoal(g.id); story.append("goal removed") }
        if step == .goals, flow.journey.focusGoals.isEmpty { flow.journey.goals.append(DraftGoal(title: "Something")) }
        if step == .goals, fresh {
          for g in flow.journey.goals where !g.isSupportArea && r.next(3) == 0 {
            var g = g
            for _ in 0...r.next(6) { g.stepWeek(r.pick([1, 1, -1])) }
            if r.next(4) == 0 { g.title += " properly" }
            flow.updateDraftGoal(g)
          }
          if flow.journey.focusGoals.isEmpty { flow.journey.goals.append(DraftGoal(title: "Something")) }
          if flow.overBy > 0 { switch r.next(4) { case 0: flow.fitHours(); case 1: flow.dropLowest(); case 2: flow.keepAnyway(); default: break } }
        }
        if step == .promise { flow.journey.drawSignature = false; flow.journey.signature = "Sam" }
        if step == .launch, r.next(3) == 0 { flow.journey.firstWeekFill = r.pick(FirstWeekPlanner.Fill.allCases); flow.planFirstWeek() }
        switch r.next(9) {
        case 0 where step != .start: flow.back(); story.append("back from \(step)"); continue
        case 1:
          flow.setUpLater(); store.saveNow(); open()
          story.append("left at \(step)")
          // Meanwhile, in the app.
          for _ in 0..<r.next(4) {
            switch r.next(7) {
            case 0: store.updateSettings { $0.planner.avoidsMeals.toggle() }; story.append("meals switched")
            case 1: if let g = store.goals.first { store.mutate { d in d.goals.indices.filter { d.goals[$0].id == g.id }.forEach { d.goals[$0].archived = true } }; story.append("goal archived") }
            case 2: if let t = store.tasks.first(where: { !$0.isDone }) { Actions.toggle(t, store: store); story.append("ticked") }
            case 3: AppClock.override = AppClock.now.addingTimeInterval(Double(1 + r.next(20)) * 40_000 + 7); story.append("later: \(AppClock.now)")
            case 4: store.upsert(Goal(title: "Own goal"), in: \.goals); story.append("own goal")
            case 5: store.updateSettings { $0.planner.workDays = Set((0...r.next(7)).map { _ in r.next(7) + 1 }) }; story.append("work days")
            default:
              env.present(env.planner.plan(.week(AppClock.now), .pick))
              if let p = store.pendingChangeSet { env.accept(p, kept: true) }
              story.append("planned")
            }
          }
          store.saveNow()
          store.updateSettings { $0.onboardingCompleted = false }
          flow = OnboardingFlow(); flow.attach(env); flow.enter(flow.journey.step)
          continue
        default: break
        }
        XCTAssertTrue(flow.canContinue, "person \(n) is stuck at \(flow.journey.step): \(story)")
        let last = flow.journey.step == .launch
        if last { earlier = Set(store.blocks.map(\.id)) }
        flow.advance()
        if last { story.append("start"); if flow.journey.step == .launch, !store.settings.onboardingCompleted {
          story.append("plan checked again")
          if vars["DOBEAR_NEW_SHOW"] != nil { for op in flow.journey.plan?.ops ?? [] { print("  \(op.after.map { b in FirstWeekPlanner.validated(ChangeSet(source: .user, title: "", summary: "", ops: [op]), input: env.input(flow.firstWeek)).ops.isEmpty } == true ? "NO " : "ok ")\(op.after!.title) \(op.after!.start) \(op.after!.minutes)") } }
        } }
        if let bad = flow.notice, bad.contains("couldn’t") { XCTFail("person \(n): \(bad)") }
      }
      guard store.settings.onboardingCompleted else { XCTFail("person \(n) never finished: \(story)"); continue }
      var bad = broken(since: earlier)
      let season = try XCTUnwrap(store.data.seasons.last { !$0.isDeleted })
      let exams = Set(store.data.goals.filter { $0.goalKind == .outcome || $0.seasonId != season.id }.map(\.id))
      for m in store.milestones where !exams.contains(m.goalId) { if let d = m.dueDate, d < cal.startOfDay(for: season.start) || d >= cal.date(byAdding: .day, value: 1, to: season.end)! { bad.append("\(m.title) due \(d), season \(season.start) to \(season.end)") } }
      if store.goals.isEmpty, !story.contains("goal archived") { bad.append("no goals") }
      let wanted = flow.journey.neededHours, free = flow.journey.freeHours ?? 0
      if wanted >= 1, free >= 3, !store.blocks.contains(where: { $0.goalId != nil && !$0.kind.isReservation }) { bad.append("nothing booked: wants \(wanted) h, \(free) h free") }
      // The first two days.
      for _ in 0..<4 where bad.isEmpty {
        AppClock.override = AppClock.now.addingTimeInterval(Double(3 + r.next(10)) * 3600 + 7)
        // Undo may bring back a booking from before.
        let old = Set(store.data.blocks.map(\.id))
        switch r.next(4) {
        case 0:
          store.upsert(TaskItem(title: "Buy milk", estimateMinutes: 15), in: \.tasks)
          env.present(env.planner.plan(.week(AppClock.now), .pick)); story.append("plan week")
        case 1: env.present(env.replanDayPlan()); story.append("replan")
        case 2: if let t = store.tasks.first(where: { !$0.isDone }) { Actions.toggle(t, store: store); story.append("tick") }
        default: store.undo(); story.append("undo")
        }
        if let p = store.pendingChangeSet { env.accept(p, kept: true) }
        bad += broken(since: old)
      }
      store.saveNow()
      if store.saveProblem != nil { bad.append("didn’t save") }
      if !bad.isEmpty { XCTFail("person \(n): \(story)\n" + bad.prefix(5).joined(separator: "\n")) }
    }
  }
}
