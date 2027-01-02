import AppKit
import DoBearCore
import SwiftUI
import UserNotifications

extension Notification.Name {
  /// Open the hold panel for the block whose id is the notification's object.
  static let openHold = Notification.Name("DoBear.openHold")
}

/// Holding time while you check it with someone. Make one, copy the question, then confirm or release.
@MainActor enum HoldActions {
  /// "Hold time here": a pinned, busy hold; its panel opens so you can name it and copy the question.
  static func create(_ interval: DateInterval, env: AppEnvironment) {
    let hold = HoldRules.make(interval, now: AppClock.now)
    env.apply(.add, before: nil, after: hold, reason: "Hold time")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
      NotificationCenter.default.post(name: .openHold, object: hold.id)
    }
  }

  /// They said yes: the hold becomes one ordinary event in the DoBear calendar.
  static func confirm(_ hold: Block, env: AppEnvironment) throws {
    guard let service = env.calendarService else { throw EventDraftError.noAccess }
    let event = try env.store.confirmHold(hold.id, service: service, calendars: env.calendars,
                                          calendar: env.calendar, now: AppClock.now)
    env.mirror([])
    // Show the real event straight away, styled like any other event; the refresh then replaces it.
    env.events.append(event)
    env.refreshEvents()
  }

  /// They said no: the slot is free again and no event is made.
  static func release(_ hold: Block, env: AppEnvironment) {
    env.apply(.remove, before: hold, after: nil, reason: "Hold released")
  }

  static func copy(_ hold: Block, env: AppEnvironment) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(HoldRules.message(start: hold.start, end: hold.end, calendar: env.calendar), forType: .string)
  }

  /// "Still holding this?" once per hold, a day after it was made or two hours before it starts.
  static func remindIfDue(env: AppEnvironment) {
    let now = AppClock.now
    let prefs = env.store.settings.planner
    guard prefs.remindersOutsideWork == true || prefs.isWorkTime(now, calendar: env.calendar) else { return }
    let due = env.store.blocks.filter {
      HoldRules.reminderDue($0, now: now) && DailyDeliveries.reserve("hold." + $0.id.uuidString, at: now)
    }
    guard !due.isEmpty else { return }
    let ids = Set(due.map(\.id))
    env.store.mutate(undoable: false) { d in
      for i in d.blocks.indices where ids.contains(d.blocks[i].id) { d.blocks[i].holdRemindedAt = now }
    }
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    for hold in due {
      let content = UNMutableNotificationContent()
      content.title = "Still holding " + TimeFormat.weekdayDate(hold.start)
        + ", " + TimeFormat.range(hold.start, hold.end) + "?"
      content.body = (hold.holdNote.map { $0 + ". " } ?? "") + "Confirm it as an event or release the time in DoBear."
      content.threadIdentifier = "holds"
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hold." + hold.id.uuidString, content: content, trigger: nil))
    }
  }
}

/// The panel for a hold: name it, copy the question, then mark the answer. Drag or resize the hold on the calendar
/// to change the time, then copy again.
struct HoldInspector: View {
  let blockId: UUID
  var close: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var note = ""
  @State private var copied = false
  @State private var error: String?

  private var hold: Block? { store.block(blockId).flatMap { $0.isDeleted ? nil : $0 } }

  var body: some View {
    if let hold {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 6) {
          Image(systemName: "hourglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
          Text("Hold").font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink)
          Spacer(minLength: 8)
          Text(TimeFormat.day(hold.start) + " · "
               + TimeFormat.range(hold.start, hold.end))
            .font(Theme.Font.number(11.5, .medium)).foregroundStyle(Theme.muted)
        }
        TextField("What’s it for? (optional)", text: $note)
          .textFieldStyle(.plain).font(Theme.Font.ui)
          .padding(.horizontal, 10).frame(height: 30)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .onSubmit { saveNote(hold) }
        VStack(alignment: .leading, spacing: 6) {
          Text(HoldRules.message(start: hold.start, end: hold.end, calendar: env.calendar))
            .font(Theme.Font.ui).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
          Button(copied ? "Copied" : "Copy question") {
            HoldActions.copy(hold, env: env)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
          }
          .buttonStyle(.ds(.secondary, size: .small))
          Text("Copy again if you move it.")
            .font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
        .padding(10)
        .background(Theme.surface2.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        if let error { Text(error).font(Theme.Font.caption).foregroundStyle(Theme.bad) }
        HStack(spacing: 8) {
          Button("They said no") { saveNote(hold); HoldActions.release(hold, env: env); close() }
            .buttonStyle(.ds(.ghost, size: .small))
            .help("Free this time")
          Spacer()
          Button("They said yes") {
            saveNote(hold)
            do { try HoldActions.confirm(store.block(blockId) ?? hold, env: env); close() }
            catch { self.error = error.localizedDescription }
          }
          .buttonStyle(.ds(.primary, size: .small))
          .help("Make it a real event in your calendar")
        }
      }
      .padding(14)
      .frame(width: 300)
      .onAppear { note = hold.holdNote ?? "" }
      .keepsTyping(blockId, value: note) { if let h = self.hold { saveNote(h) } }
      .onDisappear { if let h = self.hold { saveNote(h) } }
    } else {
      Text("This hold is gone.").font(Theme.Font.ui).foregroundStyle(Theme.muted).padding(14)
    }
  }

  private func saveNote(_ hold: Block) {
    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != (hold.holdNote ?? "") else { return }
    var b = hold
    b.holdNote = trimmed.isEmpty ? nil : trimmed
    b.title = HoldRules.title(note: b.holdNote)
    env.apply(.edit, before: hold, after: b, reason: "Name hold")
  }
}
