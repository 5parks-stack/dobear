import AppKit
import SwiftUI
import DoBearCore

/// QA load test: `DoBearSnapshots --load-test <store.json|empty> [--scale N]`.
/// Hosts every main screen, period and sheet against a copy of the store (or an empty store), with an
/// 8 s hang watchdog per view, and prints the layout time. `--scale N` duplicates tasks/blocks/sessions N times.
@MainActor enum LoadTest {
  static func run(path: String) {
    let fm = FileManager.default
    let copy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    if path != "empty" { try? fm.copyItem(at: URL(fileURLWithPath: path), to: copy) }
    defer { try? fm.removeItem(at: copy) }
    let store = DataStore(fileURL: copy)
    if let i = CommandLine.arguments.firstIndex(of: "--scale"), i + 1 < CommandLine.arguments.count, let n = Int(CommandLine.arguments[i + 1]), n > 1 {
      store.mutate(undoable: false) { d in
        let tasks = d.tasks, blocks = d.blocks, sessions = d.sessions
        for k in 1..<n {
          let shift = Double(k) * -7 * 86400
          d.tasks += tasks.map { var t = $0; t.id = UUID(); return t }
          d.blocks += blocks.map { var b = $0; b.id = UUID(); b.start += shift; b.end += shift; return b }
          d.sessions += sessions.map { var s = $0; s.id = UUID(); s.start += shift; s.end = s.end.map { $0 + shift }; return s }
        }
      }
    }
    let env = AppEnvironment(store: store)
    env.calendarService = nil
    env.remindersService = nil
    AppClock.override = nil
    print("load: goals \(store.goals.count) tasks \(store.tasks.count) blocks \(store.blocks.count) sessions \(store.sessions.count) season \(env.displayedSeason?.title ?? "nil")")
    var worst = 0.0
    func watch(_ label: String, _ work: () -> Void) {
      let done = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        if done.wait(timeout: .now() + 8) == .timedOut { print("HANG in \(label)"); exit(3) }
      }
      let t = CFAbsoluteTimeGetCurrent()
      work()
      done.signal()
      let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
      worst = max(worst, ms)
      print(String(format: "%@ ok %.1fms", label, ms))
    }
    func host<V: View>(_ view: V, size: CGSize = CGSize(width: 1100, height: 720)) {
      let h = NSHostingView(rootView: view.environmentObject(env).environmentObject(store).doBearAppearance())
      let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -40000, y: -40000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
      w.contentView = h
      w.displayIfNeeded()
      h.layoutSubtreeIfNeeded()
      w.displayIfNeeded()
      w.contentView = nil
    }
    for scheme in [ColorScheme.dark, .light] {
      env.screen = .week
      for period in CalendarPeriod.allCases {
        env.period = period
        watch("\(scheme) calendar \(period.rawValue)") { host(RootView().environment(\.colorScheme, scheme)) }
      }
      for screen in AppEnvironment.Screen.allCases where screen != .week {
        env.screen = screen
        watch("\(scheme) \(screen.rawValue)") { host(RootView().environment(\.colorScheme, scheme)) }
      }
    }
    env.screen = .week
    watch("sheet daily") { host(DailyReviewView(), size: CGSize(width: 760, height: 640)) }
    watch("sheet weekly") { host(WeeklyReviewView(), size: CGSize(width: 760, height: 640)) }
    watch("sheet focus") { host(FocusStartSheet(), size: CGSize(width: 480, height: 600)) }
    watch("sheet capture") { host(QuickCaptureView(), size: CGSize(width: 560, height: 400)) }
    watch("sheet manifesto") { host(ManifestoView(), size: CGSize(width: 900, height: 640)) }
    watch("sheet recap") { host(SeasonRecapView(), size: CGSize(width: 900, height: 640)) }
    watch("settings") { host(SettingsView(), size: CGSize(width: 860, height: 640)) }
    for g in store.goals.prefix(6) {
      watch("goal detail \(g.title)") { host(GoalDetailView(goalId: g.id), size: CGSize(width: 920, height: 680)) }
    }
    print(String(format: "PASS worst %.1fms", worst))
  }
}
