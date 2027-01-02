import DoBearCore
import SwiftUI

/// Sidebar audit: every top-level page with the sidebar shown and hidden, at 1100×720 and 1440×900.
/// Fake traffic lights are drawn where AppKit puts them so overlap with the window chrome is visible.
/// `--shell` renders only these (into snapshots/shell/).
@MainActor enum ShellAudit {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let defaults = UserDefaults.standard
    let before = defaults.bool(forKey: SidebarPrefs.hidden)
    defer {
      defaults.set(before, forKey: SidebarPrefs.hidden)
      env.screen = .week
      env.period = .week
    }
    let goalId = env.store.goals.first?.id
    for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
      let tag = "\(Int(size.width))x\(Int(size.height))"
      for hidden in [false, true] {
        defaults.set(hidden, forKey: SidebarPrefs.hidden)
        let state = hidden ? "hidden" : "shown"
        func shot(_ name: String) throws {
          try render("shell/\(name)-\(state)-\(tag)", AnyView(RootView().overlay(alignment: .topLeading) { lights }), size)
        }
        env.screen = .week
        for period in CalendarPeriod.allCases {
          env.period = period
          try shot("calendar-" + period.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))
        }
        for screen in [AppEnvironment.Screen.tasks, .notes, .goals, .habits, .journal, .insights, .coach] {
          env.screen = screen
          env.selectedGoal = nil
          try shot(screen.rawValue)
        }
        if let goalId {
          env.screen = .goals
          env.selectedGoal = goalId
          try shot("goal-selected")
          env.selectedGoal = nil
        }
      }
      // Separate windows/sheets: the main sidebar does not apply, but check both sizes.
      try render("shell/settings-\(tag)", AnyView(SettingsView()), CGSize(width: min(size.width, 860), height: min(size.height, 640)))
      if let goalId {
        try render("shell/goal-detail-\(tag)", AnyView(GoalDetailView(goalId: goalId).frame(width: min(920, size.width - 40), height: min(680, size.height - 40))), size)
      }
    }
  }

  static var lights: some View {
    HStack(spacing: 8) {
      Circle().fill(Color(red: 1, green: 0.37, blue: 0.34))
      Circle().fill(Color(red: 1, green: 0.74, blue: 0.18))
      Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25))
    }
    .frame(width: 52, height: 12)
    .padding(.leading, 20).padding(.top, 18)
    .allowsHitTesting(false)
  }
}
