import DoBearCore
import SwiftUI

/// Opens "I’m stuck" for a task from elsewhere (the "keeps slipping" nudge): Tasks with the task in the inspector and
/// its stuck popover open.
@MainActor final class StuckRequest: ObservableObject {
  static let shared = StuckRequest()
  @Published var taskID: UUID?
  func open(_ id: UUID, env: AppEnvironment) {
    env.go(.tasks)
    taskID = id
    // After the screen switch, which clears the inspector.
    DispatchQueue.main.async { Workspace.shared.inspectedTask = id }
  }
}

/// "Break down with Coach": one bigger task becomes a few in order, each with a time, for review.
@MainActor enum CoachBreakdown {
  static let question = "Break the task I selected into smaller tasks and put them on my calendar."

  /// Open work the Coach may see and that can be split. Hidden, like the other Coach actions, when Coach is off.
  static func offered(_ t: TaskItem, _ store: DataStore) -> Bool {
    let ai = store.settings.ai
    guard ai.enabled, !t.isDone, t.routine == nil, !t.isPrivate, TaskRules.status(t, now: AppClock.now) != .waiting,
          Set(t.tags.map { $0.lowercased() }).isDisjoint(with: ai.privateTags.map { $0.lowercased() }) else { return false }
    if let id = t.goalId, ai.privateGoalIds.contains(id) || store.goal(id)?.isPrivate == true { return false }
    return SplitPolicy.canSplitTask(t, blocks: store.blocks, milestones: store.milestones, now: AppClock.now)
  }

  /// For "/break-down-task": the longest open tasks, or any that match the words typed.
  static func biggest(_ store: DataStore, named words: String = "") -> [TaskItem] {
    guard store.settings.ai.enabled else { return [] }
    let long = store.tasks.filter { !$0.isDone && (words.isEmpty ? $0.estimateMinutes >= 60 : $0.title.localizedCaseInsensitiveContains(words)) }
      .sorted { ($0.estimateMinutes, $1.title) > ($1.estimateMinutes, $0.title) }
    return Array(long.lazy.filter { offered($0, store) }.prefix(10))
  }
}

struct BreakDownButton: View {
  let task: TaskItem
  @EnvironmentObject private var env: AppEnvironment
  @EnvironmentObject private var store: DataStore
  var body: some View {
    if CoachBreakdown.offered(task, store) {
      Button("Break down with Coach") {
        CoachProactive.shared.pendingBreakdown = task.id
        env.go(.coach)
      }
    }
  }
}

struct TaskUnblockView: View {
  /// "The task feels too big" reads as "the task feels too big" mid-sentence; "I skip…" and acronyms stay.
  static func lowerFirst(_ s: String) -> String {
    guard let f = s.first, s.dropFirst().first?.isLowercase == true else { return s }
    return f.lowercased() + s.dropFirst()
  }
  let task: TaskItem
  @EnvironmentObject private var env: AppEnvironment
  @EnvironmentObject private var store: DataStore
  @State private var cause = Cause.unclear

  private enum Cause: String, CaseIterable {
    case unclear = "Unclear"
    case scary = "Scary"
    case lowEnergy = "No energy"

    var steps: [String] {
      switch self {
      case .unclear: ["Write one line: it’s done when…", "List the first two actions and pick one."]
      case .scary: ["Write a rough first draft.", "Do 5 min."]
      case .lowEnergy: ["Do 5 min.", "Set up the files or materials for next time."]
      }
    }
  }

  /// The goal's own if–then plans (every trigger, including "Whenever I notice it").
  private var plans: [GoalObstacle] {
    (store.goal(task.goalId)?.obstacles ?? []).filter { !$0.plan.trimmingCharacters(in: .whitespaces).isEmpty }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !plans.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("Your if–then plans").font(Theme.Font.uiStrong)
          ForEach(plans) { p in
            Text(p.obstacle.isEmpty ? p.plan : "If \(Self.lowerFirst(p.obstacle)), then \(Self.lowerFirst(p.plan))")
              .font(Theme.Font.body).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
          }
        }
        Hairline()
      }
      Text("What’s getting in the way?").font(Theme.Font.uiStrong)
      SegmentedPills(values: Cause.allCases, selection: $cause) { $0.rawValue }
      ForEach(cause.steps, id: \.self) { step in
        Button {
          store.mutate { data in
            guard let index = data.tasks.firstIndex(where: { $0.id == task.id && !$0.isDeleted && !$0.isDone }),
                  !data.tasks[index].subtasks.contains(where: { $0.title == step }) else { return }
            data.tasks[index].subtasks.append(Subtask(title: step))
            data.tasks[index].updatedAt = AppClock.now
          }
        } label: { Label(step, systemImage: task.subtasks.contains { $0.title == step } ? "checkmark" : "plus") }
          .buttonStyle(.ds(.secondary, size: .small)).disabled(task.subtasks.contains { $0.title == step })
      }
      HStack(spacing: 8) {
        if cause == .lowEnergy {
          Button { startFive() } label: { Label("Start 5 min", systemImage: "play.fill").labelStyle(.titleAndIcon) }
            .buttonStyle(.ds(.secondary, size: .small))
        }
        if store.settings.ai.enabled {
          Button("Suggest steps with Coach") {
            CoachProactive.shared.pendingTaskUnblock = .init(taskID: task.id, cause: cause.rawValue)
            env.go(.coach)
          }.buttonStyle(.ds(.secondary, size: .small))
        }
      }
    }.padding(16).frame(width: 360, alignment: .leading)
  }

  private func startFive() {
    let now = AppClock.now
    env.startFocus(block: Block(title: task.title, taskId: task.id, goalId: task.goalId, start: now,
                                end: now.addingTimeInterval(5 * 60)))
  }
}

struct TaskBlockingEditor: View {
  let rule: TaskBlockingRule?
  let presets: [BlockPreset]
  let save: (TaskBlockingRule?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      BlockListPicker(label: "Block list", selection: Binding(
        get: { presets.contains(where: { $0.id == rule?.presetID }) ? rule?.presetID : nil },
        set: { id in save(id.map { TaskBlockingRule(presetID: $0, period: rule?.period ?? .scheduled) }) }
      ), presets: presets, width: 210)
      if let rule, presets.contains(where: { $0.id == rule.presetID }) {
        Picker("Block until", selection: Binding(
          get: { rule.period },
          set: { save(TaskBlockingRule(presetID: rule.presetID, period: $0)) }
        )) {
          Text("During scheduled blocks").tag(TaskBlockingPeriod.scheduled)
          Text("Until task is done").tag(TaskBlockingPeriod.untilDone)
        }.accessibilityLabel("Block until").dsMenu(width: 210)
      }
    }
  }
}
