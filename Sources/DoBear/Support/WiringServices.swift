import AppKit
import Combine
import DoBearCore
import DoBearPlanner

private struct ReminderSchedule: Equatable {
  let blocks: [Block]
  let lead: Int
  init(_ data: AppData) {
    blocks = data.blocks.filter { $0.kind != .hold }   // holds aren't work to start
    lead = data.settings.onboardingCompleted ? data.settings.focus.blockReminderLeadSeconds : 0
  }
}

extension AppEnvironment {
  /// Today's running or next block, the same one in Today, the calendar's side panel, the menu bar and the floating card.
  var upNext: UpNext? { UpNext.find(store.blocks, now: AppClock.now, dayEnd: todaySpan.end) }
  var nextBlock: Block? { upNext?.block }

  func openMain() {
    NSApp.activate(ignoringOtherApps: true)
    mainAction?()
  }

  func wireFocusSaving() {
    engine.persist = { [weak self] session, spans in
      guard let self, session.id != erasedFocusID else { return }
      var value = session
      if value.end != nil && !value.isDeleted { value.score = Analytics.focusScore(spans: spans) }
      store.mutate(undoable: false) { data in
        if let index = data.sessions.firstIndex(where: { $0.id == value.id }) {
          data.sessions[index] = value
        } else {
          data.sessions.append(value)
        }
        data.activity[value.id] = spans
      }
    }
  }

  func wireServices() {
    wireFocusSaving()
    // Every end path (timer, Complete, Stop, work done, locked or not) funnels through `ended`, once.
    engine.ended
      .sink { [weak self] session in self?.panels.sessionEnded(session) }
      .store(in: &observers)
    engine.blocker.shieldRequest = { [weak self] name, id, _, unlock in
      self?.panels.shield(name: name, id: id, unlock: unlock)
      DeskBear.shared.blocked()
    }
    engine.blocker.apps.watch()
    DeskBear.shared.attach(self)
    store.$data.map { $0.settings.focus.showFloatingWidget }.removeDuplicates().dropFirst()
      .sink { [weak self] enabled in
        guard let self else { return }
        if enabled && engine.session != nil { panels.widget() } else { panels.close("widget") }
      }.store(in: &observers)
    store.$data.receive(on: RunLoop.main)
      .sink { [weak self] data in self?.refreshTaskBlocking(data) }.store(in: &observers)
    var lastBlockCheck = AppClock.now
    Timer.publish(every: 2, on: .main, in: .common).autoconnect()
      .sink { [weak self] _ in
        guard let self else { return }
        if store.tasks.contains(where: { $0.blockingRule?.period == .scheduled }) ||
            store.blocks.contains(where: { $0.blockingPresetID != nil }) {
          refreshTaskBlocking(store.data)
        }
        let now = AppClock.now
        defer { lastBlockCheck = now }
        guard now.timeIntervalSince(lastBlockCheck) <= 120 else { return }
        panels.checkEndedBlocks(since: lastBlockCheck, now: now)
        panels.checkGoalBlockPrompt(now: now)
      }.store(in: &observers)
    // Local app blocking, including protected windows, is shared with Demo. Only the
    // regular app owns the browser bridge, global shortcuts and external services.
    if DemoWorkspace.enabled { return }
    engine.bridge.onFailure = { [weak self] error in self?.notice = error.localizedDescription }
    do { try engine.bridge.start() } catch { notice = error.localizedDescription }
    hotKeys = .init(
      quickCapture: { [weak self] in self?.panels.capture() },
      toggleWidget: { [weak self] in self?.panels.toggleWidget() },
      showMain: { [weak self] in self?.openMain() })
    if let failures = hotKeys?.failedKeys, !failures.isEmpty {
      notice = "Shortcut unavailable · " + failures.joined(separator: ", ")
    }
    notifications.connect(self)
    // Start the nudge watcher at launch, not only when a Coach view first appears.
    CoachProactive.shared.attach(self)
    store.$data.map(ReminderSchedule.init).removeDuplicates()
      .receive(on: RunLoop.main).sink { [weak self] schedule in
        self?.notifications.update(blocks: schedule.blocks, lead: schedule.lead)
      }.store(in: &observers)
    store.$data.map { ($0.habits ?? []).compactMap { HabitReminders.Wanted($0) } }.removeDuplicates()
      .receive(on: RunLoop.main).sink { HabitReminders.update($0) }.store(in: &observers)
    NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in self?.backgroundSync() }.store(in: &observers)
    Timer.publish(every: SyncCenter.interval, on: .main, in: .common).autoconnect()
      .sink { [weak self] _ in self?.backgroundSync() }.store(in: &observers)
    Timer.publish(every: 60, on: .main, in: .common).autoconnect()
      .sink { [weak self] _ in self?.runAutomatic(); self?.checkMissedReview() }.store(in: &observers)
    checkMissedReview()
    backgroundSync()
  }

  private func refreshTaskBlocking(_ data: AppData) {
    let now = AppClock.now
    let presets = TaskBlockingRule.activePresets(
      tasks: data.tasks, blocks: data.blocks, presets: data.settings.focus.presets, now: now)
    if engine.updateTaskBlocking(presets) {
      panels.close("shield")
      engine.blocker.refresh()
    }
  }

  func backgroundSync() {
    guard store.settings.syncReminders, remindersService?.remindersAccess() == .granted else {
      return
    }
    Task { await syncReminders() }
  }

  func liveInput(_ range: DateInterval) -> PlanningInput {
    var snapshot = input(range)
    if let service = calendarService {
      guard service.calendarAccess() == .granted else {
        snapshot.events = []
        return snapshot
      }
      snapshot.events = service.events(
        in: range, calendarIds: nil, privateCalendarIds: store.settings.ai.privateCalendarIds
      )
      .hidingBlockMirrors(store.data.blocks.mirrorEventIds)
      .filter { store.settings.keepsBusy($0.calendarId) }
      .compactMap(store.settings.planner.planningEvent)
    }
    return snapshot
  }

  func runAutomatic() {
    guard screen != .coach, !coachChat.runner.busy else { return }
    guard store.pendingChangeSet == nil else { return }
    let now = AppClock.now
    let prefs = store.settings.autoApply
    // The current work day (shifted past midnight for overnight hours such as 10:00 → 02:00).
    let hours = store.settings.planner
    let anchor = hours.anchorDay(containing: now, calendar: calendar)
    let day = hours.workDay(for: anchor, calendar: calendar)
    // After work: past the end of the window that started on this work day's date (or yesterday's,
    // still running after midnight when late hours count for the calendar day).
    let windows = [-1, 0].map {
      let date = calendar.date(byAdding: .day, value: $0, to: anchor)!
      return hours.hours(on: date, calendar: calendar).window(on: date, calendar: calendar)
    }
    let afterWork = !windows.contains { $0.includes(now) } && now >= windows[1].start
    // Q7: one user-facing switch, "Replan missed work automatically" (off by default; the daily review runs instead).
    guard prefs.replanMissedAutomatically else { return }
    let rollover = afterWork
    var plan = planner.plan(.today, .automatic(rollover: rollover)).changeSet
    revertedMoves = revertedMoves.filter { day.includes($0.value) }
    plan.ops = plan.ops.filter { op in
      guard op.kind == .move, let before = op.before, op.after != nil else { return false }
      return revertedMoves[before.id] == nil
    }
    guard !plan.isEmpty else { return }
    guard accept(plan, partial: false, quiet: true) else { return }  // background: no repeating notice
    let reverse = plan.ops.compactMap { op -> ChangeOp? in
      guard let id = op.after?.id, let saved = store.blocks.first(where: { $0.id == id }) else {
        return nil
      }
      return ChangeOp(kind: .move, before: saved, after: op.before, reason: "Undo automatic move")
    }
    autoUndo = ChangeSet(source: .user, title: "Undo automatic move", ops: reverse)
    autoToast = "Moved \(reverse.count) " + (reverse.count == 1 ? "block" : "blocks")
  }

  /// Q7: opens the daily missed-work review once it's due (end of work hours, or the next opening).
  func checkMissedReview() {
    guard store.settings.onboardingCompleted, !showOnboarding, sheet == nil, store.pendingChangeSet == nil, missedReviewDue
    else { return }
    // Return, typed for something else, would press its Done. It asks again within a minute.
    guard !TypingKeys.isTyping, !NSApplication.shared.windows.contains(where: { $0.attachedSheet != nil }) else { return }
    sheet = .missed
  }

  func undoAutomatic() {
    if let autoUndo, accept(autoUndo, partial: false) {
      for op in autoUndo.ops { if let id = op.before?.id { revertedMoves[id] = AppClock.now } }
    }
    autoUndo = nil
    autoToast = nil
  }
}
