import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

/// `--planning <dir> --cc`: Settings with each theme and a custom accent, the Charts section with demo data, the goal
/// editor with a custom colour, and a check that a theme change repaints a window that is already open.
@MainActor enum ColoursChartsDemo {
  static func render(_ env: AppEnvironment, output: URL, setMode: (String) -> Void, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    store.propose(nil)
    seed(env)
    var goal = store.goals[2]
    goal.colorIndex = GoalColour.custom(0xB05CFF)
    store.upsert(goal, in: \.goals)
    func use(_ look: AppLook) { store.updateSettings { $0.look = look }; ThemeRuntime.set(look) }
    let custom = AppLook(theme: .linen, accent: .custom(0xFFD400))
    for mode in ["light", "dark"] {
      setMode(mode)
      for theme in AppTheme.allCases {
        use(AppLook(theme: theme))
        try render("settings-\(theme.rawValue)", AnyView(SettingsView()), CGSize(width: 860, height: 640))
        env.screen = .week; env.period = .week
        try render("week-\(theme.rawValue)", AnyView(RootView()), CGSize(width: 1360, height: 850))
      }
      use(custom)
      try render("settings-custom-accent", AnyView(SettingsView()), CGSize(width: 860, height: 640))
      try render("week-custom-accent", AnyView(RootView()), CGSize(width: 1360, height: 850))
      env.period = .month
      try render("month-custom-accent", AnyView(RootView()), CGSize(width: 1360, height: 850))
      use(AppLook())
      try render("goal-colour", AnyView(GoalEditor(goal: goal)), CGSize(width: 580, height: 640))
      try renderCharts(env, render) {
        use(AppLook(theme: .forest, accent: .teal))
        try render("charts-forest-teal", charts(env), chartSize)
      }
      use(AppLook())
      if let png = ChartImage.png(title: "Copied image", width: 480, scheme: mode == "dark" ? .dark : .light,
                                  content: LookProbe().environmentObject(env)) { try png.write(to: output.appendingPathComponent("copy-image-\(mode).png")) }
    }
    try checkRepaint()
    let data = store.data
    store.mutate(undoable: false) { $0.tasks = []; $0.blocks = []; $0.sessions = []; $0.goals = [] }
    try render("charts-empty", AnyView(InsightsChartsSection(goals: [], weeks: []).padding(24).background(Theme.surface)), CGSize(width: 1080, height: 520))
    store.mutate(undoable: false) { $0 = data }
  }

  private static let chartSize = CGSize(width: 1080, height: 960)

  /// The Charts section over the last eight weeks of whatever the store holds.
  private static func charts(_ env: AppEnvironment) -> AnyView {
    let store = env.store, cal = env.calendar, week = cal.dateInterval(of: .weekOfYear, for: env.selectedDate)!
    let weeks = (0..<8).map { cal.dateInterval(of: .weekOfYear, for: cal.date(byAdding: .weekOfYear, value: $0 - 7, to: week.start)!)! }
    let rows = InsightPlanComparison(goals: store.goals, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions, weeks: weeks, now: AppClock.now).rows
    return AnyView(InsightsChartsSection(goals: store.goals, weeks: rows).padding(24).frame(maxHeight: .infinity, alignment: .top).background(Theme.surface))
  }

  /// Season, week and month pictures. Restores the saved chart choices afterwards.
  static func renderCharts(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void, then: () throws -> Void = {}) throws {
    let defaults = UserDefaults.standard, keys = ["range", "hours", "plan", "progress"].map { "insights.charts." + $0 }
    let saved = keys.map { defaults.object(forKey: $0) }
    defer { for (k, v) in zip(keys, saved) { defaults.set(v, forKey: k) } }
    for (name, values) in [("season", ["Season", "Bar", "Bar", "Line"]), ("week", ["Week", "Donut", "Bar", "Area"]), ("month", ["Month", "Area", "Line", "Line"])] {
      for (k, v) in zip(keys, values) { defaults.set(v, forKey: k) }
      try render("charts-\(name)", charts(env), chartSize)
    }
    try then()
  }

  private struct LookProbe: View {
    var body: some View { HStack(spacing: 0) { Theme.canvas; Theme.primaryFill; Theme.today }.frame(height: 40) }
  }

  /// An open window shows each new look in its own appearance, straight away and once settled, in light and dark.
  /// Nested like the app's windows, where `doBearAppearance` is applied more than once.
  static func checkRepaint() throws {
    defer { ThemeRuntime.set(AppLook()) }
    func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func open(_ dark: Bool) -> NSWindow {
      let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 90, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.contentView = NSHostingView(rootView: LookProbe().doBearAppearance().doBearAppearance())
      window.contentView?.frame = CGRect(x: 0, y: 0, width: 90, height: 40)
      window.displayIfNeeded()
      return window
    }
    func pixels(_ window: NSWindow) -> [UInt32] {
      let host = window.contentView!, rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
      host.cacheDisplay(in: host.bounds, to: rep)
      return [1, 3, 5].map { Color(nsColor: rep.colorAt(x: rep.pixelsWide * $0 / 6, y: rep.pixelsHigh / 2)!).hexValue }
    }
    // The third is replaced before it settles, as when dragging in the colour picker.
    let looks = [AppLook(theme: .linen, accent: .green), AppLook(), AppLook(theme: .forest, accent: .teal), AppLook(theme: .midnight, accent: .custom(0xFFD400))]
    for dark in [false, true] {
      ThemeRuntime.set(AppLook())
      let window = open(dark)
      defer { window.close() }
      wait(0.1)
      for (n, look) in looks.enumerated() {
        let before = pixels(window)
        ThemeRuntime.set(look)
        ThemeRuntime.repaint()
        for pause in n == 2 ? [0.01] : [0.01, 0.2] {
          wait(pause)
          // A window opened now always has the right colours.
          let fresh = open(dark), want = pixels(fresh), got = pixels(window)
          fresh.close()
          guard want == got, want != before else {
            print("repaint", dark ? "dark" : "light", n, pause, "want", want.map { String($0, radix: 16) }, "got", got.map { String($0, radix: 16) })
            fflush(stdout)
            throw CocoaError(.featureUnsupported)
          }
        }
      }
    }
    print("repaint ok")
  }

  /// Seven weeks of finished work before today, uneven on purpose.
  private static func seed(_ env: AppEnvironment) {
    let cal = env.calendar, now = AppClock.now, today = cal.startOfDay(for: now)
    env.store.mutate(undoable: false) { d in
      let goals = d.goals
      for back in 1...48 {
        let day = cal.date(byAdding: .day, value: -back, to: today)!
        guard !cal.isDateInWeekend(day) || back % 3 == 0 else { continue }
        for k in 0..<(1 + (back * 7) % 4) {
          let goal = goals[(back + k * 3) % goals.count], minutes = [25, 45, 60, 90, 120][(back + k) % 5]
          let start = day.addingTimeInterval(Double([8, 10, 14, 16][(k + back / 5) % 4]) * 3600), finished = (back + k) % 5 != 0
          var task = TaskItem(title: ["Sales calls", "Flashcards", "Gym", "Evening reading"][(back + k * 3) % 4], goalId: goal.id, estimateMinutes: minutes)
          var block = Block(title: task.title, taskId: task.id, goalId: goal.id, start: start, end: start.addingTimeInterval(Double(minutes) * 60))
          if finished {
            let actual = Double(minutes) * [0.7, 0.95, 1.1, 1.4, 1.0, 1.75][(back * 5 + k) % 6]
            task.completedAt = start.addingTimeInterval(actual * 60)
            block.completedAt = task.completedAt
            var s = FocusSession(title: task.title, blockId: block.id, taskId: task.id, goalId: goal.id, start: start, plannedMinutes: minutes)
            s.end = task.completedAt
            d.sessions.append(s)
          }
          d.tasks.append(task); d.blocks.append(block)
        }
      }
      // One goal measured by milestones, so its progress has a history.
      if let i = d.goals.firstIndex(where: { $0.id == goals[0].id }) { d.goals[i].targetValue = nil; d.goals[i].progressValue = 0 }
      d.milestones.removeAll { $0.goalId == goals[0].id }
      for k in 0..<8 {
        var m = Milestone(goalId: goals[0].id, title: "Step \(k + 1)", order: k)
        if k < 4 { m.isDone = true; m.completedAt = cal.date(byAdding: .day, value: -42 + k * 11, to: today) }
        d.milestones.append(m)
      }
    }
  }
}
