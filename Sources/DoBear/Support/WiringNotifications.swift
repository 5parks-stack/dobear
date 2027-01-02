import AppKit
import DoBearAI
import DoBearCore
import UserNotifications
import os

@MainActor final class BlockNotifications: NSObject, UNUserNotificationCenterDelegate {
  weak var env: AppEnvironment?
  /// Nudges that can be answered on the notification itself.
  static let answers: [NudgeKind: String] = [.lateStart: "nudge.late", .missedBlock: "nudge.ended"]
  private var revision = 0
  private var writing: Task<Void, Never>?
  private var last: (blocks: [Block], lead: Int) = ([], 0)
  func connect(_ env: AppEnvironment) {
    self.env = env
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    let start = UNNotificationAction(
      identifier: "focus", title: "Start focus", options: [])
    center.setNotificationCategories([
      UNNotificationCategory(identifier: "block", actions: [start], intentIdentifiers: []),
      UNNotificationCategory(identifier: Self.answers[.lateStart]!, actions: [
        UNNotificationAction(identifier: NudgeAction.underway.rawValue, title: NudgeAction.underway.title, options: []), start,
      ], intentIdentifiers: []),
      UNNotificationCategory(identifier: Self.answers[.missedBlock]!, actions: [
        UNNotificationAction(identifier: NudgeAction.markDone.rawValue, title: NudgeAction.markDone.title, options: [])
      ], intentIdentifiers: []),
    ])
    NotificationAccess.shared.allowed = { [weak self, weak env] in
      guard let self, let env else { return }
      update(blocks: last.blocks, lead: last.lead)
      HabitReminders.update(env.store.habits.compactMap { HabitReminders.Wanted($0) })
    }
    NotificationAccess.shared.refresh()
  }

  private static let log = Logger(subsystem: Log.subsystem, category: "notifications")
  /// Reads whether notifications are allowed. It never asks: setup does that (see `NotificationAccess`), so no
  /// permission window appears at launch or in the middle of something else.
  static func isAllowed() async -> Bool {
    guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
    let center = UNUserNotificationCenter.current()
    let status = await center.notificationSettings().authorizationStatus
    if status == .denied {
      log.error("Notifications not allowed (status \(status.rawValue, privacy: .public)); enable DoBear in System Settings > Notifications")
    }
    return status == .authorized || status == .provisional
  }
  /// Waiting reminders name a time and count down to it, so a new time zone or clock setting needs them written again.
  func clockChanged() { update(blocks: last.blocks, lead: last.lead) }
  func update(blocks: [Block], lead: Int) {
    last = (blocks, lead)
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    revision += 1
    let token = revision, before = writing
    writing = Task {
      // One at a time: a reminder still being added by the last one would be missed below, and stay for a deleted block.
      await before?.value
      guard token == revision else { return }
      let center = UNUserNotificationCenter.current()
      let pending = await center.pendingNotificationRequests()
      guard token == revision else { return }
      DailyDeliveries.releaseAll("block.")
      center.removePendingNotificationRequests(
        withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("block.") })
      guard lead > 0 else { return }
      let future = blocks.filter {
        !$0.isDeleted && $0.completedAt == nil && $0.start.timeIntervalSinceNow > Double(lead)
      }
      .sorted { $0.start < $1.start }.prefix(60)
      guard !future.isEmpty,
        await Self.isAllowed()
      else { return }
      for block in future {
        guard token == revision else { return }
        let content = UNMutableNotificationContent()
        content.title = block.title
        content.body = "Starts " + TimeFormat.time(block.start)
        content.sound = .default
        content.categoryIdentifier = "block"
        content.userInfo = ["id": block.id.uuidString]
        let trigger = UNTimeIntervalNotificationTrigger(
          timeInterval: max(1, block.start.timeIntervalSinceNow - Double(lead)), repeats: false)
        let id = "block." + block.id.uuidString
        let fire = block.start.addingTimeInterval(-Double(lead))
        guard DailyDeliveries.reserve(id, at: fire) else { continue }
        do { try await center.add(.init(identifier: id, content: content, trigger: trigger)) }
        catch { DailyDeliveries.release(id) }
      }
    }
  }
  /// A button on a nudge. Clicking the notification itself only brings DoBear forward.
  // Delivered notifications may outlive the work. Resolve again before showing a panel or starting focus.
  func openBlock(_ id: String?) -> Block? {
    guard let store = env?.store, let id, let uuid = UUID(uuidString: id),
          let block = store.block(uuid), block.completedAt == nil else { return nil }
    if let task = store.task(block.taskId), task.isDeleted || task.isDone { return nil }
    return block
  }
  func answer(_ action: String, nudge: String, block id: String?) {
    guard let env, let block = self.openBlock(id) else { return }
    switch action {
    case NudgeAction.underway.rawValue: break
    case NudgeAction.markDone.rawValue: if block.completedAt == nil { Actions.setDone(true, block: block, env: env) }
    case "focus": env.startFocus(block: block, cue: .notification)
    default: return
    }
    CoachProactive.shared.dismiss(id: nudge)
  }
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let id = notification.request.content.userInfo["id"] as? String
    await MainActor.run {
      if let env, let block = self.openBlock(id) {
        env.panels.reminder(block)
      }
    }
    return [.banner, .list, .sound]
  }
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let info = response.notification.request.content.userInfo
    let id = info["id"] as? String, nudge = info["nudge"] as? String, nudged = info["block"] as? String, answer = response.actionIdentifier
    await MainActor.run {
      if let nudge { self.answer(answer, nudge: nudge, block: nudged) }
      if let env, let block = self.openBlock(id) {
        // Focus is optional: only its own button, or choosing it in Settings, opens it.
        guard answer == "focus" || env.store.settings.focus.atTaskStart == .focus else {
          if answer == UNNotificationDefaultActionIdentifier { env.panels.reminder(block) }
          return
        }
        // Clicking the notification itself brings DoBear forward, so note where the person was first.
        let apps = env.engine.blocker.apps
        let work = !NSApplication.shared.isActive || apps.justArrived ? apps.work() : nil
        env.startFocus(block: block, cue: .notification)
        if let work { env.panels.handBack(to: work) }
      }
    }
  }
}

/// A single budget for scheduled starts, held time and Coach deliveries. Future reservations
/// can be released when macOS removes pending requests. Past deliveries remain until tomorrow.
@MainActor enum DailyDeliveries {
  private static let key = "notifications.deliveryDates"
  private static var dates: [String: Date] {
    get { UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:] }
    set { UserDefaults.standard.set(newValue, forKey: key) }
  }
  static func release(_ id: String) {
    if let date = dates[id], date > AppClock.now { dates[id] = nil }
  }
  static func releaseAll(_ prefix: String) {
    let now = AppClock.now
    dates = dates.filter { !$0.key.hasPrefix(prefix) || $0.value <= now }
  }
  static func reserve(_ id: String, at date: Date) -> Bool {
    guard Bundle.main.bundleURL.pathExtension == "app",
      let saved = booked(id, at: date, in: dates, now: AppClock.now, calendar: AppCalendar.current) else { return false }
    dates = saved
    return true
  }
  /// The day's deliveries with this one added; nil when its day is full.
  static func booked(_ id: String, at date: Date, in dates: [String: Date], now: Date, calendar: Calendar) -> [String: Date]? {
    var saved = dates.filter { $0.value >= calendar.startOfDay(for: now) }
    // Delivered already: it still counts. Still to come: it is only being moved, and counts once.
    if let previous = saved.removeValue(forKey: id), previous <= now { saved[UUID().uuidString] = previous }
    guard saved.values.filter({ calendar.isDate($0, inSameDayAs: date) }).count < Defaults.alertsPerDay else { return nil }
    saved[id] = date
    return saved
  }
}
