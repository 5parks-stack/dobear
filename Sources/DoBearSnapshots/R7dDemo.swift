import DoBearCore
import SwiftUI

/// Round 7d screens: trimmed Insights, Coach with Next steps and ⓘ, reviews, journal editor in small/large windows.
@MainActor enum R7dDemo {
  /// A window of `size` with the sheet centred the way AppKit presents it, scaled to fit the snapshot canvas.
  private static func window<V: View>(_ size: CGSize, _ sheet: V) -> some View {
    let scale = min(1, 1300 / size.width, 820 / size.height)
    return ZStack {
      Theme.canvas
      Color.black.opacity(0.35)
      sheet.fixedSize().background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .frame(width: size.width, height: size.height).clipped()
    .overlay(Rectangle().strokeBorder(Theme.line2))
    .scaleEffect(scale)
  }

  static func render(_ env: AppEnvironment, _ render: (String, AnyView) throws -> Void) throws {
    let store = env.store
    env.screen = .insights
    try render("r7d-insights", AnyView(RootView()))
    store.mutate(undoable: false) { $0.settings.ai.enabled = true }
    env.screen = .coach
    try render("r7d-coach", AnyView(RootView()))
    try render("r7d-coach-prompt", AnyView(window(CGSize(width: 1100, height: 720), CoachPromptInfoSheet(close: {}))))
    store.mutate(undoable: false) { $0.settings.ai.enabled = false }
    try render("r7d-coach-ai-off", AnyView(RootView()))
    try render("r7d-daily-review", AnyView(window(CGSize(width: 1100, height: 720), DailyReviewView())))
    try render("r7d-weekly-review", AnyView(window(CGSize(width: 1440, height: 900), WeeklyReviewView())))
    var free = Reflection(kind: .note, date: AppClock.now)
    free.template = JournalTemplate.free.rawValue
    for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
      try render("r7d-journal-editor-\(Int(size.width))x\(Int(size.height))", AnyView(window(size, JournalEditor(entry: free))))
    }
    env.screen = .journal
    try render("r7d-journal", AnyView(RootView()))
  }
}
