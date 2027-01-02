import DoBearCore
import SwiftUI

/// "Any follow-ups?" on Today at three sizes and part-way through, its note, and the switch in Settings › Calendars.
@MainActor enum FollowUpsDemo {
  static func render(_ env: AppEnvironment, setMode: (String) -> Void, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    UserDefaults.standard.set(false, forKey: SidebarPrefs.hidden)
    let now = AppClock.now
    env.calendars = [
      CalendarInfo(id: "work", title: "Work", sourceTitle: "iCloud", colorHex: "#2F7BF6", isWritable: true),
      CalendarInfo(id: "personal", title: "Personal and family things", sourceTitle: "iCloud", colorHex: "#E5453A", isWritable: true),
      CalendarInfo(id: "study", title: "University timetable", sourceTitle: "Subscribed", colorHex: "#34A853", isWritable: false),
    ]
    env.events.append(ExternalEvent(id: "sync/1", calendarId: "work", calendarTitle: "Work", title: "Weekly product sync with the design team",
                                    start: now.addingTimeInterval(-4500), end: now.addingTimeInterval(-900), isAllDay: false, isPrivate: false))
    store.updateSettings { $0.followUpCalendars = ["work"] }
    env.period = .today
    env.screen = .week
    func both(_ name: String, _ view: AnyView, _ size: CGSize) throws {
      for mode in ["light", "dark"] { setMode(mode); try render(name, view, size) }
    }
    env.followUps.refresh(env)
    try both("follow-ups-today-1100x720", AnyView(RootView()), CGSize(width: 1100, height: 720))
    env.followUps.draft = "Send the revised pricing Friday"
    env.followUps.add(env)
    env.followUps.draft = "Book the room"
    try both("follow-ups-today-1440x900", AnyView(RootView()), CGSize(width: 1440, height: 900))
    try both("follow-ups-narrow", AnyView(TodayView(embedded: true)), CGSize(width: 520, height: 700))
    if let note = store.notes.last { try both("follow-ups-note", AnyView(NoteEditorPane(note: note)), CGSize(width: 700, height: 360)) }
    try both("follow-ups-settings", AnyView(SettingsView(pane: "Calendars")), CGSize(width: 800, height: 600))
  }
}
