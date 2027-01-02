import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Coach → Suggestions: rule nudges and planner steps as one list, most urgent first. Works the same with AI off.
/// Every row has one action (a proposal to review, or the place to act) and a menu with the rest.
struct CoachSuggestionList: View {
  let suggestions: [CoachSuggestion]
  var busy = false
  var ask: ([InsightStats.Recommendation]) -> Void = { _ in }
  var chat: (CoachSuggestion) -> Void = { _ in }
  @EnvironmentObject var store: DataStore

  static func current(_ env: AppEnvironment) -> [CoachSuggestion] {
    let proactive = CoachProactive.shared
    return CoachSuggestion.merge(nudges: proactive.nudges(env), steps: recommendations(env), context: proactive.context(env),
                                 dismissed: proactive.dismissed)
  }

  private static func recommendations(_ env: AppEnvironment) -> [InsightStats.Recommendation] {
    let cal = env.calendar
    let week = cal.dateInterval(of: .weekOfYear, for: AppClock.now)!
    let history = DateInterval(start: cal.date(byAdding: .weekOfYear, value: -7, to: week.start)!, end: week.end)
    let horizon = DateInterval(start: AppClock.now, duration: 7 * 86400)
    var input = env.input(horizon)
    input.interval = horizon
    return InsightStats.recommendations(
      input: input, season: env.displayedSeason, milestones: env.store.milestones, history: history,
      log: env.store.data.goalLogList)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if suggestions.isEmpty {
        Text("No changes needed").font(Theme.Font.bodyLarge).foregroundStyle(Theme.muted).padding(.vertical, 8)
      } else {
        VStack(spacing: 0) {
          ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, s in
            if i > 0 { Hairline() }
            CoachSuggestionRow(suggestion: s, chat: chat)
          }
        }
        .surface()
      }
      if store.settings.ai.enabled {
        Button { ask(suggestions.compactMap(\.step)) } label: {
          HStack(spacing: 6) { CoachMark(size: 13); Text("Suggest changes with Coach") }
        }
        .buttonStyle(.ds(.secondary, size: .small)).disabled(busy)
      }
    }
  }
}

private struct CoachSuggestionRow: View {
  let suggestion: CoachSuggestion
  let chat: (CoachSuggestion) -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject private var proactive = CoachProactive.shared

  private enum Act: Hashable { case nudge(NudgeAction), step }

  /// Everything this row can do, the main action first.
  private var acts: [Act] {
    let nudge = (suggestion.nudge?.actions ?? []).map(Act.nudge)
    return nudge + (suggestion.step?.changeSet == nil ? [] : [.step])
  }

  private func label(_ act: Act) -> String {
    switch act {
    case .nudge(.bookSlot): "Schedule"
    case .nudge(let action): action.title
    case .step: suggestion.step?.actionTitle ?? ""
    }
  }

  private func perform(_ act: Act) {
    switch act {
    case .nudge(let action): proactive.perform(action, suggestion.nudge, env: env)
    case .step: if let changes = suggestion.step?.changeSet { env.proposeChangeSet(changes) }
    }
  }

  /// Coach’s own wording of a nudge, where the owner allows it and it says the same thing.
  private var wording: String? {
    let ai = store.settings.ai
    guard let nudge = suggestion.nudge, ai.enabled,
          ReminderCopy.permits(nudge.kind, mode: ai.reminderWording ?? Defaults.reminderWording) else { return nil }
    return proactive.phrasing[nudge.id].flatMap { ReminderCopy.verified($0, for: nudge) }
  }

  var body: some View {
    let goal = store.goal(suggestion.goalID)
    let acts = acts
    // Two actions can share a name ("Schedule"): the first one wins.
    let others = acts.dropFirst().filter { label($0) != acts.first.map(label) }
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      GoalDot(color: goal.map { Theme.goal($0.colorIndex).solid } ?? Theme.faint).accessibilityHidden(true)
      Button(action: open) {
        VStack(alignment: .leading, spacing: 3) {
          Text(suggestion.title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
          let detail = wording ?? suggestion.detail
          if !detail.isEmpty { Text(detail).font(Theme.Font.ui).foregroundStyle(Theme.muted).lineLimit(2) }
          if let plan = suggestion.plan { Text(plan).font(Theme.Font.ui).foregroundStyle(Theme.muted).lineLimit(2) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if let main = acts.first {
        Button(label(main)) { perform(main) }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      }
      Menu {
        ForEach(others, id: \.self) { act in Button(label(act)) { perform(act) } }
        if store.settings.ai.enabled, suggestion.step?.touchesPrivate != true { Button("Chat about this") { chat(suggestion) } }
        Button("Dismiss") { proactive.dismiss(id: suggestion.id) }
      } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle()) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(Theme.muted).accessibilityLabel("More for \(suggestion.title)")
    }
    .padding(.horizontal, 14).padding(.vertical, 11)
  }

  private func open() {
    if let id = suggestion.taskID { Workspace.shared.openTask(id, env: env) }
    else if let id = suggestion.blockID { NoteLinks.open(.block(id), env: env) }
    else if let id = suggestion.nudge?.habitID { env.openHabit(id) }
    else if let id = suggestion.goalID { Workspace.shared.detail = .goal(id) }
    else { env.go(.week); env.selectedDate = AppClock.now }
  }
}
