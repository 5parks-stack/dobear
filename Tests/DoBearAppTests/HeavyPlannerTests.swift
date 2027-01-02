import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI
import XCTest
@testable import DoBear

/// Three years of daily use: 5,000 tasks, 20,000 blocks. Opening, ticking, typing and switching screens stay quick.
/// `DOBEAR_HEAVY_SHOW` prints every time and uses all three years; without it the planner is a fifth of that.
@MainActor final class HeavyPlannerTests: XCTestCase {
  override func tearDown() async throws { AppClock.override = nil }

  func testThreeYearsOfPlanning() throws {
    let show = ProcessInfo.processInfo.environment["DOBEAR_HEAVY_SHOW"] != nil
    let share = show ? 1 : 5, taskCount = 5000 / share, blockCount = 20000 / share
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heavy-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cal = AppCalendar.current, now = cal.date(from: DateComponents(year: 2030, month: 1, day: 9, hour: 10))!
    AppClock.override = now
    let url = dir.appendingPathComponent("store.json"), today = cal.startOfDay(for: now)
    func day(_ n: Int, _ hour: Int = 0) -> Date { cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: n, to: today)!)! }
    let maker = DataStore(fileURL: url, buildTag: nil)
    maker.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      for s in 0..<13 {
        let from = -1098 + s * 86
        let season = Season(title: "Season \(s)", start: day(from), end: day(from + 85))
        d.seasons.append(season)
        for g in 0..<4 {
          let goal = Goal(seasonId: season.id, title: "Goal \(s).\(g)", colorIndex: g)
          d.goals.append(goal)
          for m in 0..<4 { d.milestones.append(Milestone(goalId: goal.id, title: "Step \(m)", order: m)) }
        }
      }
      for i in 0..<taskCount {
        let n = -1095 + i * 1110 / taskCount, goal = d.goals[min(d.goals.count - 1, i * d.goals.count / taskCount)]
        var t = TaskItem(title: "Task \(i)", goalId: i % 4 == 0 ? nil : goal.id, estimateMinutes: 60, dueDate: day(n), now: day(n - 7))
        if n < -3 { t.completedAt = day(n, 12) }
        d.tasks.append(t)
      }
      for i in 0..<blockCount {
        let n = -1095 + i * 1105 / blockCount, t = d.tasks[i / 4], from = day(n, 6 + i % 18)
        d.blocks.append(Block(title: t.title, taskId: t.id, goalId: t.goalId, start: from, end: from.addingTimeInterval(2700)))
      }
      for i in 0..<(3000 / share) {
        let from = day(-1095 + i * 1095 * share / 3000, 9 + i % 8)
        var session = FocusSession(title: d.tasks[i].title, taskId: d.tasks[i].id, start: from, plannedMinutes: 50)
        session.end = from.addingTimeInterval(3000)
        d.sessions.append(session)
      }
      for h in 0..<8 {
        var habit = Habit(title: "Habit \(h)", schedule: .daily, now: day(-1095))
        for k in 0..<1000 { habit.completions[day(-1000 + k)] = 1 }
        d.habits = (d.habits ?? []) + [habit]
      }
    }
    maker.saveNow()
    var times: [(String, Double)] = []
    func time(_ what: String, _ work: () -> Void) {
      let from = Date(); work()
      times.append((what, Date().timeIntervalSince(from)))
      if show { print("HEAVY \(String(format: "%7.0f", times.last!.1 * 1000)) ms  \(what)"); fflush(stdout) }
    }
    var env: AppEnvironment!
    time("open") { env = AppEnvironment(store: DataStore(fileURL: url, buildTag: nil)) }
    env.calendarService = nil; env.remindersService = nil; env.sync.notesService = nil
    XCTAssertEqual(env.store.blocks.count, blockCount)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1240, height: 800), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.contentView = nil }
    func settle() { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.001)); window.layoutIfNeeded() }
    let open = env.store.tasks.filter { $0.completedAt == nil }
    var next = 0
    func visit(_ name: String) {
      time(name + ": first draw") { window.contentView = NSHostingView(rootView: RootView().environmentObject(env).environmentObject(env.store)); settle() }
      time(name + ": tick") { Actions.toggle(env.store.task(open[next].id)!, store: env.store); settle() }
      next += 1
      time(name + ": undo") { env.store.undo(); settle() }
    }
    for screen in AppEnvironment.Screen.allCases { env.screen = screen; visit("\(screen)") }
    env.screen = .week
    for period in CalendarPeriod.allCases { env.period = period; visit("calendar \(period)") }
    time("switch screen") { env.screen = .tasks; settle() }
    time("plan the week") { env.present(env.planner.plan(.week(today), .pick)) }
    time("save") { env.store.saveNow() }
    for (what, took) in times { XCTAssertLessThan(took, 5, what) }
  }
}
