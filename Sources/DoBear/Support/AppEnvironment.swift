import Combine
import DoBearAI
import DoBearCore
import DoBearFocus
import DoBearIntegrations
import DoBearPlanner
import SwiftUI

enum CalendarPeriod: String, CaseIterable {
  /// Round 7c: Today is a mode of the calendar (the old Today screen), and the default on launch.
  case today = "Today"
  case day = "Day"
  case three = "3 Days"
  case week = "Week"
  case month = "Month"
}
enum AppSheet: String, Identifiable {
  case focus, daily, weekly, manifesto, recap, capture, journalNote, missed
  var id: Self { self }
}

@MainActor final class AppEnvironment: ObservableObject {
  static let shared: AppEnvironment = {
    if let id = Bundle.main.bundleIdentifier { ProductMigration.preferences(.standard, domain: id) }
    return AppEnvironment()
  }()
  let store: DataStore
  let coach: CoachService
  private convenience init() {
    if DemoWorkspace.enabled {
      self.init(store: DemoWorkspace.open())
      calendarService = nil
      remindersService = nil
      sync.notesService = nil
    } else {
      self.init(store: DataStore())
    }
  }
  private var applyingProposal = false

  init(store: DataStore, engine: FocusEngine? = nil) {
    self.engine = engine ?? FocusEngine()
    self.store = store
    calendarService = EventKitCalendarService(savedCalendarId: store.settings.doBearCalendarId)
    coach = CoachService(data: { store.data })
    coach.logSink = { entry in store.mutate(undoable: false) { $0.aiLog.append(entry) } }
    store.retime = { [weak self] in self?.retimed($0, in: $1) }
    // Feedback comes from what changed, not from each button: any path that completes something chimes alike.
    store.userChanges.sink { [weak self] change in
      guard let self, !self.applyingProposal else { return }
      Feedback.react(to: change.before, change.after, store: self.store)
    }.store(in: &observers)
    // "Today" everywhere follows this store's After-midnight and work-hours settings.
    store.$data.map(\.settings.planner).removeDuplicates().sink { AppCalendar.preferences = $0 }.store(in: &observers)
  }
  /// The coach chat for this app session (memory only).
  let coachChat = CoachConversation()
  enum Screen: String, CaseIterable, Identifiable {
    case today, week, goals, tasks, habits, notes, journal, insights, coach
    var id: Self { self }
    var title: String { rawValue.capitalized }
  }
  /// `.today` is kept for old deep links only: it maps to Calendar › Today.
  @Published var screen: Screen = .week {
    didSet {
      if screen == .today {
        if !calendar.isDate(selectedDate, inSameDayAs: AppClock.now) { selectedDate = AppClock.now }
        period = .today
        screen = .week
      }
    }
  }
  @Published var period: CalendarPeriod = .today
  @Published var selectedDate = AppClock.now
  /// The day on screen. Today shows today whatever date Calendar was left on, and when it stays open overnight.
  var shownDay: Date { screen == .week && period != .today ? selectedDate : AppClock.now }
  /// Calendar zoom (points per hour); pinch, ⌘-scroll and ⌘+/⌘- change it, and it is remembered.
  @Published var hourHeight: CGFloat = AppEnvironment.savedHourHeight {
    didSet { if hourHeight != oldValue { UserDefaults.standard.set(Double(hourHeight), forKey: Self.hourHeightKey) } }
  }
  static let hourHeightKey = "calendar.hourHeight"
  static func clampHourHeight(_ h: CGFloat) -> CGFloat { min(128, max(32, h)) }
  private static var savedHourHeight: CGFloat {
    let v = UserDefaults.standard.double(forKey: hourHeightKey)
    return v > 0 ? clampHourHeight(CGFloat(v)) : 64
  }
  @Published var showOnboarding = false { didSet { setupWaiting = !showOnboarding && SetupDraft.exists(store) } }
  /// Setup was left part-way: the sidebar and Settings offer to carry on.
  @Published private(set) var setupWaiting = false
  /// Which setup to run next time setup opens (nil = decide from the data: no goals means first time).
  var pendingSetupMode: SetupMode?
  @Published var sheet: AppSheet?
  @Published var focusBlock: Block?
  /// The session "Start next" just began, while Undo is offered.
  @Published private(set) var startedNext: UUID?
  @Published var checkingCoach: AIProviderKind?
  @Published var coachSetupError: String?
  @Published var coachSetupDismissed = false
  @Published var selectedSeasonID: UUID?
  var displayedSeason: Season? {
    store.data.seasons.first { !$0.isDeleted && $0.id == selectedSeasonID } ?? store.currentSeason
  }
  @Published var selectedGoal: UUID?
  /// Set by links elsewhere (Today's habit rows): the Habits tab opens this habit, then clears it.
  @Published var focusHabit: UUID?
  /// Cross-page links: one place, same animation everywhere.
  func go(_ screen: Screen) { withAnimation(DS.animation(Theme.Motion.spring)) { self.screen = screen } }
  func openGoal(_ id: UUID) { selectedGoal = id; go(.goals) }
  func openHabit(_ id: UUID) { focusHabit = id; go(.habits) }
  @Published var allDayQuestion: ExternalEvent?
  private var busyEvents: [ExternalEvent]?
  func nextAllDayQuestion() {
    let prefs = store.settings.planner
    allDayQuestion = busyEvents?.filter { e in
      e.busyAllDay == true && e.occupiesTime && e.end > AppClock.now && prefs.workFreeOccurrences?[e.id] == nil
        && store.settings.isCalendarVisible(e.calendarId) && !UserDefaults.standard.bool(forKey: "hideAllCalendars")
    }.sorted { $0.start < $1.start }.first
  }
  @Published var events: [ExternalEvent] = [] { didSet { eventsRevision &+= 1 } }
  /// Bumped on every `events` assignment; a cheap cache key for derived event data.
  private(set) var eventsRevision = 0
  @Published var calendars: [CalendarInfo] = []
  @Published var lists: [CalendarInfo] = []
  @Published var notice: String?
  /// A message with nothing to act on. It leaves by itself; `notice` stays until it is dismissed.
  func briefly(_ text: String) {
    notice = text
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in if self?.notice == text { self?.notice = nil } }
  }
  var calendarService: CalendarService?
  var remindersService: RemindersService? = EventKitRemindersService()
  lazy var sync = SyncCenter(env: self)
  let followUps = FollowUps()
  var plannerInput: PlanningInput {
    input(calendar.dateInterval(of: .weekOfYear, for: selectedDate)!)
  }
  var calendarEvents: [ExternalEvent] { events }

  func busyForCoach(_ interval: DateInterval) -> [ExternalEvent] {
    let hidden = UserDefaults.standard.bool(forKey: "hideAllCalendars")
    return liveInput(interval).events.map { event in
      guard hidden || !store.settings.isCalendarVisible(event.calendarId) else { return event }
      var busy = event
      busy.title = "Busy"
      busy.calendarTitle = ""
      busy.isPrivate = true
      return busy
    }
  }
  func proposeChangeSet(_ changes: ChangeSet, whole: Bool = false) { store.propose(changes, whole: whole) }
  /// The next free time for a waiting change whose slot a newer plan took: later that day or week first, then any time.
  private func retimed(_ op: ChangeOp, in all: ChangeSet) -> ChangeOp? {
    guard var block = op.after else { return nil }
    let now = AppClock.now, length = block.end.timeIntervalSince(block.start)
    var input = liveInput(DateInterval(start: now, end: max(now, block.end).addingTimeInterval(7 * 86400)))
    input.blocks = all.applied(to: input.blocks).filter { $0.id != block.id }
    let free = FreeTime.intervals(for: block, input: input).filter { $0.duration >= length }
    let wanted = block.start
    guard let slot = free.first(where: { $0.end >= max($0.start, wanted).addingTimeInterval(length) }) ?? free.first else { return nil }
    block.start = slot.end >= max(slot.start, wanted).addingTimeInterval(length) ? max(slot.start, wanted) : slot.start
    block.end = block.start.addingTimeInterval(length)
    var moved = op
    moved.after = block
    moved.reason = "Its first time went to a newer change."
    return moved
  }
  func applyChangeSet(_ changes: ChangeSet, opIds: Set<UUID>? = nil) {
    accept(changes, only: opIds)
  }
  func recapStats() -> Recap? {
    displayedSeason.map {
      Analytics.recap(season: $0, sessions: store.sessions, goals: store.goals, blocks: store.blocks, tasks: store.tasks,
                      calendar: calendar)
    }
  }
  func trajectories() -> [UUID: Trajectory] {
    Dictionary(store.goals.map { ($0.id, trajectory($0)) }, uniquingKeysWith: { a, _ in a })
  }
  let engine: FocusEngine
  var erasedFocusID: UUID?
  lazy var panels = FocusPanels(env: self)
  let notifications = BlockNotifications()
  var hotKeys: GlobalHotKeys?
  var observers = Set<AnyCancellable>()
  var autoUndo: ChangeSet?
  var revertedMoves: [UUID: Date] = [:]
  @Published var autoToast: String?
  var mainAction: (() -> Void)?
  @Published private(set) var syncing = false
  private var syncRemindersAgain = false
  /// The app calendar (week start from Settings); the same one every rule and screen uses.
  var calendar: Calendar { AppCalendar.current }
  func start() {
    guard hotKeys == nil else { return }
    wireServices()
    if DemoWorkspace.enabled { return }
    var snapshot = store.data
    if FocusEngine.holdInterrupted(&snapshot, live: engine.session?.id, now: AppClock.now) > 0 {
      store.mutate(undoable: false) { d in
        d.sessions = snapshot.sessions
        d.interruptedSessions = snapshot.interruptedSessions
      }
      reviewingInterrupted = true
    }
    showOnboarding = !store.settings.onboardingCompleted
    calendarService?.onChange { [weak self] in
      Task { @MainActor in
        self?.refreshEvents()
        self?.sync.calendarChanged()
      }
    }
    sync.start()
    GoalHistoryRecorder.shared.attach(self)
    if remindersService?.remindersAccess() == .granted { lists = remindersService?.lists() ?? [] }
    refreshEvents()
    OpenAtStart.shared.attach(self)
    followUps.attach(self)
    #if FIGURES
    FiguresLog.shared.attach(self, folder: store.fileURL.deletingLastPathComponent())
    #endif
    syncProtectedTime()
    // First, so everything after works with days in the new time zone.
    NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.store.followTimeZone()
        self?.selectedDate = AppClock.now
        self?.syncProtectedTime()
        // Whole-day events start at midnight here now. The window that also asks for this may be closed.
        self?.refreshEvents()
        self?.notifications.clockChanged()
      }.store(in: &observers)
    NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.notifications.clockChanged() }.store(in: &observers)
    // Repeating protected time rolls forward: top up the weeks ahead each new day and after sleep.
    for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange] {
      NotificationCenter.default.publisher(for: name).receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.syncProtectedTime(); self?.refreshEvents() }.store(in: &observers)
    }
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.syncProtectedTime(); self.map { HoldActions.remindIfDue(env: $0) } }.store(in: &observers)
    // Holds nobody has answered get one "still holding?" reminder.
    HoldActions.remindIfDue(env: self)
    Timer.publish(every: 15 * 60, on: .main, in: .common).autoconnect()
      .sink { [weak self] _ in self.map { HoldActions.remindIfDue(env: $0) } }.store(in: &observers)
  }
  /// Each new day and after sleep: waiting bookings get times still to come, and repeating protected windows are
  /// filled in for the weeks ahead (see `ProtectedWindows.sync`).
  func syncProtectedTime() {
    store.refreshPending()
    var copy = store.data
    guard ProtectedWindows.sync(&copy, now: AppClock.now, calendar: calendar) else { return }
    store.mutate(undoable: false) { ProtectedWindows.sync(&$0, now: AppClock.now, calendar: self.calendar) }
    mirror([])
  }
  func navigate(_ direction: Int) {
    let step = period == .three ? 3 : period == .week ? 7 : 1  // .today steps like .day
    selectedDate =
      calendar.date(
        byAdding: period == .month ? .month : .day, value: direction * step, to: selectedDate)
      ?? selectedDate
  }
  /// Every "Start focus". In DoBear's own window it is a sheet. From another app (the menu bar, a reminder, a block that
  /// starts by itself) it floats above that app instead, and DoBear's window stays where it is.
  func startFocus(block: Block?, cue: FocusStartCue = .person) {
    guard engine.session == nil else {
      panels.widget()
      return
    }
    let app = NSApplication.shared
    let main = app.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }
    let place = FocusStartPlace.pick(
      cue, active: app.isActive, justArrived: engine.blocker.apps.justArrived,
      mainWindowShowing: main.map { $0.isVisible && !$0.isMiniaturized && $0.isOnActiveSpace } ?? false)
    if cue == .automatic {
      // Another start is already being filled in.
      if panels.starting || place == .sheet && sheet == .focus { return }
      // Nobody asked for this one, so it comes after a card that is waiting for an answer.
      if place == .floating, panels.waiting {
        panels.later = { [weak self] in
          guard let self, engine.session == nil, let id = block?.id, let block = store.blocks.first(where: { $0.id == id }),
            !block.isDeleted, block.completedAt == nil, block.end > AppClock.now else { return }
          startFocus(block: block, cue: .automatic)
        }
        return
      }
    }
    focusBlock = block
    if place == .floating {
      // The blocked app is hidden already, so its shield can go.
      panels.close("shield")
      if sheet == .focus { sheet = nil }
      FocusLaunchSource.forget()
      panels.start(typing: cue != .automatic)
      return
    }
    panels.close("start")
    // Remember where the block is on screen (calendar tile, or the Today row) so the widget grows out of it.
    if let block, !FocusLaunchSource.has(blockId: block.id), let r = RowFrames.shared.screenRect("blk-\(block.id)") ?? RowFrames.shared.screenRect("up-\(block.id)") {
      FocusLaunchSource.record(r, blockId: block.id, taskId: block.taskId)
    }
    sheet = .focus
  }
  /// Starts a block's focus session with no sheet, on its task's saved settings or the defaults. nil when a session
  /// is already running.
  @discardableResult
  func startSession(for block: Block) -> FocusSession? {
    guard engine.session == nil else { return nil }
    let prefs = store.settings.focus
    let session = BlockSession.make(
      block, task: store.task(block.taskId), preferences: prefs, now: AppClock.now,
      lastPresetID: UserDefaults.standard.string(forKey: "focus.lastPresetId").flatMap(UUID.init(uuidString:)),
      ownBundleID: Bundle.main.bundleIdentifier, sitesEnabled: !DemoWorkspace.enabled)
    FocusCompletionWatcher.install(self)
    engine.start(session, preferences: prefs)
    guard engine.session?.id == session.id else { return nil }
    panels.close("start")
    if prefs.showFloatingWidget { panels.widget() }
    return session
  }

  /// Every "Start next": the click is the confirmation, so the timer runs at once, with Undo for a few seconds.
  func startNext(_ block: Block) {
    guard engine.session == nil else { return startFocus(block: block) }
    startedNext = nil
    // Set before the widget opens, so its first frame already offers Undo.
    let watch = engine.$session.compactMap { $0?.id }.first().sink { [weak self] in self?.startedNext = $0 }
    defer { watch.cancel() }
    guard let session = startSession(for: block) else { return }
    if sheet == .focus { sheet = nil }
    OpenAtStart.shared.fire(block, env: self, startFocus: false)
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      if self?.startedNext == session.id { self?.startedNext = nil }
    }
  }
  /// Ends the session "Start next" began; a cancelled session credits no time.
  func undoStartedNext() {
    guard let id = startedNext else { return }
    startedNext = nil
    if engine.session?.id == id { engine.cancel() }
  }
  func cancelStartedNext() { startedNext = nil }
  /// What macOS will do, so the switch never says on when DoBear isn't in Login Items.
  var opensAtLogin: Bool { LoginItem.status == .enabled }
  func setLogin(_ enabled: Bool) {
    if LoginItem.setEnabled(enabled) {
      store.updateSettings { $0.openAtLogin = enabled }
      if enabled && !opensAtLogin { notice = "Allow DoBear in System Settings › General › Login Items" }
    } else {
      notice = "Couldn’t update the login item"
    }
    objectWillChange.send()
  }
  /// Derived-data memo, cleared whenever the store revision, events, clock minute or week start changes.
  /// Sidebar, Goals, Insights and the inspector each asked for trajectories/capacity on every render.
  private struct MemoKey: Equatable { let revision: Int, events: Int, day: Date, firstWeekday: Int }
  private var memoKey: MemoKey?
  private var trajectoryMemo: [UUID: Trajectory] = [:]
  private var recoveryMemo: [UUID: (GoalRecovery.Shortfall, [GoalRecovery.Proposal])?] = [:]
  /// What a goal is short of this week, and the ways to close it. Asked for on every draw, worked out once per change.
  func recovery(_ goal: Goal) -> (shortfall: GoalRecovery.Shortfall, options: [GoalRecovery.Proposal])? {
    checkMemo()
    if let known = recoveryMemo[goal.id] { return known }
    let context = recoveryContext(goal)
    let found = GoalRecovery.shortfall(context).map { ($0, GoalRecovery.options(context)) }
    recoveryMemo[goal.id] = .some(found)
    return found
  }
  private func checkMemo() {
    let cal = calendar
    let key = MemoKey(revision: store.revision, events: eventsRevision, day: Date(timeIntervalSinceReferenceDate: (AppClock.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60), firstWeekday: cal.firstWeekday)
    if key != memoKey { memoKey = key; trajectoryMemo = [:]; recoveryMemo = [:] }
  }
  private var lastBand: [UUID: (Date, GoalStatus)] = [:]
  func trajectory(_ goal: Goal) -> Trajectory {
    checkMemo()
    if let t = trajectoryMemo[goal.id] { return t }
    var t = Perf.measure("Analytics.trajectory") { computeTrajectory(goal) }
    let today = calendar.startOfDay(for: AppClock.now)
    if let (date, previous) = lastBand[goal.id], date == today,
       goal.goalKind == .standard || goal.goalKind == .outcome ||
       (goal.goalKind == .project && store.milestones.contains { $0.goalId == goal.id && $0.dueDate != nil }) {
      t.stabilise(after: previous)
    }
    lastBand[goal.id] = (today, t.status)
    trajectoryMemo[goal.id] = t
    return t
  }
  private func computeTrajectory(_ goal: Goal) -> Trajectory {
    let today = AppClock.now
    let season =
      store.data.seasons.first { $0.id == goal.seasonId }
      ?? Season(
        title: "", start: today, end: calendar.date(byAdding: .weekOfYear, value: 12, to: today)!)
    return Analytics.trajectory(
      goal: goal, season: season, milestones: store.milestones, blocks: store.blocks,
      week: calendar.dateInterval(of: .weekOfYear, for: today)!, today: today, calendar: calendar,
      sessions: store.sessions, tasks: store.tasks, restDays: store.settings.planner.restDays ?? [],
      log: store.data.goalLogList, habits: store.habits)
  }
  /// Guards against an older off-main fetch landing after a newer one.
  private var eventsGeneration = 0
  func clearCalendarData() {
    eventsGeneration &+= 1
    busyEvents = nil
    if !events.isEmpty { events = [] }
    if !calendars.isEmpty { calendars = [] }
    if allDayQuestion != nil { allDayQuestion = nil }
  }

  func refreshEvents() {
    guard let service = calendarService, service.calendarAccess() == .granted else {
      clearCalendarData()
      return
    }
    calendars = service.calendars()
    if !store.settings.visibleCalendarIds.isEmpty, !calendars.isEmpty {
      let known = calendars.map(\.id).filter { $0 != store.settings.doBearCalendarId }
      store.updateSettings { $0.migrateCalendarVisibility(knownCalendarIds: known) }
    }
    let hideAll = UserDefaults.standard.bool(forKey: "hideAllCalendars")
    let month = calendar.dateInterval(of: .month, for: selectedDate)!
    // The whole month grid (leading/trailing weeks included), with at least a week of margin either side.
    let gridStart = calendar.dateInterval(of: .weekOfYear, for: month.start)!.start
    let gridEnd = calendar.dateInterval(of: .weekOfYear, for: month.end.addingTimeInterval(-1))!.end
    let range = DateInterval(
      start: min(gridStart, calendar.date(byAdding: .day, value: -7, to: month.start)!),
      end: max(gridEnd, calendar.date(byAdding: .day, value: 7, to: month.end)!))
    let privateIds = store.settings.ai.privateCalendarIds
    let mirrorIds = store.data.blocks.mirrorEventIds
    // Today and the two weeks ahead are always loaded, whatever month is on show: Upcoming, free time and nudges read them.
    let near = DateInterval(start: min(todayWorkDay, calendar.startOfDay(for: AppClock.now)),
                            end: calendar.date(byAdding: .day, value: 16, to: todayWorkDay)!)
    eventsGeneration &+= 1
    let generation = eventsGeneration
    // EventKit reads can take tens of ms for a month of events: keep them off the main thread.
    Task.detached(priority: .userInitiated) { [weak self] in
      func read(_ interval: DateInterval) -> [ExternalEvent] {
        service.events(in: interval, calendarIds: nil, privateCalendarIds: privateIds)
          .hidingBlockMirrors(mirrorIds)
      }
      var fetched = Perf.measure("EventKit.fetch") { read(range) }
      if near.start < range.start || near.end > range.end {
        let keys = Set(fetched)
        fetched += read(near).filter { !keys.contains($0) }
      }
      let result = fetched
      await MainActor.run {
        guard let self, generation == self.eventsGeneration else { return }
        guard self.calendarService?.calendarAccess() == .granted else { self.clearCalendarData(); return }
        // Re-publishing an identical list re-rendered every screen on each date change.
        let visible = result.filter { !hideAll && self.store.settings.isCalendarVisible($0.calendarId) }
        let busy = result.filter { self.store.settings.keepsBusy($0.calendarId) }
        if self.busyEvents != busy || self.events != visible {
          self.busyEvents = busy
          self.events = visible
          self.nextAllDayQuestion()
        }
      }
    }
  }
  func connectCalendar() async {
    guard let service = calendarService else {
      notice = "Calendar service unavailable"
      return
    }
    guard await service.requestCalendarAccess() else {
      notice = "Calendar access denied"
      return
    }
    do {
      let preferred = store.settings.doBearCalendarId
      let id = try service.ensureDoBearCalendar(existingId: preferred)
      store.updateSettings { $0.doBearCalendarId = id }
      sync.refreshAccess()
      sync.reconcileMirror()  // blocks made before access was given
      refreshEvents()
    } catch { notice = error.localizedDescription }
  }
  /// Tasks under a private goal or with a private tag, however the tag's capitals were typed (as in Coach).
  static func keptFromReminders(_ data: AppData) -> Set<UUID> {
    let ai = data.settings.ai
    let goals = Set(data.goals.filter(\.isPrivate).map(\.id)).union(ai.privateGoalIds)
    let tags = Set(ai.privateTags.map { $0.lowercased() })
    return Set(data.tasks.filter { task in
      task.goalId.map(goals.contains) == true || !tags.isDisjoint(with: task.tags.map { $0.lowercased() })
    }.map(\.id))
  }
  func syncReminders() async {
    // Never pull or push before onboarding finishes: a fresh install must start empty.
    guard store.safeMode == nil, store.settings.onboardingCompleted else { return }
    guard !syncing else { syncRemindersAgain = true; return }
    syncing = true
    defer { syncing = false }
    guard let service = remindersService else {
      notice = "Reminders service unavailable"
      return
    }
    let started = sync.generation
    let granted = await service.requestRemindersAccess()
    guard started == sync.generation else { return }
    guard granted else {
      notice = "Reminders access denied"
      sync.didSyncReminders(error: notice)
      return
    }
    lists = service.lists()
    // Combine requests received during a fetch. Each pass starts from the latest tasks and links.
    repeat {
      guard started == sync.generation, store.safeMode == nil, store.settings.syncReminders else { return }
      syncRemindersAgain = false
      await syncReminderList(service, started: started)
    } while syncRemindersAgain && service.remindersAccess() == .granted
  }

  private func syncReminderList(_ service: RemindersService, started: Int) async {
    do {
      let original = store.data.tasks
      let protectedIDs = Self.keptFromReminders(store.data)
      let outbound = original.map { task in
        var copy = task
        if protectedIDs.contains(task.id) { copy.isPrivate = true }
        return copy
      }
      let listID = store.settings.remindersListId
      let result = try await service.sync(tasks: outbound, listId: listID, review: sync.reminderReview(for: listID))
      guard started == sync.generation else { return }
      sync.reminderDeletionReview = result.review
      let originalByID = Dictionary(original.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let syncedByID = Dictionary(result.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let current = store.data.tasks
      var updated = current.map { task in
        guard !protectedIDs.contains(task.id), let original = originalByID[task.id],
              let synced = syncedByID[task.id] else { return task }
        return ReminderMerge.applying(synced, to: task, since: original)
      }
      let currentIDs = Set(current.map(\.id))
      updated += result.tasks.filter { originalByID[$0.id] == nil && !currentIDs.contains($0.id) }
      if updated != current {
        var cascade: [MilestoneRules.Change] = []
        store.mutate(undoable: false) { data in
          data.tasks = updated
          cascade = MilestoneAutoCompleter.cascade(&data, now: AppClock.now)
        }
        MilestoneAutoCompleter.shared.announce(cascade, store: store)
      }
      sync.didSyncReminders(error: nil)
    } catch {
      guard started == sync.generation else { return }
      notice = error.localizedDescription
      sync.didSyncReminders(error: notice)
    }
  }
  func input(_ range: DateInterval, taskIDs: Set<UUID>? = nil) -> PlanningInput {
    // All goals and milestones (tombstones included) so the shared eligibility rules can drop tasks under them.
    var p = PlanningInput(
      interval: range, now: AppClock.now, calendar: calendar, preferences: store.settings.planner,
      tasks: store.tasks.filter { taskIDs?.contains($0.id) ?? true }, goals: store.data.goals,
      blocks: store.blocks, events: (busyEvents ?? events).compactMap(store.settings.planner.planningEvent), sessions: store.sessions)
    p.milestones = store.data.milestones
    p.habits = store.habits
    p.goalLag = undatedGoalLag
    p.seasons = store.data.seasons
    return p
  }
  var undatedGoalLag: [UUID: Double] {
    guard let season = displayedSeason else { return [:] }
    let goals = store.goals.filter { $0.seasonId == season.id && !$0.isCompleted && !$0.archived }
    return Dictionary(uniqueKeysWithValues: goals.map { goal in
      let pace = trajectory(goal)
      return (goal.id, max(0, pace.expectedFraction - pace.progressFraction))
    })
  }

  var laterReplanHint: String? {
    let end = currentWorkDay.end
    let later = replanDayPlan().changeSet.ops.contains { op in
      op.kind == .move && op.before.map { $0.end <= AppClock.now } == true && op.after.map { $0.start >= end } == true
    }
    return later ? "Replan can move missed work to a later day" : nil
  }

  func present(_ plan: PlanResult) {
    store.refreshPending()
    // Q5: whatever didn't fit stays visible in Not placed; nothing is dropped silently.
    park(plan.changeSet.notPlaced ?? [])
    if plan.changeSet.isEmpty {
      let unplaced = (plan.changeSet.notPlaced ?? []).count
      if unplaced > 0 { notice = "Nothing fits · \(unplaced) not placed" } else { briefly("Nothing to change") }
      if unplaced == 0 {
        if let hint = laterReplanHint {
          notice = hint
          return
        }
        let input = liveInput(todaySpan), rules = input.eligibility
        if let blocked = input.tasks.first(where: {
          $0.dueDate.map { $0 >= todaySpan.start && $0 < todaySpan.end } == true &&
            rules.ineligible($0) == .locked && !rules.isScheduled($0)
        }), let step = TaskRules.blockers(blocked, byId: rules.byId).first {
          notice = "\(blocked.title) is due today and waits for \(step.title)."
        }
      }
    } else {
      store.propose(plan.changeSet, whole: true)
    }
  }
  /// The one planner entry point for the app: live calendar events, today's settings and the app calendar.
  var planner: PlannerService {
    PlannerService(preferences: store.settings.planner, calendar: calendar, now: AppClock.now) { [unowned self] in self.liveInput($0) }
  }
  /// "Replan" on every calendar view: missed blocks move to free time. With nothing missed, work just cleared off whole
  /// days is offered new time. It never adds anything else.
  func replan() {
    let plan = replanDayPlan()
    guard plan.changeSet.isEmpty, (plan.changeSet.notPlaced ?? []).isEmpty else { return presentReplan(plan) }
    let cleared = ClearedDays.blocks(store.data, now: AppClock.now, calendar: calendar)
    presentReplan(cleared.isEmpty ? plan : planner.replace(cleared: cleared))
  }
  /// Missed work from the last week, whether or not the daily review was closed: closing it doesn't mean the work was done.
  /// An exam or appointment that has been and gone was not missed.
  private var recentlyMissed: [Block] {
    let now = AppClock.now, since = MissedWork.since(reviewedThrough: nil, now: now, calendar: calendar)
    let input = input(DateInterval(start: since, end: now)), rules = input.eligibility
    return MissedWork.blocks(input: input, since: since).filter { b in
      b.taskId.flatMap { rules.byId[$0] }.map { !TaskRules.hasHappened($0, now: now, calendar: calendar, leavePastEventsAlone: input.preferences.leavePastEventsAlone) } ?? true
    }
  }
  /// The pinned booking Replan just left alone, offered next to the notice that says so.
  private var pinnedMiss: (text: String, block: UUID)?
  var canUnpinMissed: Bool { notice != nil && notice == pinnedMiss?.text }
  func unpinMissedAndReplan() {
    guard canUnpinMissed, let id = pinnedMiss?.block else { return }
    (notice, pinnedMiss) = (nil, nil)
    store.mutate { d in
      guard let i = d.blocks.firstIndex(where: { $0.id == id && !$0.isDeleted }) else { return }
      d.blocks[i].isPinned = false
      d.blocks[i].updatedAt = AppClock.now
    }
    replan()
  }
  /// Names missed work that Replan could not move, instead of saying "nothing was missed".
  var missedLooseTime: Bool { recentlyMissed.contains { $0.taskId == nil && $0.goalId == nil } }
  private var nothingToMove: String {
    guard let block = recentlyMissed.last else { return "Nothing was missed, so nothing moved" }
    if block.isPinned {
      let text = "\(block.title) is pinned to \(TimeFormat.time(block.start)), so Replan left it there"
      pinnedMiss = (text, block.id)
      return text
    }
    if block.taskId != nil { return "\(block.title) was missed but couldn’t be moved" }
    return "\(block.title) from \(TimeFormat.weekdayDate(block.start)) isn’t moved. Book new time to make it up"
  }
  /// Time with no task can't wait in Not placed, so what a plan leaves behind is named next to it.
  private func leftBehind(_ plan: ChangeSet) -> String? {
    let moved = Set(plan.ops.compactMap { $0.before?.id })
    let left = recentlyMissed.filter { $0.taskId == nil && !moved.contains($0.id) }
    guard let block = left.last else { return nil }
    return "Not moved: \(block.title) from \(TimeFormat.weekdayDate(block.start))" + (left.count > 1 ? " and \(left.count - 1) more" : "")
  }
  private func presentReplan(_ plan: PlanResult) {
    store.refreshPending()
    ReplanBear.shared.play(nothing: plan.changeSet.isEmpty)
    if plan.changeSet.isEmpty && (plan.changeSet.notPlaced ?? []).isEmpty { notice = nothingToMove } else {
      present(plan)
      if !plan.changeSet.isEmpty { notice = leftBehind(plan.changeSet) }
    }
  }
  let automatedCoachRequest = CoachUIRequest()
  @Published var restReview: Date?
  @Published var reviewingInterrupted = false
  @Published var askingPlanning = false
  private var pendingWeekPlan: (() -> Void)?

  func withWeekPreferences(_ plan: @escaping () -> Void) {
    guard !store.settings.planner.planningAnswered else { return plan() }
    guard pendingWeekPlan == nil else { return }
    pendingWeekPlan = plan
    askingPlanning = true
  }

  func resumeWeekPlan() {
    let plan = pendingWeekPlan
    pendingWeekPlan = nil
    if store.settings.planner.planningAnswered { plan?() }
  }

  /// "Plan week": missed blocks move first, then the work that belongs in the week is booked.
  func planWeek() {
    let date = selectedDate
    withWeekPreferences { [weak self] in
      guard let self else { return }
      self.present(self.planner.plan(.week(date), .pick))
    }
  }
  func planDay() -> PlanResult { planner.plan(.today, .pick) }
  /// The deterministic replan of today's work day (missed blocks to the earliest free slot from now).
  func replanDayPlan() -> PlanResult { planner.plan(.today, .replan) }
  /// Today's work day (overnight hours belong to the day they started), independent of the visible range.
  var currentWorkDay: DateInterval { planner.interval(.today) }
  func rollover() {
    let cached = PlannerService(preferences: store.settings.planner, calendar: calendar, now: AppClock.now) { [unowned self] in self.input($0) }
    present(cached.plan(.today, .rollover))
  }
  func propose(days: Int, taskIDs: Set<UUID>? = nil) {
    guard let taskIDs else { return present(replanDayPlan()) }
    let cached = PlannerService(preferences: store.settings.planner, calendar: calendar, now: AppClock.now) { [unowned self] in self.input($0) }
    present(cached.plan(.range(calendar.dateInterval(of: .day, for: selectedDate)!), .fill, taskIDs: taskIDs))
  }
  var inbox: [TaskItem] {
    let scheduled = Set(store.blocks.filter { $0.completedAt == nil }.compactMap(\.taskId))
    let open = store.tasks.filter { !$0.isDone && $0.habitId == nil && !scheduled.contains($0.id) }
    // One entry per habit at most, and none when today's schedule already shows it.
    return HabitTasks.inbox(open, allTasks: store.tasks, blocks: store.blocks, day: todaySpan)
  }
  func undo() {
    if let error = store.undo() { notice = error; return }
    sync.reconcileMirror()
    refreshEvents()
  }
  func redo() {
    if let error = store.redo() { notice = error; return }
    sync.reconcileMirror()
    refreshEvents()
  }
  /// Mirrors block changes to the DoBear calendar. `SyncCenter` diffs against the last mirrored state,
  /// so every path that changes blocks (including direct `store.mutate`) is covered.
  func mirror(_ blocks: [Block]) {
    sync.reconcileMirror()
  }
  /// Applies the chosen ops (`ids` nil = all). Ops whose block changed since the proposal, or whose slot is now
  /// taken, are skipped with a notice instead of discarding the whole plan. `partial: false` = all or nothing.
  @discardableResult func accept(_ proposal: ChangeSet, only ids: Set<UUID>? = nil, partial: Bool = true, quiet: Bool = false, kept: Bool = false) -> Bool {
    guard CoachPlanHygiene.canCommit(proposal, pending: store.pendingChangeSet?.id, kept: kept, inCoach: screen == .coach) else {
      if !kept { proposeChangeSet(proposal) }
      return false
    }
    // Rule and coach ops keep block lengths; check conflicts on the lengths that will be applied.
    var proposal = PlannerService.snapPassedStarts(BlockLength.enforce(proposal, tasks: store.data.tasks), now: AppClock.now)
    // New tasks left waiting past their time join the list without one, and are offered the next free time below.
    var lost: Set<UUID> = []
    func loseTime(_ i: Int) {
      proposal.edits![i].block = nil
      lost.insert(proposal.edits![i].id)
    }
    /// Later parts can't keep a time ahead of one that has none.
    func loseLaterParts() {
      let edits = proposal.edits ?? []
      let without = Set(edits.filter { lost.contains($0.id) && ids?.contains($0.id) ?? true }.compactMap(\.parts?.first?.id))
      for i in edits.indices where edits[i].block != nil && !without.isDisjoint(with: edits[i].follows ?? []) { loseTime(i) }
    }
    for i in (proposal.edits ?? []).indices where (proposal.source != .user || proposal.edits![i].group != nil)
      && (proposal.edits![i].block?.start ?? .distantFuture) < AppClock.now { loseTime(i) }
    loseLaterParts()
    // A new task's first block is checked like any other block; its op shares the edit's id.
    let chosen = proposal.ops.filter { ids?.contains($0.id) ?? true }
      + (proposal.edits ?? []).filter { ids?.contains($0.id) ?? true }.compactMap { e in
        e.block.map { ChangeOp(id: e.id, kind: .add, before: nil, after: $0, reason: e.reason) }
      }
    var reviewInput: PlanningInput?
    let checked = proposal.source != .user || chosen.contains { $0.suggested == true }
    // Edits that would undo a task finished since the proposal.
    let reopened = Set((proposal.edits ?? []).filter { $0.kind == .reopen && (ids?.contains($0.id) ?? true) }.compactMap(\.taskId))
    var finished: [String] = []
    if proposal.source != .user {
      proposal.edits?.removeAll { edit in
        guard ids?.contains(edit.id) ?? true, [.waiting, .progress, .topThing, .split].contains(edit.kind),
          let task = edit.taskId.flatMap({ store.task($0) }), task.isDone, !reopened.contains(task.id)
        else { return false }
        finished.append("\(task.title) is already done")
        return true
      }
    }
    if checked, let first = chosen.compactMap(\.after).map(\.start).min(),
      let last = chosen.compactMap(\.after).map(\.end).max(), last > first
    {
      // The events the planner placed around: visible calendars only, block mirrors hidden.
      reviewInput = liveInput(DateInterval(start: first, end: last))
    }
    // Split tasks with every part chosen; single parts picked in Review stand alone.
    let whole = Set(Dictionary(grouping: proposal.ops.filter { $0.partOf != nil }, by: { $0.partOf! })
      .filter { $0.value.allSatisfy { ids?.contains($0.id) ?? true } }.keys)
    let check = ChangeSetAcceptance.evaluate(chosen, source: proposal.source, blocks: store.blocks,
                                             events: reviewInput?.events ?? [], data: store.data,
                                             basis: store.proposalBasis, whole: whole, reopened: reopened) { block, window, occupied in
      guard let reviewInput else { return false }
      return ProtectedWindows.allows(block, in: window, occupied: occupied, input: reviewInput)
    }
    for id in Set(proposal.ops.compactMap(\.linkedSplit)) {
      let group = check.accepted.filter { $0.linkedSplit == id }
      if group.isEmpty { continue }
      guard let t = store.task(id), !t.isDone, t.keepWhole != true, t.splitChoice != .whole,
            group.count == 2, group.allSatisfy({ ($0.after?.minutes ?? 0) >= Defaults.minPartMinutes }),
            group.compactMap(\.after?.minutes).reduce(0, +) == BlockLength.required(for: t) else {
        let stale = check.skipped.contains { $0.op.linkedSplit == id }
        notice = stale ? check.notice.map { $0 + ". Review a new plan." } : "Review both parts together."
        return false
      }
    }
    // A suggestion whose time was taken is offered again at the next free time, for another Keep.
    var offers: [ChangeOp] = []
    var gone: [String] = []
    for (op, reason) in check.skipped where reason == .occupied && op.suggested == true {
      guard let block = op.after else { continue }
      let name = block.taskId.flatMap { store.task($0) }?.title ?? block.title
      let now = AppClock.now
      var input = liveInput(DateInterval(start: now, end: calendar.date(byAdding: .day, value: 7, to: now)!))
      input.blocks += check.accepted.compactMap(\.after)
      if let slot = FindTime.next(for: block, input: input) {
        var offer = op
        offer.after?.start = slot.start
        offer.after?.end = slot.end
        offer.reason = "That time was taken. This is the next one."
        offers.append(offer)
      } else {
        gone.append(name + ": that time has gone")
      }
    }
    let offered = offers.isEmpty ? nil : ChangeSet(source: proposal.source, title: proposal.title, summary: offers[0].reason,
                                                   ops: offers, createdAt: AppClock.now)
    let skippedNotice = ([check.notice] + finished + gone).compactMap { $0 }.joined(separator: ". ")
    let nothingElse = check.accepted.isEmpty && proposal.restDay == nil && (proposal.edits ?? []).isEmpty
    if (!check.skipped.isEmpty || !finished.isEmpty) && (!partial || nothingElse) {
      if !quiet {
        notice = offered != nil ? "That time is taken. Review the next free time."
          : !gone.isEmpty ? gone.joined(separator: ". ")
          : (skippedNotice.isEmpty ? "The schedule changed" : skippedNotice) + ". Review a new plan."
      }
      store.propose(nil)
      if partial { store.propose(offered) }
      return false
    }
    // The task is still added when only its time was taken.
    let untimed = Set(check.skipped.map(\.op.id))
    var addedWithoutTime: String?
    for i in (proposal.edits ?? []).indices where untimed.contains(proposal.edits![i].id) {
      loseTime(i)
      addedWithoutTime = proposal.edits![i].subject
    }
    loseLaterParts()
    // Edits are not block ops: keep the ones the caller chose (all when `ids` is nil).
    let editIds = Set((proposal.edits ?? []).map(\.id)).filter { ids?.contains($0) ?? true }
    let again = (proposal.edits ?? []).filter { editIds.contains($0.id) && lost.contains($0.id) }
    let applyIds: Set<UUID>? = (ids == nil && check.skipped.isEmpty) ? nil : check.acceptedIds.union(editIds)
    let selected = (proposal.edits ?? []).filter { editIds.contains($0.id) }
    var snapshot = store.data
    var shifts: [(EditOp, PlanningInput)] = []
    for edit in selected where edit.kind == .seasonDates {
      guard edit.stillValid(in: snapshot), let start = edit.seasonStart, let end = edit.seasonEnd else {
        notice = "Season dates have changed or overlap. Check the dates again."
        return false
      }
      _ = edit.apply(to: &snapshot)
      if edit.moveWork == true { shifts.append((edit, liveInput(DateInterval(start: start, end: end)))) }
    }
    let explicitBlocks = Set(check.accepted.compactMap(\.after?.id))
    let explicitDates = Set(selected.filter { $0.kind == .due || $0.kind == .milestoneDue }.compactMap { $0.taskId ?? $0.milestoneId })
    var left: [String] = []
    var stillLate: [String] = []
    // A plan has its own acceptance cue. Automatic plans stay silent even during a click.
    applyingProposal = true
    var cascade: [MilestoneRules.Change] = []
    let finishes = (proposal.edits ?? []).contains { [.complete, .reopen].contains($0.kind) && editIds.contains($0.id) }
    let touched = store.apply(proposal, only: applyIds) { d in
      for (edit, input) in shifts {
        if let day = proposal.restDay { d.settings.planner.restDays = (d.settings.planner.restDays ?? []).union([day]) }
        let old = Dictionary(d.blocks.map { ($0.id, $0.start) }, uniquingKeysWith: { a, _ in a })
        left += PlannerService.moveSeasonWork(edit, in: &d, input: input, keeping: explicitBlocks, dates: explicitDates)
        for b in d.blocks where old[b.id] != b.start {
          guard let task = d.tasks.first(where: { $0.id == b.taskId }), let due = task.dueDate else { continue }
          let cutoff = due == input.calendar.startOfDay(for: due) ? input.calendar.date(byAdding: .day, value: 1, to: due)! : due
          if b.end > cutoff { stillLate.append(task.title) }
        }
      }
      if finishes { cascade = MilestoneAutoCompleter.cascade(&d, now: AppClock.now) }
    }
    applyingProposal = false
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
    mirror(touched)
    if let title = addedWithoutTime {
      notice = "Added \(title) without a time. " + (check.skipped.contains { $0.reason == .occupied } ? "That slot was taken." : skippedNotice + ".")
    } else if !skippedNotice.isEmpty { notice = skippedNotice }
    let parts = Dictionary(grouping: proposal.ops.filter { $0.partOf != nil }, by: { $0.partOf! })
    let remaining = parts.compactMap { id, ops -> String? in
      guard !whole.contains(id), ops.contains(where: { check.acceptedIds.contains($0.id) }),
            let task = store.task(id) else { return nil }
      let minutes = ops.filter { !check.acceptedIds.contains($0.id) }.compactMap(\.after).reduce(0) { $0 + $1.minutes }
      return "\(task.title) · \(TimeFormat.duration(minutes: minutes)) without a time"
    }.sorted()
    if !remaining.isEmpty { notice = ([notice].compactMap { $0 } + remaining).joined(separator: ". ") }
    let next = nextTimes(for: again)
    if !next.isEmpty {
      let names = next.compactMap(\.after?.title)
      notice = "Added to your list. " + (names.count == 1 ? "Its time has gone, so here is the next one." : "Some times have gone, so here are the next ones.")
    } else if addedWithoutTime == nil, let first = again.first {
      notice = "Added \(first.subject) without a time. That time has gone."
    }
    store.propose(offered)
    if !next.isEmpty {
      store.propose(ChangeSet(source: proposal.source, title: proposal.title, summary: "Next free time", ops: next, createdAt: AppClock.now))
    }
    if !left.isEmpty { notice = "Could not move " + left.joined(separator: ", ") + ". Check the dates." }
    if !stillLate.isEmpty { notice = [notice, "Still after the deadline: " + stillLate.joined(separator: ", ")].compactMap { $0 }.joined(separator: ". ") }
    if !quiet {
      Feedback.play(.suggestion, color: proposal.source == .ai ? Theme.accent : nil)   // lint:ok accepting a plan is not a data completion
      JustApplied.shared.mark(Set(chosen.compactMap(\.after?.id)))
    }
    return true
  }
  /// The next free times for new tasks that were kept after their own time had gone, in the order of their parts.
  private func nextTimes(for edits: [EditOp]) -> [ChangeOp] {
    guard !edits.isEmpty else { return [] }
    let now = AppClock.now
    var input = liveInput(DateInterval(start: now, end: calendar.date(byAdding: .day, value: PartPlacement.days, to: now)!))
    var out: [ChangeOp] = [], seen: Set<UUID> = []
    for edit in edits where !seen.contains(edit.id) {
      let run = edit.group.map { g in edits.filter { $0.group == g } } ?? [edit]
      seen.formUnion(run.map(\.id))
      let tasks = run.compactMap { $0.parts?.first.flatMap { store.task($0.id) } }
      // After any earlier part that kept its time.
      let before = Set(run.flatMap { $0.follows ?? [] })
      let start = store.blocks.filter { $0.taskId.map(before.contains) ?? false }.map(\.end).max() ?? now
      guard !tasks.isEmpty, max(start, now) < input.interval.end else { continue }
      var search = input
      search.interval = DateInterval(start: max(start, now), end: input.interval.end)
      let found = PartPlacement.book(tasks, input: search)
      for block in tasks.compactMap({ found[$0.id] }) {
        input.blocks.append(block)
        out.append(ChangeOp(kind: .add, before: nil, after: block, reason: "The first time has gone. This is the next one."))
      }
    }
    return out
  }
  func apply(_ kind: ChangeOpKind, before: Block?, after: Block?, reason: String) {
    mirror(
      store.apply(
        ChangeSet(
          source: .user, title: reason,
          ops: [ChangeOp(kind: kind, before: before, after: after, reason: reason)])))
  }
}
extension DataStore {
  func binding<T: Equatable>(_ key: WritableKeyPath<AppSettings, T>) -> Binding<T> {
    Binding(
      get: { self.settings[keyPath: key] },
      // Ignore writes that don't change anything: SwiftUI (e.g. MenuBarExtra's isInserted) can call the
      // setter on every update, and an unconditional write re-publishes the store and loops forever.
      set: { value in
        guard self.settings[keyPath: key] != value else { return }
        self.updateSettings { $0[keyPath: key] = value }
      })
  }
}

// MARK: - Daily, weekly and season loop (integration plan S6, S8, S9, S12)

extension AppEnvironment {
  /// Plan today, last step ("Pick from Unscheduled"): open unscheduled work ranked by due date, then goals behind
  /// pace, then age. Tasks of paused goals and finished outcomes are left out (the planner would skip them).
  var planCandidates: [TaskItem] {
    let now = AppClock.now
    let closed = Set(store.goals.filter {
      OutcomeTimeline.blocksPlanning(goal: $0, milestones: store.milestones, now: now, calendar: calendar)
    }.map(\.id))
    return mostPressing(inbox.filter { $0.goalId.map { !closed.contains($0) } ?? true })
  }

  /// Due date (its own, else its milestone's), then goals behind pace, then age. A missed booking counts from when its time ended, if that is sooner.
  func mostPressing(_ tasks: [TaskItem], missed: [UUID: Block] = [:]) -> [TaskItem] {
    let used = Set(tasks.compactMap(\.goalId))
    let behind = Set(store.goals.filter { used.contains($0.id) && [.behind, .offTrack].contains(trajectory($0).status) }.map(\.id))
    let milestoneDue = Dictionary(store.milestones.compactMap { m in m.dueDate.map { (m.id, $0) } }, uniquingKeysWith: { a, _ in a })
    func rank(_ t: TaskItem) -> (Date, Int, Date, String) {
      (min(t.dueDate ?? t.milestoneId.flatMap { milestoneDue[$0] } ?? .distantFuture, missed[t.id]?.end ?? .distantFuture),
       t.goalId.map(behind.contains) == true ? 0 : 1, t.createdAt, t.id.uuidString)
    }
    return tasks.sorted { rank($0) < rank($1) }
  }

  /// The weekly review is due (last work day's evening until the week ends, none saved yet).
  var weeklyReviewDue: Bool {
    ReviewSchedule.weeklyDue(now: AppClock.now, prefs: store.settings.planner, reflections: store.data.reflections,
                             calendar: calendar)
  }

  /// The displayed season is over and no other season has started: offer the recap and the next season.
  var seasonEnded: Bool {
    SeasonCarryOver.seasonEnded(displayedSeason, seasons: store.data.seasons, now: AppClock.now)
  }

  /// Today's Reflect card action, in order: season recap, weekly review, daily review.
  var reflectSheet: AppSheet {
    seasonEnded ? .recap : weeklyReviewDue ? .weekly : .daily
  }

  /// The focus session running now, if any (Today's Focus card shows it instead of "Start focus").
  var runningSession: FocusSession? { engine.session }
}
