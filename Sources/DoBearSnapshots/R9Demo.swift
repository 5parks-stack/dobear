import DoBearCore
import SwiftUI

/// Round 9: the journal editor as a real sheet (ideal 720×640 and the 640×560 minimum, with very long goal/task titles)
/// inside 1100×720 and 1440×900 windows, and Insights with the sidebar shown and hidden at both sizes.
/// The earlier snapshot used `.fixedSize()`, which hid overflow; this one proposes the size AppKit would.
@MainActor enum R9Demo {
  private static func window<V: View>(_ size: CGSize, sheet: CGSize, _ content: V) -> some View {
    let scale = min(1, 1300 / size.width, 820 / size.height)
    return ZStack {
      Theme.canvas
      Color.black.opacity(0.35)
      content.frame(width: sheet.width, height: sheet.height)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .frame(width: size.width, height: size.height).clipped()
    .scaleEffect(scale)
  }

  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let long = "Get the first 50 paying customers through cold calls, shop visits and a referral offer that owners pass on"
    store.mutate(undoable: false) {
      if !$0.goals.isEmpty { $0.goals[0].title = long }
      if !$0.tasks.isEmpty { $0.tasks[0].title = long + " and a very long task title"; $0.tasks[0].dueDate = AppClock.now }
    }
    var free = Reflection(kind: .note, date: AppClock.now)
    free.template = JournalTemplate.free.rawValue
    free.goalId = store.goals.first?.id
    free.taskId = store.tasks.first?.id
    free.mood = 4
    free.emotions = ["Anxious", "Calm", "Grateful", "Tired", "Focused", "Restless", "Hopeful", "Stressed", "Proud"]
    for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
      for (tag, sheet) in [("ideal", CGSize(width: 720, height: 640)), ("min", CGSize(width: 640, height: 560))] {
        try render("r9-journal-editor-\(tag)-\(Int(size.width))x\(Int(size.height))",
                   AnyView(window(size, sheet: sheet, JournalEditor(entry: free))), CGSize(width: 1360, height: 850))
      }
    }
    env.screen = .insights
    for hidden in [false, true] {
      UserDefaults.standard.set(hidden, forKey: SidebarPrefs.hidden)
      for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
        try render("r9-insights-\(hidden ? "nosidebar" : "sidebar")-\(Int(size.width))x\(Int(size.height))",
                   AnyView(RootView()), size)
      }
    }
    UserDefaults.standard.set(false, forKey: SidebarPrefs.hidden)
  }
}
