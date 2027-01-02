import Combine
@testable import DoBearAI
import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Weeks of real life: a planner full of imported reminders, copies, odd titles, goal time, habits and steps in order,
/// while meetings change, work is missed and every feature acts on the same data. After each action the rules at the
/// bottom must hold. `DOBEAR_LIFE_RUNS` / `DOBEAR_LIFE_FIRST` choose the seeds.
@MainActor final class MessyLifeTests: XCTestCase {
  private struct Reply: SealedProvider {
    let kind = AIProviderKind.codex
    let text: String
    func status() async -> ProviderStatus { ProviderStatus(available: true, detail: "") }
    func complete(_ request: SealedRequest) async throws -> String { text }
  }
  /// Apple Calendar in memory. It keeps DoBear's marker on each event, as EventKit does.
  private final class AppleCalendar: CalendarService, @unchecked Sendable {
    struct Entry { var marker: UUID, title: String, span: DateInterval, modified: Date }
    var entries: [String: Entry] = [:], meetings: [ExternalEvent] = [], refusing = false
    private var made = 0
    func calendarAccess() -> AccessState { .granted }
    func requestCalendarAccess() async -> Bool { true }
    func calendars() -> [CalendarInfo] { [] }
    func ensureDoBearCalendar(existingId: String?) throws -> String { "dobear" }
    func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] {
      // DoBear's own events are dropped by their marker, as EventKitCalendarService does.
      meetings.filter { $0.end > interval.start && $0.start < interval.end }
    }
    func upsertMirror(of b: Block, calendarId: String) throws -> String {
      guard !refusing, b.end > b.start else { throw CocoaError(.fileWriteUnknown) }
      let span = DateInterval(start: b.start, end: b.end)
      let id = b.calendarEventId.flatMap { entries[$0]?.marker == b.id ? $0 : nil } ?? entries.first { $0.value.marker == b.id && $0.value.span.intersects(span) }?.key ?? { made += 1; return "e\(made)" }()
      entries[id] = Entry(marker: b.id, title: b.title, span: span, modified: max(Date(), AppClock.now))
      return id
    }
    func deleteMirror(eventId: String) throws { if refusing { throw CocoaError(.fileWriteUnknown) }; entries[eventId] = nil }
    func mirrorTimes(eventIds: [String]) -> [String: MirrorTime] {
      Dictionary(uniqueKeysWithValues: Set(eventIds).compactMap { id in entries[id].map { (id, MirrorTime($0.span, modified: $0.modified)) } })
    }
    func onChange(_ handler: @escaping @Sendable () -> Void) {}
  }
  private struct Dice: RandomNumberGenerator {
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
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
  private var wide = false
  private var apple: AppleCalendar?
  private func at(_ day: Int, _ hour: Double) -> Date {
    cal.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: cal.date(byAdding: .day, value: day, to: monday)!)!
  }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-life-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() async throws {
    AppClock.override = nil
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }

  private func seed(_ r: inout Dice, _ n: Int) {
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store-\(n).json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    monday = cal.dateInterval(of: .weekOfYear, for: cal.date(from: wide ? [DateComponents(year: 2040, month: 3, day: 7), DateComponents(year: 2040, month: 10, day: 31), DateComponents(year: 2040, month: 12, day: 26), DateComponents(year: 2040, month: 3, day: 21)][n % 4] : DateComponents(year: 2040, month: 5, day: 16))!)!.start
    AppClock.override = at(r.next(5), 7 + Double(r.next(50)) / 4 + 1.0 / 90)
    let now = AppClock.now, start = at([-21, 0, 3, 7][r.next(4)], 0)
    let season = Season(title: "Season", start: start, end: at(63, 0))
    let old = Season(title: "Last one", start: at(-120, 0), end: at(-30, 0))
    var exam = Goal(seasonId: season.id, title: "Good marks", now: start); exam.weeklyHours = 6; exam.kind = .outcome
    var gym = Goal(seasonId: season.id, title: "Gym 4x a week", now: start); gym.weekRhythm = WeekRhythm(sessions: 4, minutes: 60)
    let piano = Goal(seasonId: season.id, title: "Learn the piano", priority: .worth, now: start)
    var hidden = Goal(seasonId: season.id, title: "Private thing", now: start); hidden.isPrivate = true
    var shelved = Goal(seasonId: season.id, title: "Shelved", now: start); shelved.archived = true
    let past = Goal(seasonId: old.id, title: "Old goal", now: old.start)
    let marks = [Milestone(goalId: exam.id, title: "Mock", dueDate: at(9, 0)), Milestone(goalId: exam.id, title: "Final exam", dueDate: at(40, 0), order: 1),
                 Milestone(goalId: piano.id, title: "First song", dueDate: at(20, 0))]
    var tasks = [TaskItem]()
    let odd = ["🎂 Mum’s birthday!!", "call dentist???", "“Quoted” & <tagged> \\ slash", "اتصل بالبنك", String(repeating: "very long title ", count: 14), "a", "Line one\nline two", "50% off; DROP TABLE"]
    for i in 0..<130 {
      var t = TaskItem(title: i < odd.count ? odd[i] : "Reminder \(i)", estimateMinutes: [30, 30, 30, 5, 240][i % 5], now: at(-60, Double(i) / 10))
      t.reminderId = "r\(i)"; tasks.append(t)
    }
    for i in 0..<14 { tasks.append(TaskItem(title: "Workout", estimateMinutes: 60, dueDate: at(i - 14, 0), now: at(-40, 0))) }
    for g in [exam, piano, hidden, shelved, past] {
      for i in 0..<6 {
        var t = TaskItem(title: "\(g.title) \(i)", goalId: g.id, estimateMinutes: [45, 60, 90, 25, 120, 600][i], dueDate: i % 2 == 0 ? at(i * 4, 18) : nil, now: at(-10, Double(i)))
        if g.id == exam.id { t.milestoneId = marks[i % 2].id }
        if i == 3 { t.status = .waiting; t.waitingOn = "Sam" }
        if i == 2 { t.energy = .draining }
        tasks.append(t)
      }
    }
    for i in 0..<4 {
      var t = TaskItem(title: "Step \(i + 1)", goalId: exam.id, estimateMinutes: 45, now: at(-5, Double(i)))
      if i > 0 { t.dependsOn = [tasks.last!.id] }
      tasks.append(t)
    }
    let group = UUID()
    for i in 0..<2 { var t = TaskItem(title: "Either \(i)", goalId: piano.id, estimateMinutes: 30, now: now); t.choiceGroupId = group; tasks.append(t) }
    var habit = Habit(title: "Read", goalId: piano.id, schedule: .timesPerWeek, timesPerWeek: 3, now: start); habit.durationMinutes = 30
    var blocks = [Block]()
    for i in 0..<5 { blocks.append(Block(title: "Good marks", goalId: exam.id, start: at(i, 16), end: at(i, 17), now: start)) }
    for (i, t) in tasks.suffix(6).prefix(4).enumerated() { blocks.append(Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(i, 11), end: at(i, 11.75), now: start)) }
    let hours = [(8 * 60, 60), (9 * 60, 17 * 60), (18 * 60, 23 * 60), (6 * 60, 14 * 60), (22 * 60, 6 * 60), (17 * 60, 90), (0, 24 * 60)][r.next(wide ? 7 : 4)]
    let allDays = r.next(2) == 0, meals = r.next(2) == 0
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner.hours = WorkHours(startMinute: hours.0, endMinute: hours.1)
      d.settings.planner.workDays = allDays ? Set(1...7) : [2, 3, 4, 5, 6]
      d.settings.planner.avoidsMeals = meals
      d.settings.planner.answerPlanning()
      d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
      d.seasons = [old, season]; d.goals = [exam, gym, piano, hidden, shelved, past]; d.milestones = marks; d.tasks = tasks; d.habits = [habit]; d.blocks = blocks
    }
    env.events = [event(at(0, 9), 60), event(at(0, 9.5), 60), event(at(2, 23), 180), event(at(4, 0), 1440, allDay: true)]
    env.selectedDate = now
  }
  private func event(_ start: Date, _ minutes: Double, allDay: Bool = false) -> ExternalEvent {
    ExternalEvent(id: UUID().uuidString, calendarId: "c", calendarTitle: "Work", title: "Meeting", start: start, end: start.addingTimeInterval(minutes * 60), isAllDay: allDay, isPrivate: false)
  }

  // MARK: One thing a person does

  private enum Kind { case plan, replan, other }

  private func act(_ r: inout Dice, _ story: inout [String]) async throws -> Kind {
    let now = AppClock.now, open = store.blocks.filter { $0.completedAt == nil }
    func say(_ s: String) { story.append(s) }
    /// Keep all, keep some or discard.
    func settle(_ r: inout Dice) {
      guard let p = store.pendingChangeSet else { return }
      switch r.next(6) {
      case 0: say("discard"); store.propose(nil)
      case 1:
        let some = Set(p.ops.map(\.id).filter { _ in r.next(2) == 0 })
        say("keep \(some.count) of \(p.ops.count)"); env.accept(p, only: some, kept: true)
      default: say("keep"); env.accept(p, kept: true)
      }
    }
    if wide, r.next(8) == 0 {
      // The background pass, with nobody watching: only what was missed may move.
      let coming = open.filter { $0.end > now }, paused = store.pendingChangeSet
      store.propose(nil)
      store.updateSettings { $0.autoApply.replanMissedAutomatically = true }
      env.runAutomatic(); say("automatic: " + (env.autoToast ?? "nothing"))
      for b in coming where store.blocks.first(where: { $0.id == b.id })?.start != b.start { XCTFail("Moved by itself: \(b.title.prefix(30)) at \(b.start), now \(now)") }
      env.autoToast = nil
      store.updateSettings { $0.autoApply.replanMissedAutomatically = false }
      if let paused { store.propose(paused) }
      return .plan
    }
    if wide, r.next(3) == 0 { edge(&r, say); return .other }
    switch r.next(28) {
    case 22, 23:
      // "Only after 6", "not on Fridays", about a goal, one task or everything.
      var rule = PlanRule(text: "Rule \(story.count)")
      switch r.next(5) {
      case 0: break
      case 1: rule.taskId = r.pick(store.tasks.filter { !$0.isDone })?.id
      default: rule.goalId = r.pick(store.goals)?.id
      }
      let hour = r.next(24)
      switch r.next(7) {
      case 0: rule.from = hour * 60 + 30
      case 1: rule.to = max(30, hour * 60)
      case 2: rule.from = 18 * 60
      case 3: rule.from = 1080; rule.to = 1260; rule.days = [2, 3, 4]
      case 4: rule.offDays = Set((0...r.next(5)).map { _ in 1 + r.next(7) })
      case 5: rule.from = 22 * 60; rule.to = 2 * 60
      default: rule.from = 480; rule.to = 720; rule.days = [1, 7]; rule.offDays = [2, 3, 4, 5, 6]
      }
      var edit = EditOp(kind: .rule, subject: "", before: "", after: "", reason: ""); edit.rule = rule
      say("rule \(rule.times()) on \(rule.taskId.flatMap { store.task($0)?.title.prefix(20) } ?? rule.goalId.flatMap { store.goal($0)?.title.prefix(20) } ?? "everything")")
      var set = ChangeSet(source: .ai, title: "Rule", ops: []); set.edits = [edit]
      env.accept(set, kept: true)
    case 24:
      guard let rule = r.pick(store.settings.planner.savedRules ?? []) else { break }
      say("forget a rule"); store.updateSettings { $0.planner.savedRules?.removeAll { $0.id == rule.id } }
    case 25:
      let days = 2 + r.next(9)
      say("away for \(days) days"); AppClock.override = now.addingTimeInterval(Double(days) * 86_400); env.selectedDate = AppClock.now
    case 26:
      say("a day of back-to-back meetings"); let day = cal.startOfDay(for: now.addingTimeInterval(Double(r.next(4)) * 86_400))
      for i in 0..<14 { env.events.append(event(day.addingTimeInterval(Double(8 + i) * 3600), 55)) }
    case 27:
      say("20 tasks pasted in")
      let goal = r.pick(store.goals)?.id
      store.mutate { d in for i in 0..<20 { d.tasks.append(TaskItem(title: "Pasted \(story.count)-\(i)", goalId: goal, estimateMinutes: [15, 45, 90][i % 3], dueDate: i % 4 == 0 ? now.addingTimeInterval(Double(i) * 40_000) : nil, now: now)) } }
    case 0, 1:
      let m = [20, 90, 300, 900][r.next(4)]
      AppClock.override = now.addingTimeInterval(Double(m) * 60); env.selectedDate = AppClock.now; say("\(m) min later")
    case 2, 3: say("replan"); env.replan(); settle(&r); return .replan
    case 4:
      if r.next(2) == 0 {
        // The light day card, when there is one: its button always has something to add.
        guard let card = CoachProactive.shared.nudges(env).first(where: { $0.kind == .lightDay }) else { return .other }
        say("fill my day · " + card.detail)
        CoachProactive.shared.perform(.fillDay, card, env: env)
        XCTAssertNotNil(store.pendingChangeSet, "Fill my day did nothing")
      } else { say("plan today"); env.present(env.planDay()) }
      settle(&r); return .plan
    case 5, 6: say("plan week"); env.planWeek(); settle(&r); return .plan
    case 7:
      if env.events.count > 7 { say("meeting cancelled"); env.events.remove(at: r.next(env.events.count)) }
      else { let s = now.addingTimeInterval(Double(r.next(200)) * 900), m = Double([15, 45, 120][r.next(3)]); say("meeting \(s) \(m)m"); env.events.append(event(s, m)) }
    case 8, 9:
      guard let b = r.pick(open.filter { $0.start <= now && !$0.kind.isReservation }) ?? r.pick(open.filter { !$0.kind.isReservation }) else { break }
      say("tick \(b.title.prefix(20))"); Actions.setDone(true, block: b, env: env)
    case 10:
      guard let b = r.pick(open.filter { !$0.kind.isReservation && $0.start < now }) else { break }
      let m = Double(5 + r.next(70)); say("focus \(b.title.prefix(20)) \(Int(m))m")
      var s = FocusSession(title: b.title, blockId: b.id, taskId: b.taskId, goalId: b.goalId, start: now.addingTimeInterval(-m * 60), plannedMinutes: Int(m)); s.end = now
      store.mutate(undoable: false) { $0.sessions.append(s) }
      TimeRuleFlow.sessionEnded(s, env: env)
    case 11:
      guard let t = r.pick(store.tasks) else { break }
      say("delete task \(t.title.prefix(20))"); store.delete(t.id, in: \.tasks)
    case 12:
      guard let t = r.pick(store.tasks.filter { !$0.isDone }) else { break }
      say("finish task \(t.title.prefix(20))"); Actions.toggle(t, store: store)
    case 13:
      guard let b = r.pick(open.filter { $0.start > now }) else { break }
      var m = b; m.start = b.start.addingTimeInterval(Double(r.next(20) - 5) * 1800); m.end = m.start.addingTimeInterval(b.duration)
      say("drag \(b.title.prefix(20)) to \(m.start)"); env.apply(.move, before: b, after: m, reason: "Move")
    case 14:
      say("undo"); _ = store.undo()
      if r.next(2) == 0 { say("redo"); _ = store.redo() }
    case 15:
      say("change work hours"); let end = [16, 20, 24][r.next(3)] * 60
      store.updateSettings { $0.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: end) }
    case 16:
      guard let g = r.pick(store.goals.filter { !$0.archived }) else { break }
      say("pause or resume \(g.title)"); let paused = g.isPaused
      store.mutate { d in if let i = d.goals.firstIndex(where: { $0.id == g.id }) { d.goals[i].pausedAt = paused ? nil : now } }
    case 17:
      say("rest day"); let day = cal.startOfDay(for: now.addingTimeInterval(Double(1 + r.next(4)) * 86_400))
      let result = env.planner.rest(day: day); env.present(result); settle(&r); return .plan
    case 18:
      guard let s = store.data.seasons.last, !s.isDeleted else { break }
      let days = r.next(15) - 5
      say("move season \(days) days with its work")
      var set = ChangeSet(source: .user, title: "Season", ops: [])
      set.edits = [s.edit(start: cal.date(byAdding: .day, value: days, to: s.start)!, end: cal.date(byAdding: .day, value: days, to: s.end)!, moveWork: true)]
      env.accept(set, kept: true)
    case 19, 20:
      let goal = store.goals.first { $0.title == "Good marks" }
      guard goal != nil else { break }
      say("coach: break down")
      let n = 3 + r.next(3)
      let parts = (0..<n).map { #"{"title":"Topic \#(story.count)-\#($0)","minutes":\#([30, 45, 60, 90][r.next(4)]),"note":"Notes"}"# }.joined(separator: ",")
      try await coach(#"{"message":"Parts.","ops":[],"edits":[{"op":"planWork","title":"Topic \#(story.count)","tag":"study","parts":[\#(parts)],"reason":"Smaller"}]}"#, "Help me understand topic \(story.count)")
      settle(&r); return .plan
    default:
      say("tick habit"); if let h = store.habits.first { Actions.toggleHabitToday(h, env: env) }
    }
    return .other
  }

  /// Goals put away, steps and habits deleted, work reopened, hours made odd, and the app closed and opened again.
  private func edge(_ r: inout Dice, _ say: (String) -> Void) {
    let now = AppClock.now
    switch r.next(13) {
    case 0:
      guard var g = r.pick(store.goals) else { return }
      say("archive or restore \(g.title)"); g.archived.toggle(); store.upsert(g, in: \.goals)
    case 1:
      guard let g = r.pick(store.goals) else { return }
      say("goal done or reopened \(g.title)"); Actions.setGoal(g, done: !g.isCompleted, store: store)
    case 2:
      guard let m = r.pick(store.milestones) else { return }
      say("delete milestone \(m.title)"); store.delete(m.id, in: \.milestones)
    case 3:
      guard let t = r.pick(store.tasks.filter(\.isDone)) else { return }
      say("reopen \(t.title.prefix(20))"); Actions.toggle(t, store: store)
    case 4:
      guard var t = r.pick(store.tasks.filter { !$0.isDone }) else { return }
      t.estimateMinutes = [5, 25, 200, 700][r.next(4)]; say("\(t.title.prefix(20)) takes \(t.estimateMinutes)m"); store.upsert(t, in: \.tasks)
    case 5:
      guard var t = r.pick(store.tasks.filter { !$0.isDone && $0.subtasks.isEmpty }) else { return }
      say("steps in \(t.title.prefix(20))"); let timed = r.next(2) == 0
      t.subtasks = (0..<3).map { var x = Subtask(title: "Part \($0)"); if timed { x.estimateMinutes = 20 + $0 * 15 }; return x }
      store.upsert(t, in: \.tasks)
    case 6:
      guard var t = r.pick(store.tasks.filter { !$0.subtasks.isEmpty }), let i = t.subtasks.indices.randomElement(using: &r) else { return }
      say("tick a step in \(t.title.prefix(20))"); TaskParts.setDone(&t.subtasks[i], !t.subtasks[i].isDone, now: now); store.upsert(t, in: \.tasks)
    case 7:
      guard let b = r.pick(store.blocks.filter { !$0.kind.isReservation }) else { return }
      say("delete block \(b.title.prefix(20))"); BlockActions.delete(b, env: env)
    case 8:
      guard var h = store.habits.first else { return }
      switch r.next(3) { case 0: h.archived.toggle(); case 1: h.schedule = .daily; default: h.schedule = .weekdays; h.weekdays = [1 + r.next(7)] }
      say("change habit"); store.mutate { $0.habits = [h] }
    case 9:
      let days = Set((0..<(1 + r.next(3))).map { _ in 1 + r.next(7) })
      say("work only on \(days.sorted())"); store.updateSettings { $0.planner.workDays = days }
    case 10:
      let h = [(1320, 360), (1020, 90), (0, 1440), (540, 1020), (720, 780)][r.next(5)]
      say("hours \(h.0) to \(h.1)"); store.updateSettings { $0.planner.hours = WorkHours(startMinute: h.0, endMinute: h.1) }
    case 11:
      guard let g = r.pick(store.goals) else { return }
      say("move tasks to \(g.title)"); for _ in 0..<3 { if var t = r.pick(store.tasks) { t.goalId = g.id; t.milestoneId = nil; t.title = t.title.replacingOccurrences(of: "Private thing", with: "Moved"); store.upsert(t, in: \.tasks) } }
    default:
      say("quit and open again")
      func export() -> [String: NSObject] { ((try? JSONSerialization.jsonObject(with: store.exportJSON())) as? [String: NSObject]) ?? [:] }
      let was = store.data, before = export(), events = env.events
      store.saveNow()
      XCTAssertNil(store.saveProblem)
      let copy = folder.appendingPathComponent("store-\(UUID().uuidString).json")
      XCTAssertNoThrow(try FileManager.default.copyItem(at: store.fileURL, to: copy))
      env = AppEnvironment(store: DataStore(fileURL: copy, buildTag: nil))
      env.calendarService = nil; env.remindersService = nil; env.events = events; env.selectedDate = now
      let ids = { (d: AppData) in [d.tasks.map(\.id), d.blocks.map(\.id), d.goals.map(\.id), (d.habits ?? []).map(\.id)] }
      XCTAssertEqual(ids(was), ids(store.data), "Something changed by closing the app")
      // Compared as written: times are kept to the second.
      let after = export()
      for key in Set(before.keys).union(after.keys).sorted() where before[key] != after[key] {
        let a = before[key] as? [NSObject] ?? [before[key] ?? NSNull()], b = after[key] as? [NSObject] ?? [after[key] ?? NSNull()]
        let d = zip(a, b).first { $0 != $1 }
        XCTFail("\(key) changed by closing the app: \(a.count) to \(b.count)\n\(d.map { "\($0.0)\n\($0.1)" } ?? "")".replacingOccurrences(of: "\n    ", with: " "))
      }
    }
  }

  private func coachInput(_ words: String) -> CoachInput {
    var input = CoachInput(data: store.data)
    let now = AppClock.now
    input.words = words; input.now = now
    input.events = env.busyForCoach(DateInterval(start: now, end: now.addingTimeInterval(14 * 86_400)))
    input.waiting = env.coachChat.waiting(store)
    return input
  }
  private func coach(_ text: String, _ words: String) async throws {
    let service = CoachService(data: { self.store.data }, providers: { _ in [Reply(text: text)] })
    let result = try await service.send(service.preview(skill: .coachChat, input: coachInput(words)))
    if let set = result.changeSet { env.proposeCoachPlan(set) }
  }

  // MARK: What must always hold

  private func broken(_ kind: Kind, before: AppData, proposal: ChangeSet?) -> [String] {
    var out = FiguresCheck(env).wrong
    let now = AppClock.now, old = Dictionary(before.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let live = store.blocks.filter { !$0.kind.isReservation && $0.completedAt == nil }
    if Set(store.data.blocks.map(\.id)).count != store.data.blocks.count { out.append("two blocks under one id") }
    if kind != .other {
      // Whatever DoBear placed is in the future and on nothing else.
      for b in live where old[b.id].map({ $0.isDeleted || $0.start != b.start }) ?? true {
        if b.start < now.addingTimeInterval(-300) { out.append("\(b.title.prefix(30)) booked in the past: \(b.start)") }
        for e in env.events where e.occupiesTime && e.start < b.end && e.end > b.start { out.append("\(b.title.prefix(30)) \(b.start) on a meeting") }
        // A saved rule holds wherever DoBear puts the work. Habits keep their own time.
        let task = b.taskId.flatMap { store.task($0) }
        if task?.habitId == nil, let own = store.settings.planner.following(goalId: b.goalId ?? task?.goalId, taskId: b.taskId) {
          let day = cal.startOfDay(for: b.start), eve = cal.date(byAdding: .day, value: -1, to: day)!
          let inside = [day, eve].contains { d in
            let w = own.hours(on: d, calendar: cal).window(on: d, calendar: cal)
            return own.isWorking(d, calendar: cal) && w.start <= b.start && b.end <= w.end
          }
          if !inside { out.append("\(b.title.prefix(30)) at \(b.start) breaks a rule") }
        }
        for o in live where o.id != b.id && o.start < b.end && o.end > b.start { out.append("\(b.title.prefix(30)) \(b.start) on \(o.title.prefix(30)) \(o.start)") }
        if let t = b.taskId.flatMap({ store.task($0) }) {
          if t.isDone { out.append("booked a finished task \(t.title.prefix(30))") }
          // Time already booked may still move to keep its steps in order.
          if old[b.id].map(\.isDeleted) ?? true, t.goalId.flatMap({ store.goal($0) })?.archived == true { out.append("booked an archived goal's task: \(t.title.prefix(30)) \(b.start), was \(old[b.id].map { "\($0.start)" } ?? "new"), \(proposal?.ops.first { $0.after?.id == b.id }?.reason ?? "no reason")") }
          for step in TaskRules.blockers(t, byId: Dictionary(store.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })) {
            if let s = live.filter({ $0.taskId == step.id && $0.end > now }).map(\.end).max(), s > b.start { out.append("\(t.title) booked before \(step.title) ends") }
          }
        }
      }
      let doubles = Dictionary(grouping: live.filter { $0.end > now && $0.taskId != nil && $0.subtaskId == nil }, by: { $0.taskId! })
      for (id, bs) in doubles where bs.count > 1 {
        let was = before.blocks.filter { !$0.isDeleted && $0.completedAt == nil && $0.taskId == id }.count
        if was < 2, store.task(id)?.routine == nil, store.task(id)?.splitChoice != .split,
           // Long work split over days adds up to the task, one part a day.
           bs.reduce(0, { $0 + $1.minutes }) > (store.task(id).map(BlockLength.required) ?? 0) || Set(bs.map { cal.startOfDay(for: $0.start) }).count < bs.count { out.append("\(bs[0].title.prefix(30)) booked twice") }
      }
    }
    if wide { out += stale() }
    if kind == .replan, let p = proposal, p.ops.contains(where: { $0.kind == .add && $0.reason != "Schedule remaining part" }) { out.append("Replan added work") }
    // The Coach can always be asked: the request rebuilt at sending is the same one.
    let input = coachInput("Move the next thing to tomorrow")
    let a = ContextGateway.preview(skill: .coachChat, input: input), b = ContextGateway.preview(skill: .coachChat, input: input)
    if a.request.sha256 != b.request.sha256 || a.slots != b.slots || a.goalIDs != b.goalIDs {
      let differs = zip(a.rawPrompt, b.rawPrompt).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(a.rawPrompt.count, b.rawPrompt.count)
      func near(_ p: GatewayPreview) -> String { String(p.rawPrompt.dropFirst(max(0, differs - 160)).prefix(260)) }
      out.append("Coach request changes between preview and sending: slots \(a.slots == b.slots), goals \(a.goalIDs == b.goalIDs)\n\(near(a))\n\(near(b))")
    }
    if a.rawPrompt.contains("Private thing") {
      let at = a.rawPrompt.range(of: "Private thing")!.lowerBound
      out.append("Coach request names a private goal: …" + a.rawPrompt[..<at].suffix(160) + a.rawPrompt[at...].prefix(60))
    }
    return out
  }

  /// What the app remembers between changes, against the same planner opened fresh.
  private func stale() -> [String] {
    let fresh = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("fresh.json"), buildTag: nil))
    fresh.calendarService = nil; fresh.remindersService = nil; fresh.sync.notesService = nil
    let data = store.data
    // Twice: tasks added together get creation times of their own, and this must be an exact copy.
    for _ in 0..<2 { fresh.store.mutate(undoable: false) { $0 = data } }
    fresh.events = env.events; fresh.selectedDate = env.selectedDate
    func says(_ e: AppEnvironment) -> [String: String] {
      var s: [String: String] = [:]
      for g in e.store.goals {
        let t = e.trajectory(g)
        s["pace \(g.title)"] = "\(t.progressFraction) \(t.expectedFraction) \(t.plannedHours) \(t.doneHours) \(t.totalHours) \(t.pace ?? -1) \(t.labelOverride ?? "")"
        s["short \(g.title)"] = e.recovery(g).map { "\($0.shortfall) \($0.options.count)" } ?? "-"
      }
      let lists = TaskBuckets.current(e)
      s["lists"] = [lists.inbox, lists.today, lists.upcoming, lists.overdue].map { $0.map(\.uuidString).sorted().joined(separator: ",") }.joined(separator: " | ") + " \(lists.completed) \(lists.missed.count) \(lists.upcomingDate.count)"
      for q in ["is:overdue", "is:today", "is:open", "is:unscheduled", "is:done"] { s["count \(q)"] = "\(SearchData.count(q, env: e))" }
      s["search"] = SearchData.items(e).map { "\($0)" }.joined(separator: "\n")
      s["journal"] = Journal.items(e.store).map { "\($0)" }.joined(separator: "\n")
      for d in [0, -1, -7] { s["day \(d)"] = "\(DayContext.make(AppClock.now.addingTimeInterval(Double(d) * 86_400), env: e))" }
      return s
    }
    let a = says(env), b = says(fresh)
    _ = says(env)  // some answers are kept for one planner at a time: remembered again for the next action
    return a.keys.sorted().filter { a[$0] != b[$0] }.map { k in
      let x = a[k]!, y = b[k] ?? "nothing"
      let i = zip(x, y).prefix { $0 == $1 }.count
      return "stale \(k): shows …\(x.dropFirst(max(0, i - 80)).prefix(200)), should be …\(y.dropFirst(max(0, i - 80)).prefix(200))"
    }
  }

  /// Apple Calendar after each step: moved and refused there at random, it still shows DoBear's blocks and nothing else.
  private func calendarStep(_ r: inout Dice, _ story: inout [String]) -> [String] {
    guard let apple else { return [] }
    apple.meetings = env.events
    if env.calendarService == nil { env.calendarService = apple; env.sync.start() }   // opened again
    if r.next(10) == 0 { apple.refusing = true; story.append("calendar refuses"); env.sync.reconcileMirror(); apple.refusing = false }
    env.sync.reconcileMirror()
    if r.next(6) == 0, let id = r.pick(apple.entries.keys.sorted()), let e = apple.entries[id], let b = store.blocks.first(where: { $0.id == e.marker }), b.end > Date() {
      let to = DateInterval(start: e.span.start.addingTimeInterval(1800), duration: e.span.duration)
      story.append("moved in Calendar: \(e.title.prefix(20)) to \(to.start)")
      apple.entries[id]!.span = to; apple.entries[id]!.modified = max(Date(), AppClock.now, b.updatedAt).addingTimeInterval(1)
      env.sync.pullMirrorTimes()
      if store.block(b.id)?.start != to.start { return ["the move in Calendar did not arrive"] }
    }
    for _ in 0..<3 where !env.sync.calendarDeletionReview.pending.isEmpty { env.sync.resolveCalendarDeletes(allow: true) }
    var out: [String] = []
    let live = Dictionary(store.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for (id, e) in apple.entries {
      guard let b = live[e.marker] else { out.append("left in Calendar: \(e.title.prefix(30)) \(e.span.start)"); continue }
      if b.calendarEventId != id { out.append("twice in Calendar: \(e.title.prefix(30))") }
      if b.start != e.span.start || b.end != e.span.end || b.title != e.title { out.append("Calendar shows \(e.title.prefix(30)) \(e.span.start), DoBear \(b.title.prefix(30)) \(b.start)") }
    }
    for b in store.blocks where b.end > b.start && b.calendarEventId.flatMap({ apple.entries[$0] }) == nil { out.append("not in Calendar: \(b.title.prefix(30)) \(b.start)") }
    return out
  }

  /// The same again with Apple Calendar connected.
  func testMessyWeeksWithAppleCalendar() async throws { wide = true; apple = AppleCalendar(); try await testMessyWeeks() }

  /// The same, in weeks when clocks change and at the turn of the year, with odd hours and more put away.
  func testMessyWeeksAtTheEdges() async throws { wide = true; try await testMessyWeeks() }

  func testMessyWeeks() async throws {
    let vars = ProcessInfo.processInfo.environment
    let runs = Int(vars["DOBEAR_LIFE_RUNS"] ?? "") ?? 6, first = Int(vars["DOBEAR_LIFE_FIRST"] ?? "") ?? 1
    for n in first..<(first + runs) {
      var r = Dice(state: UInt64(n) &* 0x9E37_79B9_7F4A_7C15)
      if apple != nil { apple = AppleCalendar() }
      seed(&r, n)
      var story = [String]()
      for step in 0..<40 {
        let before = store.data
        env.notice = nil
        var proposal: ChangeSet?
        let watch = store.$pendingChangeSet.sink { if let p = $0 { proposal = p } }
        let kind: Kind
        do { kind = try await act(&r, &story) } catch { XCTFail("seed \(n), step \(step): \(story.suffix(5)) threw \(error.localizedDescription)"); break }
        watch.cancel()
        if vars["DOBEAR_LIFE_TALLY"] != nil { print("TALLY \(kind) \(proposal == nil ? "nothing" : "ops") \(proposal?.ops.count ?? 0) edits \(proposal?.edits?.count ?? 0) | \(story.last ?? "") | \(env.notice ?? "-")") }
        let bad = broken(kind, before: before, proposal: proposal) + calendarStep(&r, &story)
        if !bad.isEmpty { XCTFail("seed \(n), step \(step), now \(AppClock.now): " + story.suffix(6).joined(separator: " → ") + "\n" + bad.prefix(6).joined(separator: "\n")); break }
      }
      // What was saved is what was there.
      let saved = try JSONDecoder.dobearRoundTrip(store.data)
      XCTAssertEqual(saved.tasks.count, store.data.tasks.count)
      XCTAssertEqual(saved.blocks.count, store.data.blocks.count)
    }
  }
}

private extension JSONDecoder {
  static func dobearRoundTrip(_ d: AppData) throws -> AppData { try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d)) }
}
