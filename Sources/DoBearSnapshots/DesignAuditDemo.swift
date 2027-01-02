import SwiftUI
import DoBearCore

@MainActor enum DesignAuditDemo {
  static func render(_ env: AppEnvironment, setMode: (String) -> Void,
                     shot: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let now = AppClock.now
    let preset = BlockPreset(name: "Distractions", domains: ["example.com"])
    var focusDays: [FocusSession] = []
    for day in 0..<10 {
      let end = env.calendar.date(byAdding: .day, value: -day, to: now)!
      var session = FocusSession(title: "Flashcards", start: end.addingTimeInterval(-1500), plannedMinutes: 25)
      session.end = end
      focusDays.append(session)
    }
    store.mutate(undoable: false) { data in
      data.settings.focus.presets.append(preset)
      data.sessions.insert(contentsOf: focusDays, at: 0)
      if let i = data.habits?.firstIndex(where: { $0.title == "No phone for the first hour" }) {
        data.habits?[i].title = "No phone for the first hour of the day"
      }
      for w in 0..<4 {
        data.reflections.append(Reflection(kind: .weekly, date: env.calendar.date(byAdding: .weekOfYear, value: -w, to: now)!))
      }
    }
    for mode in ["light", "dark"] {
      setMode(mode)
      func take<V: View>(_ name: String, _ view: V, _ width: CGFloat = 1360, _ height: CGFloat = 850) throws {
        try shot(name, AnyView(view), CGSize(width: width, height: height))
      }
      for screen in [AppEnvironment.Screen.tasks, .notes, .habits, .journal, .goals, .insights, .coach] {
        env.screen = screen
        try take(screen.rawValue, RootView())
      }
      env.screen = .week
      env.period = .today
      try take("today", RootView(), 1440, 900)
      try take("today-narrow", RootView(), 1100, 720)
      try take("inspector", TodayInspector(), 320, 850)
      env.period = .day
      try take("calendar-day", RootView())
      env.period = .week
      try take("calendar-week", RootView())
      try take("daily-review", DailyReviewView())
      try take("weekly-review", WeeklyReviewView())
      try take("season-recap", RecapStory())
      try take("season-numbers", RecapStory(page: 2))
      try take("settings-coach", SettingsView(pane: "Coach"), 860, 720)
      if let g = store.goals.first {
        try take("goal-editor", GoalEditor(goal: g))
        try take("goal-detail", GoalDetailView(goalId: g.id))
      }
      if let s = store.sessions.last, let score = s.score {
        try take("focus-result", SessionResult(session: s, score: score, feedback: { _ in }, close: {}))
      }
      try take("moments", VStack(spacing: 14) {
        CompletionBanner(title: "Daily review saved")
        CompletionBanner(title: "Weekly review saved")
        CompletionBanner(title: "Project shipped", big: true)
        EmptyState(symbol: "target", title: "No goals this season", mascot: true) { Text("Add goal") }
      }, 440, 480)
    }
  }
}
