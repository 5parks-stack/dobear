import AppKit
import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Integration pass (2026-12-17): the flows that connect features. "I'm stuck" with the goal's if–then plans, the
/// end-of-block prompt and the session next step, the block-list picker (empty and filled), a missed-block nudge
/// carrying its if–then plan and a Book slot action, and Settings → Focus & blocking.
/// `--ux-flows` renders only these into snapshots/ux-flows/. Invented data.
@MainActor enum UXFlowsDemo {
  /// Seeds once, then renders every flow once per mode (`setMode` switches the harness scheme).
  static func render(_ env: AppEnvironment, modes: [String], setMode: (String) -> Void,
                     _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let store = env.store
    let now = AppClock.now
    let season = env.displayedSeason?.id

    var goal = Goal(seasonId: season, title: "Get the first 50 paying customers", colorIndex: 0)
    var plan = GoalObstacle(obstacle: "Support messages pile up", plan: "Do 30 minutes before opening my inbox")
    plan.trigger = .missedBlock
    var manual = GoalObstacle(obstacle: "The task feels too big", plan: "Write the first line only")
    manual.trigger = .manual
    goal.obstacles = [plan, manual]
    let task = TaskItem(title: "Write the referral offer", goalId: goal.id, estimateMinutes: 60)
    let ended = Block(title: task.title, taskId: task.id, goalId: goal.id, start: now.addingTimeInterval(-3900),
                      end: now.addingTimeInterval(-300))
    let next = Block(title: "Call the trial shops", goalId: goal.id, start: now.addingTimeInterval(1800),
                     end: now.addingTimeInterval(5400))
    var session = FocusSession(title: task.title, blockId: ended.id, taskId: task.id, goalId: goal.id,
                               start: ended.start, plannedMinutes: 60)
    session.end = ended.end
    let list = BlockPreset(name: "Deep work", apps: ["com.apple.Safari"], domains: ["reddit.com"])
    var keepUp = Goal(seasonId: season, title: "Asleep by 22:30", colorIndex: 3)
    keepUp.kind = .keepUp
    keepUp.startDate = now.addingTimeInterval(-10 * 86_400)
    store.mutate(undoable: false) { d in
      d.goals += [goal, keepUp]
      d.tasks.append(task)
      d.blocks += [ended, next]
    }
    store.updateSettings { $0.focus.presets = [list] }

    for mode in modes {
      setMode(mode)
      func card<V: View>(_ v: V, width: CGFloat) -> AnyView {
        AnyView(v.frame(width: width, alignment: .leading).padding(16).surface(radius: Theme.Radius.card)
          .padding(20).background(Theme.canvas))
      }

      try render("ux-flows/stuck-with-plans", card(TaskUnblockView(task: task), width: 360), CGSize(width: 440, height: 420))
      try render("ux-flows/block-ended", AnyView(BlockEndPrompt(taskID: task.id, blockID: ended.id, close: {})
        .padding(20).background(Theme.canvas)), CGSize(width: 380, height: 180))
      try render("ux-flows/session-next-step", card(SessionNextStepRow(session: session, close: {}), width: 420),
                 CGSize(width: 500, height: 110))

      var picked: UUID? = list.id
      let pickers = VStack(alignment: .leading, spacing: 14) {
        Text("No block lists yet").font(Theme.Font.uiStrong)
        BlockListPicker(label: "Block list", selection: .constant(nil), presets: [])
        Text("With a list").font(Theme.Font.uiStrong)
        BlockListPicker(label: "Block list", selection: Binding(get: { picked }, set: { picked = $0 }), presets: [list])
        Text("If–then plan in the goal editor").font(Theme.Font.uiStrong)
        IfThenRow(obstacle: .constant(plan), remove: {})
      }
      try render("ux-flows/pickers", card(pickers, width: 560), CGSize(width: 640, height: 300))

      // A missed block on that goal: one card with the plan folded in and Book slot first.
      let data = store.data
      let nudges = NudgeRules.evaluate(NudgeContext(data: data, now: now, calendar: env.calendar))
        .filter { $0.blockID == ended.id }
      if let missed = nudges.first {
        try render("ux-flows/missed-with-plan", card(CoachNudgeCard(nudge: missed, coach: false), width: 460),
                   CGSize(width: 540, height: 200))
      }

      try render("ux-flows/settings-focus", AnyView(ScrollView { VStack(alignment: .leading, spacing: 16) { FocusSettings() }
        .padding(24) }.frame(width: 620, height: 760).background(Theme.canvas)), CGSize(width: 620, height: 760))
      try render("ux-flows/for-today", card(TodayNudges(limit: 3), width: 380), CGSize(width: 460, height: 360))
      try render("ux-flows/daily-review", AnyView(DailyReviewView()), CGSize(width: 900, height: 820))
      try render("ux-flows/season-editor", AnyView(SeasonEditor().frame(width: 520)), CGSize(width: 520, height: 640))
      try render("ux-flows/daily-reflect", AnyView(DailyReviewView(phase: .reflect)), CGSize(width: 900, height: 1100))
      try render("ux-flows/settings-general", AnyView(SettingsView(pane: "General")), CGSize(width: 860, height: 1400))
      // AI off: every card keeps a rule-based action and no coach button.
      let ai = store.settings.ai.enabled
      store.updateSettings { $0.ai.enabled = false }
      // A Coach proposal can't exist with AI off; the demo seeds one for the AI-on shots.
      let pending = store.pendingChangeSet
      store.propose(nil)
      try render("ux-flows/for-today-ai-off", card(TodayNudges(limit: 3), width: 380), CGSize(width: 460, height: 380))
      env.screen = .today
      try render("ux-flows/today-ai-off", AnyView(RootView()), CGSize(width: 1440, height: 900))
      store.updateSettings { $0.ai.enabled = ai }
      store.propose(pending)

    }
  }
}
