import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI
import XCTest

@testable import DoBear

/// Every screen is drawn for ordinary, odd and damaged planners, on awkward days, without crashing or hanging.
/// `DOBEAR_SCREEN_RUNS` / `DOBEAR_SCREEN_FIRST` choose the planners.
@MainActor final class EveryScreenTests: XCTestCase {
  override func tearDown() async throws { AppClock.override = nil }

  func testEveryScreenDrawsForOddPlanners() throws {
    let vars = ProcessInfo.processInfo.environment
    let runs = Int(vars["DOBEAR_SCREEN_RUNS"] ?? "") ?? 3, first = Int(vars["DOBEAR_SCREEN_FIRST"] ?? "") ?? 0
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-screens-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cal = AppCalendar.current
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))! }
    let clocks = [at(2026, 12, 31, 23, 59), at(2027, 1, 1, 0, 1), at(2027, 3, 14, 3, 30), at(2028, 2, 29, 12, 0), at(2027, 10, 31, 1, 30), at(2027, 6, 16, 9, 0)]
    for n in first..<(first + runs) {
      let now = clocks[n % clocks.count]
      AppClock.override = now
      let url = dir.appendingPathComponent("s\(n).json")
      let seed = DataStore(fileURL: dir.appendingPathComponent("seed\(n).json"), buildTag: nil)
      var said = "whole"
      if n % 7 == 6 { said = "empty"; seed.mutate { $0.settings.onboardingCompleted = true } } else { DemoWorkspace.seed(seed, now: now) }
      seed.mutate { $0.settings.onboardingCompleted = true }
      var json = try JSONSerialization.jsonObject(with: seed.exportJSON())
      if n >= clocks.count { for k in 0..<3 { let d = DamagedPlannerTests.damaged(json, seed: n * 10 + k); json = d.0; said += " " + d.1.prefix(120) } }
      try JSONSerialization.data(withJSONObject: json).write(to: url)
      if vars["DOBEAR_SCREEN_SHOW"] != nil { print("SCREENS \(n) \(said)"); fflush(stdout) }
      let env = AppEnvironment(store: DataStore(fileURL: url, buildTag: nil))
      env.calendarService = nil; env.remindersService = nil
      env.events = [ExternalEvent(id: "e", calendarId: "c", calendarTitle: "C", title: "Very long " + String(repeating: "name ", count: 60), start: now, end: now.addingTimeInterval(600), isAllDay: false, isPrivate: false),
                    ExternalEvent(id: "f", calendarId: "c", calendarTitle: "C", title: "", start: cal.startOfDay(for: now), end: .distantFuture, isAllDay: true, isPrivate: true)]
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      func draw<V: View>(_ what: String, _ view: V) {
        let from = Date()
        if vars["DOBEAR_SCREEN_SHOW"] != nil { print("  \(what)"); fflush(stdout) }
        window.contentView = NSHostingView(rootView: view.environmentObject(env).environmentObject(env.store))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let took = Date().timeIntervalSince(from)
        XCTAssertLessThan(took, 12, "\(what) took \(took) s for planner \(n): \(said)")
      }
      for screen in AppEnvironment.Screen.allCases where screen != .today { env.screen = screen; draw("\(screen)", RootView()) }
      env.screen = .week
      for period in CalendarPeriod.allCases { env.period = period; draw("calendar \(period)", RootView()) }
      env.screen = .goals
      for goal in env.store.data.goals.prefix(3) { env.selectedGoal = goal.id; draw("goal", RootView()) }
      draw("daily review", DailyReviewView()); draw("weekly review", WeeklyReviewView()); draw("missed", MissedReviewSheet())
      draw("menu bar", MenuBarView())
      env.replan(); env.screen = .week; draw("proposal", RootView())
      window.contentView = nil
    }
  }

  func testCustomPromptsNameTheirAnswers() {
    var r = Reflection(kind: .note, date: Date())
    r.template = JournalTemplate.custom.rawValue
    r.answers = ["c0": "Slept badly"]
    XCTAssertEqual(JournalText.full(r, custom: ["How was the night?"]), "How was the night?: Slept badly")
  }
}
