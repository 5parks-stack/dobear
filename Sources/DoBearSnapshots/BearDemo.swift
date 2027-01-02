import AppKit
import DoBearCore
import DoBearFocus
import SwiftUI

/// `--planning <dir> --bear`: the desktop bear at its desk in front of the calendar, drawn by the code that draws it on
/// screen, and the weeks used in the README and on the website. Light and dark, from the scratch store.
@MainActor enum BearDemo {
  static let window = CGSize(width: 1360, height: 850)

  static func render(_ env: AppEnvironment, setMode: (String) -> Void, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store, floating = store.settings.focus.showFloatingWidget
    env.screen = .week
    env.period = .week
    for mode in ["light", "dark"] {
      setMode(mode)
      try render("calendar-week", AnyView(RootView()), window)
    }
    store.propose(nil)
    guard let block = store.blocks.first(where: { $0.title == "Fix the double-booking bug" }) else { return }
    store.mutate(undoable: false) { $0.settings.focus.showFloatingWidget = false }
    env.engine.start(FocusSession(title: block.title, blockId: block.id, taskId: block.taskId, goalId: block.goalId,
                                  start: Date().addingTimeInterval(-58 * 60), plannedMinutes: 90, blocking: .off))
    for mode in ["light", "dark"] {
      setMode(mode)
      try render("calendar-bear", AnyView(RootView().overlay(alignment: .bottomLeading) { desk(env, mode) }), window)
      try render("bear-timer", AnyView(
        ZStack {
          Theme.canvas
          FocusWidget(engine: env.engine, mini: false, toggle: {})
        }), CGSize(width: 380, height: 260))
    }
    env.engine.cancel()
    store.mutate(undoable: false) { $0.settings.focus.showFloatingWidget = floating }
    setMode("light")
    for (name, act) in [("work", DeskAct.work), ("nap", .nap), ("angry", .angry(1)), ("cheer", .cheer)] {
      try render("bear-" + name, AnyView(DeskPicture(sim: posed(act), fraction: act == .cheer ? nil : 0.64)), CGSize(width: 260, height: 230))
    }
    let size = CGSize(width: 860, height: 640)
    for mode in ["light", "dark"] {
      setMode(mode)
      try render("bear-settings", AnyView(SettingsView(pane: "Focus & blocking", search: "bear", target: "Desktop bear")), size)
      try render("bear-settings-page", AnyView(SettingsView(pane: "Focus & blocking")), CGSize(width: 860, height: 1300))
    }
  }

  /// Where it sits on a screen this wide, with the time showing.
  private static func desk(_ env: AppEnvironment, _ mode: String) -> some View {
    let sim = posed(.work, r: 34)
    return VStack(spacing: 0) {
      DeskClock(engine: env.engine, open: {}, hover: { _ in }).offset(y: 93)
      DeskPicture(sim: sim, fraction: env.engine.fraction)
    }
    .offset(x: window.width * 0.72 - 130)
  }

  static func posed(_ act: DeskAct, r: CGFloat = 34) -> DeskSim {
    var s = DeskSim(width: 1360)
    s.r = r
    s.startFocus(withFile: false)
    func run(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { s.step(1 / 60) }; s.events = [] }
    run(12)
    switch act {
    case .nap: s.breakTime(); run(4)
    case .angry: s.blocked(); run(0.4)
    case .cheer: s.finish(); run(1.1)
    default: break
    }
    return s
  }
}

/// The bear and its bar in a 260 × 230 box, feet at the bottom.
struct DeskPicture: View {
  let sim: DeskSim
  var fraction: Double?
  var body: some View {
    Canvas { context, size in
      context.withCGContext { cg in
        cg.saveGState()
        // The bear's pen expects a layer's own context, with y up.
        cg.translateBy(x: 0, y: size.height); cg.scaleBy(x: 1, y: -1)
        drawDeskBear(DeskPen(cg, height: size.height), sim, feet: CGPoint(x: size.width / 2, y: size.height - DeskBear.sole * sim.r))
        if let fraction {
          let bar = DeskBar()
          CATransaction.begin(); CATransaction.setDisableActions(true)
          var s = sim
          s.x = size.width / 2
          bar.place(over: s, base: DeskBear.sole * sim.r, scale: 2)
          bar.set(fraction, paused: s.act == .nap, shown: true)
          CATransaction.commit()
          cg.translateBy(x: bar.frame.minX, y: bar.frame.minY)
          cg.setAlpha(CGFloat(bar.opacity))
          bar.render(in: cg)
        }
        cg.restoreGState()
      }
    }
    .frame(width: 260, height: 230)
  }
}
