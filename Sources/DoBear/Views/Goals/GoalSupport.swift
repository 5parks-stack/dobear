import Combine
import DoBearCore
import DoBearPlanner
import SwiftUI

// Round 7a: shared goal helpers that other screens embed.

/// Trajectory with focus sessions included (hours measure), memoised per store revision and clock minute.
/// `env.trajectory` does not pass sessions yet; goal screens use this.
@MainActor enum GoalMetrics {
  /// One memo for every screen (goal page, list, sidebar, Insights): `AppEnvironment.trajectory`, keyed on store revision.
  static func trajectory(_ goal: Goal, env: AppEnvironment) -> Trajectory { env.trajectory(goal) }
  static func summary(_ goals: [Goal], env: AppEnvironment) -> String {
    let trajectories = goals.map { env.trajectory($0) }
    if !trajectories.isEmpty && trajectories.allSatisfy({ $0.status == .notStarted && $0.labelOverride == nil }) {
      return "Not started"
    }
    // The same words as each goal's own pill: "at risk" only when every one of them is.
    let off = trajectories.filter(\.isBehind)
    if !off.isEmpty { return "\(off.count) " + (off.allSatisfy { $0.status == .offTrack && !$0.judgedByRange } ? "at risk" : "behind") }
    return "On track"
  }
  /// How many of these goals are behind or at risk.
  static func behind(_ goals: [Goal], env: AppEnvironment) -> Int { goals.filter { env.trajectory($0).isBehind }.count }
  static func tone(_ t: Trajectory) -> Tone {
    if t.isDone { return t.missed ? .warn : .ok }
    if t.labelOverride != nil { return .neutral }
    return switch t.status {
    case .ahead, .onPace: t.qualifier == .slipping ? .warn : .ok
    case .behind: .warn
    case .offTrack: .warn
    case .notStarted: .neutral
    }
  }
}

// MARK: - Milestone auto-complete

/// Task → milestone → goal cascade (`MilestoneRules.cascade`) with an undo toast.
/// The completion path (`TaskFlow`) runs the cascade inside its own `mutate`, so the change is instant and a single
/// undo reverses task, milestone and goal. The store watcher is a safety net for other edits (milestone toggles,
/// re-linking, deletes); it merges without its own undo step, so undoing the original edit reverses the cascade too.
@MainActor final class MilestoneAutoCompleter: ObservableObject {
  static let shared = MilestoneAutoCompleter()
  static let settingKey = "milestones.autoComplete"
  struct ToastInfo: Equatable {
    let id = UUID()
    var milestones: [UUID]
    var goals: [UUID]
    var text: String
  }
  @Published var toast: ToastInfo?
  private weak var store: DataStore?
  private var observer: AnyCancellable?
  private var hide: DispatchWorkItem?

  func attach(_ store: DataStore) {
    guard self.store !== store else { return }
    self.store = store
    observer = store.$data.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.run() }
  }

  /// On by default; covers goal completion too.
  static var enabled: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

  /// Runs the cascade on `d` (inside a caller's `mutate`). Returns the changes to `announce` after the mutate.
  static func cascade(_ d: inout AppData, now: Date) -> [MilestoneRules.Change] {
    guard enabled else { return [] }
    return MilestoneRules.cascade(&d, now: now)
  }

  func run() {
    guard Self.enabled, let store else { return }
    var copy = store.data
    let changes = MilestoneRules.cascade(&copy, now: AppClock.now)
    guard !changes.isEmpty else { return }
    let milestones = copy.milestones, goals = copy.goals
    store.mutate(undoable: false) { $0.milestones = milestones; $0.goals = goals }
    announce(changes, store: store, react: false)
  }

  /// Shows "Milestone done · X" / "Goal done · Y" for completions (reopens are silent).
  func announce(_ changes: [MilestoneRules.Change], store: DataStore, react: Bool = true) {
    var ms = [UUID](), gs = [UUID]()
    for c in changes {
      switch c {
      case .completed(let id): ms.append(id)
      case .goalCompleted(let id): gs.append(id)
      case .reopened, .goalReopened: break
      }
    }
    guard !ms.isEmpty || !gs.isEmpty else { return }
    let text: String
    if let g = gs.first.flatMap({ store.goal($0) }) { text = "Goal done · " + g.title }
    else if let m = store.milestones.first(where: { $0.id == ms.first }) {
      text = "Milestone done · " + m.title + (ms.count > 1 ? " +\(ms.count - 1)" : "")
    } else { return }
    if react, let id = gs.first, let goal = store.goal(id) {
      CompletionMoment.show("Goal completed", key: "goal-\(goal.id)", big: true)
    }
    show(ToastInfo(milestones: ms, goals: gs, text: text))
  }

  private func show(_ info: ToastInfo) {
    withAnimation(DS.animation(Theme.Motion.spring)) { toast = info }
    hide?.cancel()
    let item = DispatchWorkItem { [weak self] in withAnimation(DS.animation(Theme.Motion.spring)) { self?.toast = nil } }
    hide = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: item)
  }

  /// Undo: reopen what the toast announced and remember the user declined, so the rule leaves it alone.
  func undo() {
    guard let t = toast, let store else { return }
    let now = AppClock.now
    store.mutate { d in
      for i in d.milestones.indices where t.milestones.contains(d.milestones[i].id) && d.milestones[i].autoCompleted == true {
        d.milestones[i].isDone = false; d.milestones[i].autoCompleted = false; d.milestones[i].updatedAt = now
      }
      for i in d.goals.indices where t.goals.contains(d.goals[i].id) && d.goals[i].autoCompleted == true {
        d.goals[i].completedAt = nil; d.goals[i].autoCompleted = false; d.goals[i].updatedAt = now
      }
      // A reopened milestone also reopens a goal it auto-completed.
      let g = MilestoneRules.autoCompleteGoals(goals: d.goals, milestones: d.milestones, now: now)
      d.goals = g.goals
    }
    withAnimation(DS.animation(Theme.Motion.spring)) { toast = nil }
  }
}

/// Hand edits of milestones and goals, each with the cascade in the same undo step.
@MainActor enum GoalFlow {
  /// Checking a milestone by hand clears the auto flag; unchecking one the rule completed records that the user
  /// declined (`autoCompleted = false`), so the rule doesn't immediately re-complete it.
  static func setMilestone(_ m: Milestone, done: Bool, store: DataStore) {
    var changes: [MilestoneRules.Change] = []
    store.mutate { d in
      changes = CompletionFlow.setMilestoneDone(m.id, done: done, in: &d, now: AppClock.now, cascade: MilestoneAutoCompleter.enabled)
    }
    MilestoneAutoCompleter.shared.announce(changes, store: store)
  }

  /// Completing a goal by hand clears the auto flag; reopening by hand marks it declined so the rule leaves it open.
  static func setGoal(_ g: Goal, done: Bool, store: DataStore) {
    let now = AppClock.now
    store.mutate { d in CompletionFlow.setGoalDone(g.id, done: done, in: &d, now: now) }
    if done, !g.isCompleted, store.goal(g.id)?.isCompleted == true {
      CompletionMoment.show("Goal completed", key: "goal-\(g.id)", big: true)
    }
  }
}

/// Starts the auto-complete watcher and shows its undo toast at the bottom. Apply once near the window root.
struct MilestoneAutoComplete: ViewModifier {
  @EnvironmentObject var store: DataStore
  @ObservedObject var watcher = MilestoneAutoCompleter.shared
  var showsToast = true
  func body(content: Content) -> some View {
    content
      .modifier(CompletionOverlay())
      .onAppear { watcher.attach(store) }
      .overlay(alignment: .bottom) {
        if showsToast, let t = watcher.toast {
          Toast(text: t.text, symbol: t.goals.isEmpty ? "flag" : "target") {
            Button("Undo") { watcher.undo() }
          }
          // Clear the docked plan strip (52 pt) when a plan is pending.
          .padding(.bottom, 24 + (store.pendingChangeSet == nil ? 0 : 52))
        }
      }
  }
}

extension View {
  func milestoneAutoComplete(showsToast: Bool = true) -> some View { modifier(MilestoneAutoComplete(showsToast: showsToast)) }
}

/// Settings row for the auto-complete rule (on by default).
struct MilestoneAutoCompleteToggle: View {
  @AppStorage(MilestoneAutoCompleter.settingKey) var on = true
  /// In Settings it is a standard row (same height, label weight and divider as its neighbours).
  var compact = false
  var body: some View {
    if compact {
      HStack {
        Text("Auto-complete milestones").font(Theme.Font.ui)
        Spacer()
        DSSwitch(isOn: $on)
      }
    } else {
      FormRow("Auto-complete milestones") { DSSwitch(isOn: $on) }
    }
  }
}

// MARK: - +1 for count goals

// MARK: - Tasks with no goal

/// Popover list of this season's goals; picking one links the tasks.
struct GoalPickerList: View {
  let taskIds: [UUID]
  var done: () -> Void = {}
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let goals = store.goals.filter { $0.seasonId == env.displayedSeason?.id || env.displayedSeason == nil }
    VStack(alignment: .leading, spacing: 2) {
      SectionHeader(title: taskIds.count == 1 ? "Link to goal" : "Link \(taskIds.count) tasks").padding(.horizontal, 8).padding(.bottom, 4)
      ForEach(goals) { goal in
        Button {
          store.mutate { d in
            for i in d.tasks.indices where taskIds.contains(d.tasks[i].id) {
              d.tasks[i].goalId = goal.id; d.tasks[i].updatedAt = AppClock.now
            }
          }
          done()
        } label: {
          HStack(spacing: 8) {
            GoalDot(goal: goal)
            Text(goal.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer()
          }
          .padding(.horizontal, 8).frame(height: 28)
        }
        .buttonStyle(RowButtonStyle(radius: 6))
      }
      if goals.isEmpty { Text("No goals yet").font(Theme.Font.body).foregroundStyle(Theme.muted).padding(8) }
    }
    .padding(8).frame(width: 240).doBearAppearance()
  }
}

/// "No goal" chip for task rows (r7b). Click to link the task.
struct NoGoalChip: View {
  let taskId: UUID
  @State private var picking = false
  var body: some View {
    // Passive metadata: plain faint text, still clickable to link a goal.
    Button { picking = true } label: {
      Text("No goal").font(Theme.Font.body).foregroundStyle(Theme.faint).padding(.horizontal, 4).frame(height: 20)
    }
      .buttonStyle(RowButtonStyle(radius: 5))
      .help("Link to a goal")
      .popover(isPresented: $picking, arrowEdge: .bottom) { GoalPickerList(taskIds: [taskId]) { picking = false } }
  }
}

/// Daily sync row: "3 tasks aren't linked to a goal · Assign". Hidden when every open task has a goal.
struct UnlinkedTasksRow: View {
  @EnvironmentObject var store: DataStore
  @State private var picking = false
  var body: some View {
    let ids = store.tasks.filter { !$0.isDone && $0.goalId == nil }.map(\.id)
    if !ids.isEmpty {
      HStack(spacing: 10) {
        Image(systemName: "target").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
        Text("\(ids.count) task\(ids.count == 1 ? " isn’t" : "s aren’t") linked to a goal").font(Theme.Font.ui).foregroundStyle(Theme.ink2)
        Spacer()
        Button("Assign") { picking = true }.buttonStyle(.ds(.secondary, size: .small))
          .popover(isPresented: $picking, arrowEdge: .bottom) { GoalPickerList(taskIds: ids) { picking = false } }
      }
      .padding(.vertical, 8)
    }
  }
}

// MARK: - Weight proposals (reviewed, never applied silently)

struct WeightProposal: Identifiable {
  let id = UUID()
  let goalId: UUID
  var weights: [UUID: Double]
  let byCoach: Bool
}

/// Keep / Edit / Discard review for proposed milestone weights.
struct WeightProposalSheet: View {
  @State var proposal: WeightProposal
  @EnvironmentObject var store: DataStore
  @Environment(\.dismiss) var dismiss
  @State private var editing = false
  var body: some View {
    let marks = MilestoneRules.ordered(store.milestones, goal: proposal.goalId)
    SheetChrome(title: "Suggested weights", width: 440, close: { dismiss() }, draft: true) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(marks) { m in
          FormRow(m.title) {
            HStack(spacing: 6) {
              let now = MilestoneRules.effectiveWeights(marks)[m.id] ?? 0
              Text("\(Int(now.rounded()))%").foregroundStyle(Theme.faint).monospacedDigit()
              Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Theme.faint)
              if editing {
                TextField("", value: Binding(get: { proposal.weights[m.id] ?? 0 }, set: { proposal.weights[m.id] = $0 }), format: .number)
                  .frame(width: 48).fieldWell().multilineTextAlignment(.trailing)
              } else {
                Text("\(Int((proposal.weights[m.id] ?? 0).rounded()))%").font(Theme.Font.uiStrong).monospacedDigit()
              }
            }
          }
        }
      }
    } footer: {
      Button("Discard") { dismiss() }.buttonStyle(.ds(.ghost))
      Spacer()
      Button(editing ? "Done editing" : "Edit") { editing.toggle() }.buttonStyle(.ds(.secondary))
      Button("Keep") {
        store.mutate { d in
          for i in d.milestones.indices where proposal.weights[d.milestones[i].id] != nil {
            d.milestones[i].weight = proposal.weights[d.milestones[i].id]; d.milestones[i].updatedAt = AppClock.now
          }
        }
        dismiss()
      }
      .buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
    }
  }
}

/// One line of coloured text: "12% behind plan". Goals measured another way show their own status word.
struct GoalPaceChip: View {
  let t: Trajectory
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    let own = t.labelOverride != nil || t.isDone || t.headline != nil || t.status == .notStarted
    let text = own ? t.label : t.reason
    Text(text).font(Theme.Font.body).foregroundStyle(GoalMetrics.tone(t).text).lineLimit(1)
      .id(text).transition(.opacity)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: text)
  }
}
