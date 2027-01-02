import Foundation

/// The settings search index: every setting by its on-screen title, the pane that holds it and the other words people
/// use for it. `SettingsSearchTests` checks that each title still exists in the Settings source.
public struct SettingsEntry: Hashable, Sendable, Identifiable {
  public let title: String
  public let pane: String
  public let words: String
  public var id: String { pane + "/" + title }
  init(_ pane: String, _ title: String, _ words: String = "") { self.pane = pane; self.title = title; self.words = words }
}

public enum SettingsSearch {
  public static let all: [SettingsEntry] = [
    .init("General", "Name", "my name user"),
    .init("General", "Profile picture", "photo avatar image me season dates"),
    .init("General", "Show in menu bar", "menubar icon status"),
    .init("General", "Open at login", "startup launch automatically start"),
    .init("General", "Week starts on", "first day monday sunday"),
    .init("General", "Time format", "clock 24 hour 12 am pm"),
    .init("General", "Appearance", "theme dark light mode colour"),
    .init("General", "Theme", "colour background graphite linen forest midnight"),
    .init("General", "Accent", "colour highlight button custom"),
    .init("General", "Hide weekends in Week", "saturday sunday calendar"),
    .init("General", "Launch animation", "splash opening bear"),
    .init("General", "Auto-complete milestones", "done goals"),
    .init("General", "Show all fields", "more options details task form"),
    .init("General", "Sounds", "effects noise audio mute"),
    .init("General", "Haptics", "trackpad vibration feedback"),
    .init("General", "Custom journal template", "diary prompts questions"),
    .init("General", "Feedback card", "session rating result focus score"),
    .init("General", "Working hours", "work hours start end office day"),
    .init("General", "Days", "work days weekend monday friday"),
    .init("General", "Show whole day", "24 hours calendar"),
    .init("General", "After midnight", "late night next day"),
    .init("General", "Planning", "planner schedule"),
    .init("General", "Focus hours", "deep work best time morning"),
    .init("General", "Keep the next 30 minutes free", "freeze soon now"),
    .init("General", "Different hours on some days?", "work hours weekday custom"),
    .init("General", "Avoid mealtimes", "lunch dinner meals breaks eat"),
    .init("General", "Appointment padding", "buffer travel gap meetings"),
    .init("General", "Work style", "sprint long blocks pace"),
    .init("General", "Plan around your energy", "tired energy level"),
    .init("General", "Split long tasks automatically", "parts blocks chunks"),
    .init("General", "Replan missed work automatically", "reschedule missed late"),
    .init("General", "Leave past events alone", "exams flights appointments missed"),
    .init("General", "Your rules", "coach remember only after before never hours days goal forget"),
    .init("General", "Nudges", "suggestions reminders notifications alerts"),
    .init("General", "Notifications", "alerts banners"),
    .init("General", "Check every", "nudge frequency interval"),
    .init("General", "Reminders outside work hours?", "evening weekend notifications quiet"),
    .init("General", "Run setup", "onboarding new season start again season letter manifesto"),
    .init("General", "Start fresh…", "reset erase restart onboarding"),
    .init("Calendars", "Calendars", "apple google events show hide busy private"),
    .init("Calendars", "Follow-ups", "meeting event ended after ask tasks actions capture"),
    .init("Calendars", "Writes to", "destination dobear calendar blocks"),
    .init("Calendars", "Access", "permission calendar"),
    .init("Reminders", "List", "apple reminders default"),
    .init("Reminders", "Two-way sync", "apple reminders tasks"),
    .init("Focus & blocking", "Block lists", "apps sites websites blocked distractions"),
    .init("Focus & blocking", "Browser extension", "chrome safari pair blocker"),
    .init("Focus & blocking", "Blocking", "soft strict off default"),
    .init("Focus & blocking", "Sound", "music noise rain focus"),
    .init("Focus & blocking", "When a task starts", "focus window popup open automatically block begin optional"),
    .init("Focus & blocking", "Floating timer", "widget window focus"),
    .init("Focus & blocking", "Desktop bear", "mascot companion pet animation"),
    .init("Focus & blocking", "Bear size", "desktop small large"),
    .init("Focus & blocking", "Fold timer into bear", "collapse minimise widget floating timer"),
    .init("Focus & blocking", "Remind me before a block", "notification alert minutes"),
    .init("Focus & blocking", "On-plan apps", "allowed work apps"),
    .init("Focus & blocking", "Private apps", "activity tracking hidden"),
    .init("Coach", "Coach", "ai on off claude codex lm studio provider"),
    .init("Coach", "Morning briefing", "daily summary"),
    .init("Coach", "Coach wording for reminders", "tone text notifications"),
    .init("Coach", "Coach rules", "instructions prompt"),
    .init("Coach", "Model", "opus sonnet claude gpt local ai"),
    .init("Coach", "Smart Model", "ai quality choose"),
    .init("Coach", "What Coach can see", "privacy sharing data access"),
    .init("Coach", "Private", "hide goals tags calendars privacy"),
    .init("Coach", "Send without asking", "privacy always allow permissions standing approve"),
    .init("Coach", "Hide titles from Coach", "codes titles hidden privacy"),
    .init("Coach", "History", "requests log sent"),
    .init("Sync", "Apple Calendar", "sync calendar"),
    .init("Sync", "Apple Reminders", "sync tasks"),
    .init("Sync", "Sync with Apple Notes", "notes folder"),
    .init("Data", "Export everything as JSON", "backup download save"),
    .init("Data", "Tidy long task titles", "clean rename shorten"),
    .init("Data", "Delete all data on this Mac", "erase remove reset"),
    .init("Help & support", "Version", "about number build"),
    .init("Help & support", "Latest version", "update upgrade download new release"),
    .init("Help & support", "Email support", "contact mail feedback help us"),
    .init("Help & support", "Install help", "setup permissions warning open"),
    .init("Help & support", "Report a problem", "bug issue github idea"),
    .init("Help & support", "Website", "dobear.app link page"),
    .init("Help & support", "Guides", "how to learn tips"),
    .init("Help & support", "Source code", "github repository licence"),
    .init("Help & support", "YouTube", "video social"),
    .init("Help & support", "Facebook", "social page"),
    .init("Help & support", "Privacy policy", "data legal"),
    .init("Help & support", "Terms", "legal licence disclaimer"),
  ]

  /// Settings where every typed word starts a word of the title, the pane or the other names. Title matches come first,
  /// then the order of the panes.
  public static func matches(_ query: String) -> [SettingsEntry] {
    let typed = words(query)
    guard !typed.isEmpty else { return [] }
    func rank(_ e: SettingsEntry) -> Int? {
      let title = words(e.title)
      if title == typed { return -1 }
      if typed.allSatisfy({ t in title.contains { $0.hasPrefix(t) } }) { return title.first?.hasPrefix(typed[0]) == true ? 0 : 1 }
      let every = title + words(e.pane) + words(e.words)
      return typed.allSatisfy { t in every.contains { $0.hasPrefix(t) } } ? 2 : nil
    }
    return all.enumerated().compactMap { i, e in rank(e).map { (rank: $0, order: i, entry: e) } }
      .sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.map(\.entry)
  }

  private static func words(_ s: String) -> [String] {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }
}
