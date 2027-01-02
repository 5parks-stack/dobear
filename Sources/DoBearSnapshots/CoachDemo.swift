import DoBearCore
import SwiftUI

/// Coach page with AI on and off. `--coach` renders only these into snapshots/coach/.
@MainActor enum CoachDemo {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let ai = store.settings.ai.enabled
    defer { store.mutate(undoable: false) { $0.settings.ai.enabled = ai } }
    env.screen = .coach
    let size = CGSize(width: 1180, height: 1100)
    for on in [true, false] {
      store.mutate(undoable: false) { $0.settings.ai.enabled = on }
      try render("coach-ai-\(on ? "on" : "off")", AnyView(RootView()), size)
    }
  }
}
