import AppKit
import DoBearCore
import SwiftUI

/// Round 8: season recap hang probe and the receive-then-reflect reviews.
@MainActor enum R8ReviewDemo {
  private static func window<V: View>(_ size: CGSize, _ sheet: V) -> some View {
    let scale = min(1, 1300 / size.width, 820 / size.height)
    return ZStack {
      Theme.canvas
      Color.black.opacity(0.35)
      sheet.frame(width: size.width - 160, height: size.height - 40)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .frame(width: size.width, height: size.height).clipped()
    .scaleEffect(scale)
  }

  static func render(_ env: AppEnvironment, _ render: (String, AnyView) throws -> Void) throws {
    let ai = env.store.settings.ai.enabled
    defer { env.store.mutate(undoable: false) { $0.settings.ai.enabled = ai } }
    let size = CGSize(width: 1100, height: 850)
    env.store.mutate(undoable: false) { $0.settings.ai.enabled = true }
    try render("r8-weekly-receive", AnyView(window(size, WeeklyReviewView(phase: .receive))))
    try render("r8-weekly-reflect", AnyView(window(size, WeeklyReviewView(phase: .reflect))))
    try render("r8-daily-receive", AnyView(window(size, DailyReviewView(phase: .receive))))
    try render("r8-daily-reflect", AnyView(window(size, DailyReviewView(phase: .reflect))))
    env.store.mutate(undoable: false) { $0.settings.ai.enabled = false }
    try render("r8-weekly-reflect-ai-off", AnyView(window(size, WeeklyReviewView(phase: .reflect))))
    for page in 0..<7 { try render("r8-season-recap-\(page + 1)", AnyView(RecapStory(page: page))) }
  }

  /// `--recap-probe <store.json>`: lays out every recap page (and the recap as presented in a sheet)
  /// with a copy of a real store, under a watchdog. Prints timings; exits 3 on a hang.
  static func probe(path: String) {
    let fm = FileManager.default
    let copy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    try? fm.copyItem(at: URL(fileURLWithPath: path), to: copy)
    defer { try? fm.removeItem(at: copy) }
    let store = DataStore(fileURL: copy)
    let env = AppEnvironment(store: store)
    env.calendarService = nil
    env.remindersService = nil
    AppClock.override = nil
    print("seasons \(store.data.seasons.count) sessions \(store.sessions.count) displayed \(env.displayedSeason?.title ?? "nil")")
    func watch(_ label: String, _ work: () -> Void) {
      let done = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        if done.wait(timeout: .now() + 8) == .timedOut { print("HANG in \(label)"); exit(3) }
      }
      let t = CFAbsoluteTimeGetCurrent()
      work()
      done.signal()
      print(String(format: "%@ ok %.1fms", label, (CFAbsoluteTimeGetCurrent() - t) * 1000))
    }
    func host<V: View>(_ view: V, size: CGSize, onScreen: Bool) {
      let h = NSHostingView(rootView: view.environmentObject(env).environmentObject(store).doBearAppearance())
      let w = NSWindow(contentRect: CGRect(origin: onScreen ? .zero : CGPoint(x: -40000, y: -40000), size: size),
                       styleMask: [.titled], backing: .buffered, defer: false)
      w.contentView = h
      w.displayIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.3))
      h.layoutSubtreeIfNeeded()
      _ = h.fittingSize
    }
    for page in 0..<7 { watch("RecapStory page \(page)") { host(RecapStory(page: page), size: CGSize(width: 900, height: 640), onScreen: true) } }
    watch("SeasonRecapView in a sheet-sized window") { host(SeasonRecapView(), size: CGSize(width: 900, height: 640), onScreen: false) }
    if CommandLine.arguments.contains("--fullscreen") {
      // Presents the recap exactly as RootSheets does, then closes it, and reports leftover windows.
      env.sheet = .recap
      let root = NSHostingView(rootView: Color.clear.frame(width: 900, height: 700)
        .sheet(item: Binding(get: { env.sheet }, set: { env.sheet = $0 })) { _ in SeasonRecapView().doBearAppearance() }
        .environmentObject(env).environmentObject(store))
      let w = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
      w.contentView = root
      w.orderFront(nil)
      func dump(_ tag: String) {
        for win in NSApp.windows where win.isVisible {
          print("  \(tag): \(type(of: win)) level=\(win.level.rawValue) frame=\(win.frame) sheet=\(win.isSheet) key=\(win.isKeyWindow)")
        }
        print("  \(tag): presentationOptions=\(NSApp.presentationOptions.rawValue) modal=\(NSApp.modalWindow != nil)")
      }
      watch("present recap sheet") { RunLoop.main.run(until: Date().addingTimeInterval(2)) }
      dump("open")
      env.sheet = nil
      watch("close recap sheet") { RunLoop.main.run(until: Date().addingTimeInterval(2)) }
      dump("closed")
      let leftovers = NSApp.windows.filter { $0.isVisible && $0.level.rawValue > NSWindow.Level.normal.rawValue }
      leftovers.forEach { $0.orderOut(nil) }
      if !leftovers.isEmpty { print("FAIL: \(leftovers.count) shielding window(s) left after closing the recap"); exit(4) }
      print("PASS: no full-screen windows")
      NSApp.presentationOptions = []
    }
    for goal in store.goals {
      let p = GoalProgress(goal: goal, env: env)
      print("goal \(goal.title) fraction \(p.fraction) expected \(p.expected)")
    }
  }
}
