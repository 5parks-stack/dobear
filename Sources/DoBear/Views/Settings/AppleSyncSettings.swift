import DoBearCore
import SwiftUI

/// Access state, Grant access, last sync and counts for Calendar, Reminders and Notes.
enum PrivacyPane: String {
  case calendars = "Privacy_Calendars", reminders = "Privacy_Reminders", automation = "Privacy_Automation"
  func open() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") {
      NSWorkspace.shared.open(url)
    }
  }
}

private func pill(_ state: AccessState) -> StatusPill {
  switch state {
  case .granted: StatusPill(text: "Allowed", tone: .ok)
  case .denied: StatusPill(text: "Not allowed", tone: .bad)
  case .notDetermined: StatusPill(text: "Not asked", tone: .warn)
  }
}

private func when(_ date: Date?) -> String {
  guard let date else { return "Never" }
  return date.formatted(.relative(presentation: .named))
}

struct AccessRow: View {
  let state: AccessState
  let pane: PrivacyPane
  let grant: () -> Void
  var body: some View {
    FormRow("Access") {
      HStack(spacing: 8) {
        pill(state)
        if state == .notDetermined {
          Button("Grant access", action: grant).buttonStyle(.ds(.primary, size: .small))
        } else if state == .denied {
          Button("Open System Settings") { pane.open() }.buttonStyle(.ds(.secondary, size: .small))
        }
      }
    }
  }
}

struct CalendarSyncStatus: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var sync: SyncCenter
  var body: some View {
    SettingsGroup {
      SyncDeletionRow(count: sync.calendarDeletionReview.pending.count, resolve: sync.resolveCalendarDeletes)
      AccessRow(state: sync.calendarAccess, pane: .calendars) { Task { await env.connectCalendar() } }
      FormRow("Events shown") { Text("\(env.events.count)").font(Theme.Font.ui).foregroundStyle(Theme.muted) }
      FormRow("Blocks in DoBear calendar") {
        Text("\(sync.mirroredCount)").font(Theme.Font.ui).foregroundStyle(Theme.muted)
      }
      FormRow("Last written", divider: false) { Text(when(sync.lastMirror)).font(Theme.Font.ui).foregroundStyle(Theme.muted) }
    }
    .onAppear { sync.refreshAccess() }
  }
}

struct ReminderSyncStatus: View {
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var sync: SyncCenter
  var body: some View {
    SettingsGroup {
      SyncDeletionRow(count: sync.reminderDeletionReview.pending.count, resolve: sync.resolveReminderDeletes)
        .disabled(env.syncing)
      AccessRow(state: sync.remindersAccess, pane: .reminders) { Task { await env.syncReminders() } }
      FormRow("Linked tasks") { Text("\(sync.linkedTaskCount)").font(Theme.Font.ui).foregroundStyle(Theme.muted) }
      FormRow("Last sync", divider: sync.remindersError != nil) {
        Text(when(sync.lastReminderSync)).font(Theme.Font.ui).foregroundStyle(Theme.muted)
      }
      if let error = sync.remindersError {
        FormRow("Error", divider: false) { Text(error).font(Theme.Font.body).foregroundStyle(Theme.bad).lineLimit(2) }
      }
    }
    .onAppear { sync.refreshAccess() }
  }
}

struct NotesSyncSettings: View {
  @EnvironmentObject var store: DataStore
  @ObservedObject var sync: SyncCenter
  var body: some View {
    let enabled = store.settings.syncAppleNotes == true
    SettingsGroup {
      let refused = !enabled && sync.notesAccess == .denied
      FormRow("Sync with Apple Notes", caption: "Keeps notes the same here and in a DoBear folder in Apple Notes. Your other notes aren’t read.", divider: enabled || refused) {
        DSSwitch(isOn: Binding(get: { enabled }, set: { sync.setNotesSync($0) }))
      }
      if refused {
        FormRow("macOS isn’t letting DoBear use Notes", caption: "Allow Notes under DoBear in Automation, then turn this on again.", divider: false) {
          Button("Open System Settings") { PrivacyPane.automation.open() }.buttonStyle(.ds(.secondary, size: .small))
        }
      }
      if enabled {
        SyncDeletionRow(count: sync.notesDeletionReview.pending.count, resolve: sync.resolveNotesDeletes)
          .disabled(sync.notesBusy)
        FormRow("Access") {
          HStack(spacing: 8) {
            pill(sync.notesAccess)
            if sync.notesAccess == .denied {
              Button("Open System Settings") { PrivacyPane.automation.open() }.buttonStyle(.ds(.secondary, size: .small))
            }
          }
        }
        FormRow("Linked notes") { Text("\(sync.linkedNoteCount)").font(Theme.Font.ui).foregroundStyle(Theme.muted) }
        FormRow("Last sync", divider: sync.notesError != nil) {
          HStack(spacing: 8) {
            if sync.notesBusy { ProgressView().controlSize(.small) }
            Text(when(sync.lastNotesSync)).font(Theme.Font.ui).foregroundStyle(Theme.muted)
            Button("Sync now") { sync.syncNotes() }.buttonStyle(.ds(.secondary, size: .small)).disabled(sync.notesBusy)
          }
        }
        if let error = sync.notesError {
          FormRow("Error", divider: false) { Text(error).font(Theme.Font.body).foregroundStyle(Theme.bad).lineLimit(3) }
        }
      }
    }
  }
}

private struct SyncDeletionRow: View {
  let count: Int
  let resolve: (Bool) -> Void

  var body: some View {
    if count > 0 {
      FormRow("Sync wants to delete \(count) items") {
        HStack(spacing: 8) {
          Button("Allow") { resolve(true) }.buttonStyle(.ds(.destructive, size: .small))
          Button("Skip") { resolve(false) }.buttonStyle(.ds(.secondary, size: .small))
        }
      }
    }
  }
}
