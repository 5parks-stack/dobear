import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Round 7c screens: Calendar › Today, the right pane with the habit heatmap, generated habit tasks.
@MainActor enum Round7cDemo {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView) throws -> Void) throws {
    env.syncHabitTasks()
    env.screen = .week
    env.period = .today
    try render("r7c-calendar-today", AnyView(RootView()))
    env.period = .week
    try render("r7c-calendar-week", AnyView(RootView()))
    try render("r7c-habit-heatmap", AnyView(HabitHeatmapCard().frame(width: 264).padding(12)))
    try render("r7c-inspector", AnyView(TodayInspector().frame(width: 288, height: 1100)))
    env.period = .today
  }
}
