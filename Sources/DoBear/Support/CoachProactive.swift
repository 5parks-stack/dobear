import Combine
import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI
import UserNotifications

/// The proactive coach: rule-based triggers on a timer, gentle nudges, optional notifications.
/// AI only rewrites the wording (through ContextGateway) and only when the coach is on.
@MainActor final class CoachProactive: ObservableObject {
  static let shared = CoachProactive()
  private static let settingsKey = "coach.proactive.settings"
  private static let ledgerKey = "coach.proactive.ledger"
  private static let lookedKey = "coach.proactive.lastLooked"

  @Published var settings: ProactiveSettings {
    didSet {
      save(settings, Self.settingsKey)
      reschedule()
    }
  }
  /// AI wording per nudge id.
  @Published var phrasing: [String: String] = [:]
  @Published private(set) var dismissed: Set<String>
  @Published var lastLooked: Date {
    didSet { UserDefaults.standard.set(lastLooked, forKey: Self.lookedKey) }
  }
  @Published var commandBarOpen = false
  /// A question typed into the command bar, handed to the Coach screen.
  @Published var pendingQuestion: String?
  @Published var pendingAsk: Ask?
  struct TaskUnblockRequest: Equatable {
    let taskID: UUID
    let cause: String
  }
  @Published var pendingTaskUnblock: TaskUnblockRequest?
  /// "Break down with Coach" on a task, handed to the Coach screen.
  @Published var pendingBreakdown: UUID?
  /// A capability picked in the command bar, handed to the Coach screen.
  @Published var pendingCapability: CoachCapability?
  /// A nudge to talk through, handed to the Coach screen. Its fact goes through ContextGateway
  /// (titles only when sharing allows, else `plainText`); nothing else from the card is sent.
  @Published var pendingNudge: Nudge?

  private var ledger: NudgeLedger
  private var timer: Timer?
  private var opened: AnyCancellable?
  private weak var env: AppEnvironment?
  private static let morningKey = "coach.morning.lastWorkDay"

  private init() {
    let defaults = UserDefaults.standard
    settings =
      defaults.data(forKey: Self.settingsKey).flatMap {
        try? JSONDecoder().decode(ProactiveSettings.self, from: $0)
      } ?? ProactiveSettings()
    ledger =
      defaults.data(forKey: Self.ledgerKey).flatMap {
        try? JSONDecoder().decode(NudgeLedger.self, from: $0)
      } ?? NudgeLedger()
    dismissed = ledger.dismissed
    lastLooked = defaults.object(forKey: Self.lookedKey) as? Date ?? AppClock.now.addingTimeInterval(-8 * 3600)
  }

  private func save<T: Encodable>(_ value: T, _ key: String) {
    guard Self.isApp, let data = try? JSONEncoder().encode(value) else { return }
    UserDefaults.standard.set(data, forKey: key)
  }
  static var isApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

  // MARK: Watching

  /// Safe to call repeatedly; starts the timer once.
  func attach(_ env: AppEnvironment) {
    guard self.env !== env else { return }
    self.env = env
    if Self.isApp {
      opened = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        .sink { [weak self] _ in MainActor.assumeIsolated { if let self, let env = self.env { self.morning(env) } } }
    }
    reschedule()
    tick()
  }

  private func reschedule() {
    timer?.invalidate()
    timer = nil
    guard Self.isApp else { return }
    // Every minute, so "10 min late" and "missed" fire on time; the other nudges still wait
    // `frequencyMinutes` between checks (see `tick`).
    timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
  }

  /// Check short-lived opportunities every minute.
  static let timely = NudgeLedger.individual
  private var lastFullCheck = Date.distantPast

  /// The watcher runs whenever nudges are enabled. The rules are local; AI only rewords
  /// (bug 2026-11-25: requiring `ai.enabled` silenced every nudge for owners with AI off).
  var isWatching: Bool { env != nil && settings.enabled }

  func context(_ env: AppEnvironment) -> NudgeContext {
    // Cards ask for time only for goals still running, so finished seasons' goals need no pace.
    let over = Set(env.store.data.seasons.filter { !$0.isDeleted && $0.end <= AppClock.now }.map(\.id))
    let running = env.store.goals.filter { !($0.seasonId.map(over.contains) ?? false) }
    let trajectories = Dictionary(uniqueKeysWithValues: running.map { ($0.id, env.trajectory($0)) })
    // Times waiting for Keep count as taken, so two cards never offer the same one.
    var data = env.store.data
    data.blocks = ifKept(data.blocks, env: env)
    return NudgeContext(
      data: data, events: env.calendarEvents, now: AppClock.now, calendar: env.calendar,
      goalStatuses: trajectories.mapValues(\.status), trajectories: trajectories,
      lightDay: lightDay(env))
  }

  private var light: (store: ObjectIdentifier, revision: Int, events: Int, minute: Int, day: LightDay?)?
  /// Worked out once a minute and after each change: Today asks on every redraw. Nothing while a change waits for Keep,
  /// so the card never argues with a plan being reviewed.
  func lightDay(_ env: AppEnvironment) -> LightDay? {
    guard env.store.pendingChangeSet == nil else { return nil }
    let store = ObjectIdentifier(env.store), revision = env.store.revision, minute = Int(AppClock.now.timeIntervalSinceReferenceDate / 60)
    if let l = light, l.store == store, l.revision == revision, l.events == env.eventsRevision, l.minute == minute { return l.day }
    let cached = PlannerService(preferences: env.store.settings.planner, calendar: env.calendar, now: AppClock.now) { env.input($0) }
    let day = cached.lightDay(reflections: env.store.data.reflections)
    light = (store, revision, env.eventsRevision, minute, day)
    return day
  }

  /// The cards are worked out once a minute and after each change: several places ask on every redraw.
  private struct CardsKey: Equatable {
    let revision: Int, events: Int, minute: Int, waiting: ChangeSet?
  }
  private var cards: (key: CardsKey, nudges: [Nudge])?
  private weak var cardsStore: DataStore?

  /// Nudges to show inline. Pure: safe to call from a view body.
  /// Honours Settings → Nudges with AI on or off: switched off shows none anywhere; otherwise at most `maxPerDay`.
  func nudges(_ env: AppEnvironment) -> [Nudge] {
    guard settings.enabled else { return [] }
    let key = CardsKey(revision: env.store.revision, events: env.eventsRevision,
                       minute: Int(AppClock.now.timeIntervalSinceReferenceDate / 60), waiting: env.store.pendingChangeSet)
    if cards?.key != key || cardsStore !== env.store { cards = (key, NudgeRules.evaluate(context(env))); cardsStore = env.store }
    let all = (cards?.nudges ?? []).filter { !dismissed.contains($0.id) && !isBooked($0, env: env) }
    return all
  }

  // MARK: Bookings waiting for Keep

  /// The card behind each booked block.
  private var bookedCards: [UUID: String] = [:]

  /// `blocks` as they will be once everything waiting for review is kept.
  private func ifKept(_ blocks: [Block], env: AppEnvironment) -> [Block] {
    env.store.pendingChangeSet?.applied(to: blocks) ?? blocks
  }

  /// A booked card stays away while its change waits and after Keep. Discard (or Undo) brings it back.
  private func isBooked(_ nudge: Nudge, env: AppEnvironment) -> Bool {
    let blocks = Set(bookedCards.filter { $0.value == nudge.id }.keys)
    guard !blocks.isEmpty else { return false }
    return env.store.pendingChangeSet?.ops.contains { $0.after.map { blocks.contains($0.id) } ?? false } == true
      || (nudge.blockID == nil && env.store.blocks.contains { blocks.contains($0.id) })
  }

  /// Puts one card's booking up for review, next to whatever is already waiting.
  private func book(_ change: ChangeSet?, _ nudge: Nudge?, env: AppEnvironment) {
    guard let change else {
      env.notice = "No free time this week"
      return
    }
    // A moved block is on the calendar already, so it can't show that Fill my day was kept.
    let ops = nudge?.kind == .lightDay ? change.ops.filter { $0.before == nil } : change.ops
    if let nudge { for block in ops.compactMap(\.after) { bookedCards[block.id] = nudge.id } }
    env.proposeChangeSet(change)
  }

  /// Today's goal-kind asks for the displayed season (For today only, never notified), minus today's dismissals.
  func goalAsks(_ env: AppEnvironment) -> [GoalAsk] {
    guard settings.enabled else { return [] }
    return GoalAsks.today(data: env.store.data, seasonID: env.displayedSeason?.id, now: AppClock.now,
                          calendar: env.calendar, dismissed: dismissed)
  }

  func dismiss(_ ask: GoalAsk) {
    ledger.dismissed.insert(ask.id)
    dismissed = ledger.dismissed
    save(ledger, Self.ledgerKey)
  }

  func tick() {
    guard let env else { return }
    if Self.isApp { morning(env) }
    guard isWatching else { return }
    var ledger = self.ledger
    let now = AppClock.now
    let full = now.timeIntervalSince(lastFullCheck) >= Double(max(5, settings.frequencyMinutes)) * 60 - 5
    if full { lastFullCheck = now }
    let candidates = NudgeRules.evaluate(context(env)).filter { full || Self.timely.contains($0.kind) }
    let batches = ledger.batches(candidates, preferences: env.store.settings.planner, now: now, calendar: env.calendar)
    let fresh = batches.flatMap { $0 }
    self.ledger = ledger
    save(ledger, Self.ledgerKey)
    for batch in batches { notify(batch) }
    let ai = env.store.settings.ai
    if Self.isApp, ai.enabled, let first = fresh.first(where: { ReminderCopy.permits($0.kind, mode: ai.reminderWording ?? Defaults.reminderWording) }) {
      reword(first, env: env)
    }
  }

  /// Something to ask in the chat, with what DoBear already knows about it.
  struct Ask: Equatable { let shown: String, question: String, facts: [CoachFact] }

  /// "Suggest changes with Coach" on What’s changed. It runs in the chat, which shows it being sent, can stop or retry
  /// it and keeps the reply. In the popover the reply was lost when "Check what gets sent" closed it.
  func suggestChanges(env: AppEnvironment) {
    pendingAsk = Ask(
      shown: "Suggest changes for today",
      question: "Suggest what to change today, given what has changed and what I missed. Propose the moves using the offered slots. If nothing needs to change, say so.",
      facts: catchUp(env).facts(data: env.store.data, now: AppClock.now) + nudges(env).map(\.fact))
    env.screen = .coach
  }

  /// "Chat with coach" on a nudge card: opens the Coach screen with the nudge's evidence as context.
  func chat(about nudge: Nudge, env: AppEnvironment) {
    pendingNudge = nudge
    env.screen = .coach
  }

  func dismiss(_ nudge: Nudge) { dismiss(id: nudge.id) }

  /// A nudge or a planner step on the Coach page, by its id.
  func dismiss(id: String) {
    ledger.dismissed.insert(id)
    dismissed = ledger.dismissed
    save(ledger, Self.ledgerKey)
  }

  /// The work hours a briefing at `now` is about: DoBear can be opened from 5 hours before work starts (4 AM for a 9 AM
  /// start) until 4 hours after. Nil outside that and on days off.
  static func briefingWindow(at now: Date, planner: PlannerPreferences, calendar cal: Calendar) -> DateInterval? {
    let today = cal.startOfDay(for: now)
    return [-1, 0, 1].compactMap { cal.date(byAdding: .day, value: $0, to: today) }.filter { planner.isWorking($0, calendar: cal) }
      .map { planner.hours(on: $0, calendar: cal).window(on: $0, calendar: cal) }
      .first { now >= $0.start.addingTimeInterval(-5 * 3600) && now < $0.start.addingTimeInterval(4 * 3600) }
  }

  /// Once a work day, the first time DoBear is in front that morning.
  private func morning(_ env: AppEnvironment) {
    let settings = env.store.settings
    let request = env.automatedCoachRequest
    let now = AppClock.now, cal = env.calendar
    guard NSApp.isActive, !env.showOnboarding, settings.ai.enabled, settings.ai.morningBriefing == true, !request.busy, request.preview == nil,
          let window = Self.briefingWindow(at: now, planner: settings.planner, calendar: cal),
          UserDefaults.standard.object(forKey: Self.morningKey) as? Date != window.start else { return }
    UserDefaults.standard.set(window.start, forKey: Self.morningKey)
    request.prepare(.coachChat, env: env, words: "What are today’s priorities and commitments? Give a short morning briefing.",
                    interval: window, automatic: .morning) { [weak env] result in
      env?.coachChat.appendLocal([.coach(UUID(), result.message)])
      env?.notice = "Today’s summary is ready"
    }
  }

  private func reword(_ nudge: Nudge, env: AppEnvironment) {
    let request = env.automatedCoachRequest
    guard !request.busy, request.preview == nil, phrasing[nudge.id] == nil else { return }
    request.prepare(.nudge, env: env, automatic: .reminders, facts: [nudge.fact]) { [weak self] result in
      self?.phrasing[nudge.id] = ReminderCopy.verified(result.message, for: nudge)
    }
  }

  // MARK: Notifications

  private func notify(_ batch: [Nudge]) {
    guard Self.isApp, settings.notifications, let nudge = batch.first else { return }
    guard DailyDeliveries.reserve("coach." + nudge.id, at: AppClock.now) else { return }
    let content = UNMutableNotificationContent()
    let words = NudgeDigest.text(batch)
    content.title = words.title
    content.body = words.body
    content.threadIdentifier = "coach"
    if batch.count == 1, let block = nudge.blockID, let category = BlockNotifications.answers[nudge.kind] {
      content.categoryIdentifier = category
      content.userInfo = ["nudge": nudge.id, "block": block.uuidString]
    }
    content.sound = .default
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: "coach." + nudge.id, content: content, trigger: nil))
  }

  // MARK: Actions (every schedule change is a reviewable ChangeSet)

  func perform(_ action: NudgeAction, _ nudge: Nudge?, env: AppEnvironment) {
    switch action {
    case .replan:
      env.selectedDate = AppClock.now
      env.replan()
    case .openSync:
      // On the week's last work day the evening review is the weekly one.
      env.sheet = env.weeklyReviewDue ? .weekly : .daily
    case .startFocus:
      let task = nudge?.taskID.flatMap { env.store.task($0) }
      let block =
        nudge?.blockID.flatMap { id in env.store.blocks.first { $0.id == id } }
        ?? Block(
          title: task?.title ?? "Focus", taskId: task?.id, goalId: task?.goalId ?? nudge?.goalID,
          start: AppClock.now, end: AppClock.now.addingTimeInterval(25 * 60))
      env.startFocus(block: block)
    case .underway: break  // answered: the card goes, and "Block ended" asks once the time is up
    case .markDone:
      if let block = nudge?.blockID.flatMap({ id in env.store.blocks.first { $0.id == id } }) {
        Actions.setDone(true, block: block, env: env)
      } else if let task = nudge?.taskID.flatMap({ env.store.task($0) }), !task.isDone {
        Actions.setDone(true, task: task, store: env.store)
      }
    case .protectSlot:
      return book(protectChange(nudge, env: env), nudge, env: env)
    case .bookSlot:
      return book(bookChange(nudge, env: env), nudge, env: env)
    case .fillDay:
      // Worked out again with the live calendar, in case a meeting arrived since the card was drawn.
      guard let light = env.planner.lightDay(reflections: env.store.data.reflections) else {
        let input = env.liveInput(env.currentWorkDay)
        let day = input.preferences.anchorDay(containing: input.now, calendar: input.calendar)
        let load = DayLoad(day: day, now: input.now, preferences: input.preferences, blocks: input.blocks, events: input.events, calendar: input.calendar)
        env.notice = load.free < LightDay.leastFree ? "No longer enough spare time" : "Nothing left to add today"
        return
      }
      env.selectedDate = AppClock.now
      return book(light.plan, nudge, env: env)
    case .openHabit:
      if let id = nudge?.habitID { env.openHabit(id) }
    case .unstick:
      if let id = nudge?.taskID { StuckRequest.shared.open(id, env: env) }
    }
    if let nudge { dismiss(nudge) }
  }

  /// "Book time": the nudge's one block (or, for an overdue task, a new block) in the slot its detail quoted, when that
  /// is still free; else the task's first candidate this week. One undoable change; nothing else moves.
  func bookChange(_ nudge: Nudge?, env: AppEnvironment) -> ChangeSet? {
    guard let nudge else { return nil }
    let now = AppClock.now
    let store = env.store
    let task = nudge.taskID.flatMap { store.task($0) }.flatMap { $0.isDone ? nil : $0 }
    let block = nudge.blockID.flatMap { id in store.blocks.first { $0.id == id && $0.completedAt == nil } }
    guard task != nil || block != nil else { return nil }
    if let task, TaskRules.hasHappened(task, now: now, calendar: env.calendar, leavePastEventsAlone: store.settings.planner.leavePastEventsAlone) { return nil }
    var need = Double(max(15, task.map { BlockLength.required(for: $0) } ?? block?.minutes ?? 30)) * 60
    let range = DateInterval(start: now, end: env.calendar.date(byAdding: .day, value: 7, to: now)!)
    var chosen: DateInterval?
    var reason = "The time shown on the card."
    // The quoted slot only if the whole task fits there (one gap for the whole task, like every other path).
    var input = env.input(range), live = env.liveInput(range)
    if nudge.kind == .missedBlock, let block { need = live.timeLeft(in: block, task: task) ?? block.duration }
    input.blocks = ifKept(input.blocks, env: env)
    live.blocks = ifKept(live.blocks, env: env)
    if let quoted = nudge.slot,
      (task.map { FreeTime.intervals(for: $0, input: input) } ?? FreeTime.intervals(input: input)).contains(where: {
        $0.start <= quoted.start && $0.end >= quoted.start.addingTimeInterval(need)
      })
    {
      chosen = DateInterval(start: quoted.start, duration: need)
    } else if let task, let candidate = FindTime.candidates(for: task, input: live, limit: 1).first,
      let first = candidate.chunks.first
    {
      chosen = first
      reason = nudge.slot == nil ? "First free time." : "That time has gone. This is the next one."
    }
    guard let slot = chosen else { return nil }
    if let block {
      var moved = block
      moved.start = slot.start
      moved.end = slot.end
      var op = ChangeOp(kind: .move, before: block, after: moved, reason: reason)
      (op.suggested, op.resizeAllowed) = (true, true)
      return ChangeSet(source: .user, title: "Book " + block.title, summary: reason, ops: [op])
    }
    guard let task else { return nil }
    // Keep the start on the card. A long overdue task can still follow Mixed
    // when the ordinary planner can fit the rest on other days.
    if live.preferences.workStyle == .mix, need > Double(Defaults.longTaskMinutes * 60),
       task.keepWhole != true, task.splitChoice == nil {
      live.interval.start = slot.start
      let planner = PlannerService(preferences: live.preferences, calendar: live.calendar, now: now) { _ in live }
      var parts = planner.plan(.range(live.interval), .fill, taskIDs: [task.id]).changeSet.ops
      if parts.count > 1, parts.first?.after?.start == slot.start,
         parts.allSatisfy({ $0.partOf == task.id && $0.kind == .add }),
         parts.compactMap(\.after).reduce(0, { $0 + $1.duration }) == need {
        if parts.count == 2 { for i in parts.indices { parts[i].linkedSplit = task.id } }
        return ChangeSet(source: .rule, title: "Book " + task.title, summary: "Split over \(parts.count) days.", ops: parts)
      }
    }
    var added = Block(title: task.title, taskId: task.id, goalId: task.goalId, start: slot.start, end: slot.end)
    if let part = TaskParts.remaining(task) { TaskParts.link(&added, to: part, of: task) }
    var op = ChangeOp(kind: .add, before: nil, after: added, reason: reason)
    op.suggested = true
    return ChangeSet(source: .user, title: "Book " + task.title, summary: reason, ops: [op])
  }

  /// A protected block proposal: 15 minutes before a meeting, or the first free hour this week.
  func protectChange(_ nudge: Nudge?, env: AppEnvironment) -> ChangeSet? {
    let now = AppClock.now
    let cal = env.calendar
    let task = nudge?.taskID.flatMap { env.store.task($0) }
    let goal = env.store.goal(nudge?.goalID ?? task?.goalId)
    // Owner rule: a task's protected slot spans its full remaining length (never squeezed); 60 min without a task.
    var minutes = max(30, task.map { BlockLength.required(for: $0) } ?? 60)
    var title = task.map { "Protected · \($0.title)" } ?? goal.map { "Protected · \($0.title)" } ?? "Protected time"
    if nudge?.kind == .repeatedReschedules, let task, task.keepWhole != true, task.splitChoice != .whole, minutes >= 50 {
      minutes = Defaults.minPartMinutes
      title = "First step · " + task.title
    }
    var window = DateInterval(start: now, end: cal.date(byAdding: .day, value: 7, to: now)!)
    if nudge?.kind == .meetingWithoutPrep, let event = env.calendarEvents.first(where: { "prep.\($0.id)" == nudge?.id }) {
      minutes = 15
      title = "Prep · \(event.isPrivate ? "meeting" : event.title)"
      window = DateInterval(start: max(now, event.start.addingTimeInterval(-7200)), end: event.start)
    }
    var input = env.input(window)
    input.blocks = ifKept(input.blocks, env: env)
    let free = FreeTime.intervals(input: input)
    let need = Double(minutes) * 60
    let start: Date
    // Book the exact time the card quoted, if it's still free, so two cards never take the same slot.
    if let quoted = nudge?.slot, nudge?.kind != .meetingWithoutPrep,
      free.contains(where: { $0.start <= quoted.start && $0.end >= quoted.start.addingTimeInterval(need) })
    {
      start = quoted.start
    } else {
      guard
        let slot = (nudge?.kind == .meetingWithoutPrep ? free.reversed() : free).first(where: {
          $0.duration >= need
        })
      else { return nil }
      start = nudge?.kind == .meetingWithoutPrep ? slot.end.addingTimeInterval(-need) : slot.start
    }
    var block = Block(
      title: title, goalId: task?.goalId ?? goal?.id, kind: .protected, start: start,
      end: start.addingTimeInterval(need))
    block.protectedTaskId = task?.id
    block.protectedGoalId = task == nil ? goal?.id : nil
    let reason: String
    switch nudge?.kind {
    case .meetingWithoutPrep: reason = "15 min before it starts."
    case .goalBehind: reason = "First free \(minutes == 60 ? "hour" : TimeFormat.duration(minutes: minutes)) for this goal."
    case .repeatedReschedules:
      let moves = env.store.blocks.filter { $0.taskId == task?.id }.compactMap(\.moveCount).max() ?? 0
      reason = (moves >= 3 ? "Moved \(moves) times. " : "") + "This is the first free time."
    default: reason = "First free time."
    }
    return ChangeSet(
      source: .rule, title: "Protect time", summary: reason,
      ops: [ChangeOp(kind: .add, before: nil, after: block, reason: reason)])
  }

  // MARK: What’s changed

  func catchUp(_ env: AppEnvironment) -> CatchUpSummary {
    CatchUpSummary.since(lastLooked, data: env.store.data, now: AppClock.now)
  }
}

/// Multi-step things the coach can draft. Results are always reviewable ChangeSets or drafts.
enum CoachCapability: String, CaseIterable, Identifiable {
  case catchUp, planWeek, replanDay, breakDownGoal, tasksFromNote, weeklyReview, suggestFocus
  /// Missed-work presets (owner, 2026-11-30).
  case missedToday, moveMissed, recoverWeek
  var id: Self { self }
  var title: String {
    switch self {
    case .catchUp: "What’s changed"
    case .planWeek: "Plan week with Coach"
    case .replanDay: "Replan today"
    case .breakDownGoal: "Break down a goal with Coach"
    case .tasksFromNote: "Tasks from a note with Coach"
    case .weeklyReview: "Draft weekly review with Coach"
    case .suggestFocus: "Find focus time with Coach"
    case .missedToday: "Ask Coach what I missed today"
    case .moveMissed: "Reschedule missed work with Coach"
    case .recoverWeek: "Replan rest of week with Coach"
    }
  }
  /// The owner's side of the chat, where naming Coach would read oddly.
  var asked: String {
    self == .missedToday ? "What did I miss today?" : title.replacingOccurrences(of: " with Coach", with: "")
  }
  /// nil when the title says it better than any symbol would.
  var symbol: String? {
    switch self {
    case .catchUp, .missedToday: nil
    case .planWeek: "calendar"
    case .replanDay: "arrow.triangle.2.circlepath"
    case .breakDownGoal: "target"
    case .tasksFromNote: "doc.on.clipboard"
    case .weeklyReview: "calendar"
    case .suggestFocus: "timer"
    case .moveMissed, .recoverWeek: "arrow.triangle.2.circlepath"
    }
  }
  var skill: CoachSkill {
    switch self {
    case .catchUp: .catchUp
    case .planWeek: .planWeek
    case .replanDay: .replanDay
    case .breakDownGoal: .breakDownGoal
    case .tasksFromNote: .brainDump
    case .weeklyReview: .weeklyReviewSummary
    case .suggestFocus: .suggestFocus
    case .missedToday, .recoverWeek: .coachChat
    case .moveMissed: .catchUp
    }
  }
}
