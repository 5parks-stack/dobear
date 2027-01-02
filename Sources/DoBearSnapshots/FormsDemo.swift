import AppKit
import DoBearCore
import SwiftUI

/// Shorter forms (2026-12-19): each form with only its essentials, then with More options open.
/// `--forms` renders only these into snapshots/forms/. Invented data.
@MainActor enum FormsDemo {
  static func render(_ env: AppEnvironment, modes: [String], setMode: (String) -> Void,
                     _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let season = env.displayedSeason?.id
    let kinds: [(String, GoalKind?)] = [("goal", nil), ("outcome", .outcome), ("project", .project), ("stretch", .stretch), ("keep-up", .keepUp)]
    var used = Goal(seasonId: season, title: "Finish a 12-week strength programme", colorIndex: 2)
    used.why = "I think more clearly on the days I lift."
    used.weeklyHours = 4
    env.store.upsert(used, in: \.goals)
    for mode in modes {
      setMode(mode)
      UserDefaults.standard.set(false, forKey: FormPrefs.showAllKey)
      for (name, kind) in kinds {
        var g = Goal(seasonId: season, title: name == "goal" ? "Asleep by 22:30" : "Pass the cloud architect exam")
        g.kind = kind
        try render("forms/new-\(name)", AnyView(GoalEditor(goal: g)), CGSize(width: 620, height: 700))
      }
      try render("forms/edit-goal-with-why", AnyView(GoalEditor(goal: used)), CGSize(width: 620, height: 700))
      try render("forms/new-task", AnyView(NewTaskSheet(seed: NewTaskSeed())), CGSize(width: 480, height: 360))
      try render("forms/new-habit", AnyView(HabitEditor(habit: Habit(title: "Up at 5:30")) { _ in }), CGSize(width: 520, height: 420))
      try render("forms/focus-start", AnyView(FocusStartSheet().frame(width: 474).background(Theme.surface)), CGSize(width: 474, height: 520))
      UserDefaults.standard.set(true, forKey: FormPrefs.showAllKey)
      try render("forms/show-all-new-task", AnyView(NewTaskSheet(seed: NewTaskSeed())), CGSize(width: 480, height: 640))
      try render("forms/show-all-new-goal", AnyView(GoalEditor(goal: Goal(seasonId: season, title: "Asleep by 22:30"))), CGSize(width: 620, height: 700))
      UserDefaults.standard.set(false, forKey: FormPrefs.showAllKey)
      // Completion bursts frozen at 35% (small task, medium milestone, large goal).
      let sizes: [(Burst.Size, Color)] = [(.small, Theme.okText), (.medium, Theme.goal(0).solid), (.large, Theme.goal(3).solid)]
      try render("forms/bursts", AnyView(HStack(spacing: 0) {
        ForEach(Array(sizes.enumerated()), id: \.offset) { _, s in
          ZStack { BurstView(burst: Burst(at: CGPoint(x: 80, y: 80), size: s.0, color: s.1), frozen: 0.35) }.frame(width: 160, height: 160)
        }
      }.background(Theme.canvas)), CGSize(width: 480, height: 160))
    }
  }
}
