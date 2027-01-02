import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBearAI
@testable import DoBear

/// Canned sends still pass through the gateway, send-time rebuild, decode, repair, chat card and real Keep path.
/// The installed provider is used only in CoachAuditLive, after an explicit environment check.
struct ScriptedCoach: SealedProvider {
  let kind: AIProviderKind
  let answer: String
  var during: (@MainActor @Sendable () -> Void)? = nil
  func status() async -> ProviderStatus { ProviderStatus(available: true, detail: "") }
  func complete(_ request: SealedRequest) async throws -> String { await during?(); return answer }
}

@MainActor final class AuditWorld {
  // The screen cache keys on object address, revision and simulated minute. Avoid allocator reuse across worlds.
  private static var previousStore: DataStore?
  let env: AppEnvironment, folder: URL, monday: Date
  let label: String
  var store: DataStore { env.store }
  var chat: CoachConversation { env.coachChat }
  var cal: Calendar { env.calendar }
  var now: Date { AppClock.now }
  var sealed = "", reply = ""
  var step = 0
  var expected = Set<UUID>()
  var last: [UUID: Block] = [:]
  var live = false
  var acceptedLate = Set<UUID>()
  var lastNotice = ""
  var secret = "ONYX"
  var previousClock: Date?
  let originalPrefs = AppCalendar.preferences
  let originalStyle = TimeFormat.styleOverride
  var season: Season { store.data.seasons[0] }
  var active: [Block] {
    store.blocks.filter { $0.end > now && $0.completedAt == nil && !$0.kind.isReservation }.sorted { $0.start < $1.start }
  }
  var waiting: ChangeSet? { chat.waiting(store).first }
  func at(_ d: Int, _ h: Double = 0) -> Date {
    cal.date(byAdding: .minute, value: Int((h * 60).rounded()), to: cal.date(byAdding: .day, value: d, to: monday)!)!
  }
  func stamp(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = cal.timeZone
    return f.string(from: date)
  }
  func when(_ b: Block) -> String { "\(b.title) \(stamp(b.start).prefix(16))–\(TimeFormat.time(b.end))" }
  init(_ name: String, provider: AIProviderKind = .claudeCode) throws {
    label = name
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("coach-audit-" + UUID().uuidString)
    folder = dir
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    previousClock = AppClock.override
    monday = AppCalendar.current.date(from: DateComponents(year: 2027, month: 1, day: 11))!
    AppClock.override = monday.addingTimeInterval(8 * 3600)
    TimeFormat.styleOverride = .twentyFour
    env = AppEnvironment(store: DataStore(fileURL: dir.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.selectedDate = now
    env.screen = .coach
    let season = Season(title: "January", start: at(-7), end: at(49))
    store.mutate(undoable: false) { d in
      d.seasons = [season]
      d.settings.onboardingCompleted = true
      d.settings.ai = AISettings(enabled: true, provider: provider)
      d.settings.ai.providerChosen = true
      d.settings.planner = PlannerPreferences(workDays: [2,3,4,5,6], hours: WorkHours(startMinute: 540, endMinute: 1080))
      d.settings.planner.answerPlanning()
      d.settings.planner.avoidsMeals = false
      d.settings.planner.bufferMinutes = 0
      d.settings.planner.freezeHorizonMinutes = 0
    }
  }
  func close() {
    store.saveNow()
    do { try FileManager.default.removeItem(at: folder) } catch { XCTFail("Temporary planner cleanup failed") }
    AppClock.override = previousClock
    AppCalendar.preferences = originalPrefs
    TimeFormat.styleOverride = originalStyle
  }
  func seed(_ tasks: [TaskItem], _ blocks: [Block] = [], goals: [Goal] = [], hidden: Bool = true) {
    var privateGoal = Goal(seasonId: season.id, title: "ONYX appeal", now: at(-7))
    privateGoal.isPrivate = true
    let confidential = TaskItem(title: "ONYX hearing", goalId: privateGoal.id, estimateMinutes: 30, dueDate: at(20), now: at(-3))
    store.mutate(undoable: false) {
      $0.goals = goals + (hidden ? [privateGoal] : [])
      $0.tasks = tasks + (hidden ? [confidential] : [])
      $0.blocks = blocks
    }
    expected = Set(store.tasks.map(\.id))
    last = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) })
    note("START \(store.tasks.map { "\($0.title) \($0.estimateMinutes)m due \($0.dueDate.map(stamp) ?? "–")" }) \(blocks.map(when))")
  }
  func job(_ title: String, _ minutes: Int = 30, _ due: Date? = nil, goal: UUID? = nil) -> TaskItem {
    TaskItem(title: title, goalId: goal, estimateMinutes: minutes, dueDate: due, now: at(-5))
  }
  func block(_ t: TaskItem, _ d: Int, _ h: Double) -> Block {
    Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(d,h), end: at(d,h).addingTimeInterval(Double(t.estimateMinutes)*60), now: at(-3))
  }
  func note(_ s: String) { print("AUDIT \(label) #\(step) | \(s)") }
  func assertThat(_ verdict: Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    note((verdict ? "PASS " : "FAIL ") + what)
    XCTAssertTrue(verdict, "\(label) #\(step) \(what)", file: file, line: line)
  }
  func snapshot() -> Data {
    let e = JSONEncoder()
    e.outputFormatting = .sortedKeys
    return try! e.encode(store.data)
  }
  /// A preview, clock change or incoming event must not consume an undo step. Check the full record on every write.
  func action(_ name: String, retired: Set<UUID> = [], _ body: () -> Void) {
    let before = snapshot()
    body()
    let after = snapshot()
    if before != after {
      assertThat(store.undo() == nil && snapshot() == before, name + " one undo restores saved data")
      assertThat(store.redo() == nil && snapshot() == after, name + " one redo restores saved data")
    } else { note("PASS \(name) no write") }
    expected.subtract(retired)
    check(name)
  }
  func check(_ name: String, draft: Bool = false, incoming: Bool = false) {
    step += 1
    let p = waiting
    note("\(name) \(stamp(now)) notice=\(env.notice ?? "–")")
    if let p { note("REVIEW \(CoachProposalText.lines(p)) reasons \(p.ops.map(\.reason))") }
    note("BOOKED \(active.map(when))")
    let wrong = FiguresCheck(env).wrong
    Self.previousStore = store
    assertThat(wrong.isEmpty, "Today Calendar Tasks Goals Insights \(wrong)")
    let ids = Set(store.tasks.map(\.id))
    let missing = expected.subtracting(ids)
    assertThat(missing.isEmpty, "no lost tasks \(missing)")
    expected.formUnion(ids)
    let clean = !reply.localizedCaseInsensitiveContains(secret)
    assertThat(clean, "reply hides private records")
    let current = store.blocks
    func inspect(_ blocks: [Block], creating: [TaskItem], label: String) {
      let all = Dictionary((store.tasks + creating).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
      let open = blocks.filter { !$0.isDeleted && $0.completedAt == nil }
      let liveWork = open.filter { $0.end > now && !$0.kind.isReservation }
      var errors = [String]()
      for b in open {
        let old = last[b.id]
        let changed = old?.start != b.start || old?.end != b.end
        if changed && b.start < now { errors.append("past \(when(b))") }
        if b.end <= now { continue }
        if env.events.contains(where: { $0.occupiesTime && $0.start < b.end && $0.end > b.start }) {
          if incoming && !changed { note("EXTERNAL clash awaiting Replan \(when(b))") }
          else { errors.append("event clash \(when(b))") }
        }
        if b.kind.isReservation { continue }
        if env.isRestDay(store.settings.planner.anchorDay(containing: b.start, calendar: cal)) { errors.append("rest \(when(b))") }
        if changed && b.minutes > 240 && store.settings.planner.workStyle == .mix && b.taskId.flatMap({ all[$0]?.keepWhole }) != true { errors.append("unbroken \(b.minutes)m \(b.title)") }
        for other in open where b.id != other.id && other.start < b.end && b.start < other.end {
          if other.kind == .protected, let t = b.taskId.flatMap({ all[$0] }), other.start <= b.start, b.end <= other.end,
             ProtectedWindows.accepts(other, t, goals: store.goals, milestones: store.milestones) { continue }
          errors.append("overlap \(b.title) / \(other.title)")
        }
        guard let id = b.taskId else { continue }
        guard let t = all[id], !t.isDone else { errors.append("dead work \(b.title)"); continue }
        if let due = t.dueDate {
          let end = cal.startOfDay(for: due) == due ? cal.date(byAdding: .day, value: 1, to: due)! : due
          if !acceptedLate.contains(id) && end > now && b.end > end { errors.append("after due \(when(b)) > \(stamp(end))") }
        }
        for prev in TaskRules.blockers(t, byId: all) {
          // A missed but previously ordered booking remains evidence of the original order until Replan.
          let needed = open.filter { $0.taskId == prev.id && (!changed || $0.end > now) }
          if needed.isEmpty || needed.contains(where: { $0.end > b.start }) { errors.append("\(t.title) before \(prev.title)") }
        }
        if liveWork.contains(where: { $0.taskId != id && $0.title.lowercased() == b.title.lowercased() && $0.goalId == b.goalId }) {
          errors.append("copy \(b.title)")
        }
        if liveWork.filter({ $0.taskId == id }).reduce(0, { $0 + $1.minutes }) > t.estimateMinutes && liveWork.filter({ $0.taskId == id }).count > 1 {
          errors.append("double booking \(b.title)")
        }
      }
      assertThat(errors.isEmpty, label + " time, events, protection, rest, order, deadlines, copies, duration \(errors)")
    }
    inspect(current, creating: [], label: "saved")
    if draft, let p { inspect(p.applied(to: current), creating: (p.edits ?? []).flatMap { $0.parts ?? [] }, label: "proposed") }
    last = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    lastNotice = env.notice ?? ""
    env.notice = nil
  }
  func later(_ day: Int, _ h: Double) {
    AppClock.override = at(day,h)
    env.selectedDate = now
    check("advance")
  }
  func meeting(_ name: String, _ start: Date, _ end: Date) {
    env.events.append(ExternalEvent(id: UUID().uuidString, calendarId: "c", calendarTitle: "Work", title: name,
                                    start: start, end: end, isAllDay: false, isPrivate: false))
    check("new event \(name) \(stamp(start)) – \(stamp(end))", incoming: true)
  }
  func preview(_ words: String, scope: CoachScope? = nil) throws -> CoachInput {
    // A separate runner has no conversation grant, so this can never contact a provider.
    let runner = CoachRunner()
    runner.nextChatScope = scope
    runner.prepare(.coachChat, env: env, words: words, history: chat.history(in: store)) { _ in XCTFail("preview should not send") }
    sealed = try XCTUnwrap(runner.preview).rawPrompt
    return try XCTUnwrap(runner.pendingInput)
  }
  @discardableResult func canned(_ words: String, _ answer: String, during: (@MainActor @Sendable () -> Void)? = nil) async throws -> SkillResult {
    let input = try preview(words)
    note("YOU \(words)\nCANNED \(answer)")
    let coach = CoachService(data: { self.store.data }, providers: { [ScriptedCoach(kind: $0.provider, answer: answer, during: during)] })
    let before = snapshot()
    let result = try await coach.send(coach.preview(skill: .coachChat, input: input))
    if during == nil { assertThat(snapshot() == before, "request changes no planner records") }
    chat.items.append(.user(UUID(), words))
    reply = result.message
    note("COACH \(reply)")
    chat.deliver(reply, plan: result.changeSet, env: env)
    check("answer", draft: during == nil)
    return result
  }
  func review() {
    if let card = chat.items.compactMap({ item -> (UUID, ChangeSet)? in
      if case .plan(let id, let p) = item { return (id,p) }
      return nil
    }).first {
      env.proposeCoachPlan(card.1)
      chat.remove(card.0)
    }
    check("review")
  }
  @discardableResult func keep(_ ids: Set<UUID>? = nil, retired: Set<UUID> = [], required: Bool = true) -> Bool {
    if store.pendingChangeSet == nil { review() }
    guard let p = store.pendingChangeSet else {
      if required { assertThat(false, "expected a proposal") }
      return false
    }
    let chosen = ids ?? CoachProposalText.defaultSelection(p)
    var ok = false
    action("Keep \(chosen.count) of \(p.changeCount)", retired: retired) {
      ok = env.accept(p, only: chosen, kept: true)
      note("Keep returned \(ok), \(env.notice ?? "–")")
    }
    if required { assertThat(ok, "kept selected rows") }
    if ok {
      for op in p.ops where chosen.contains(op.id) {
        let b = op.after ?? op.before!
        let kept = store.blocks.first { $0.id == b.id }
        let explainedSkip = !lastNotice.isEmpty && (kept == nil || kept?.start == op.before?.start)
        assertThat(explainedSkip || (op.after == nil ? kept == nil : kept?.start == b.start && kept?.end == b.end), "review matches stored \(when(b))")
      }
      for e in p.edits ?? [] where chosen.contains(e.id) && e.kind == .create {
        if let t = e.parts?.first { assertThat(store.task(t.id) != nil, "kept \(t.title)") }
        if let b = e.block, !store.blocks.contains(where: { $0.id == b.id && $0.start == b.start }) {
          note("TIME DROPPED \(when(b))")
        }
      }
    }
    return ok
  }
  func tick(_ t: TaskItem) { action("tick \(t.title)") { Actions.toggle(t, store: store) } }
  func replan() { env.replan(); check("Replan", draft: true, incoming: true) }
  func week() { env.planWeek(); check("Plan week", draft: true) }
  func discard() {
    for id in chat.decisions { chat.remove(id) }
    store.propose(nil)
    check("discard")
  }
  func answer(_ msg: String, ops: [[String: Any]] = [], edits: [[String: Any]] = []) -> String {
    let data = try! JSONSerialization.data(withJSONObject: ["message": msg, "ops": ops, "edits": edits], options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }
  func op(_ ref: String, _ title: String, _ start: Date, minutes: Int = 30) -> [String: Any] {
    ["slot":ref,"item":title,"start":stamp(start),"end":stamp(start.addingTimeInterval(Double(minutes) * 60)),"reason":"First available time"]
  }
  func parts(_ t: TaskItem) -> String {
    let rows = ["Interview buyers", "Draft terms", "Practise pitch"].map { ["title":$0,"minutes":45,"note":"Check the brief"] as [String: Any] }
    return answer("I suggest three parts for \(t.title).", edits: [["op":"planWork","task":"t1","item":t.title,"parts":rows,"tag":"pitch","reason":"One step at a time"]])
  }
}
