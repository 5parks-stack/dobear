import DoBearCore
import DoBearPlanner
import SwiftUI

/// One function per user action. Every surface (Tasks, Today, Calendar, Focus, menus, multi-select) calls these, so
/// a tick does the same thing wherever it happens: the rules, the linked task or blocks, the milestone and goal
/// cascade, credited time, the calendar mirror, one undo step, and the same chime, toast and celebration.
@MainActor enum Actions {
  /// Complete or reopen a task (and its either/or group and linked blocks).
  static func setDone(_ done: Bool, task: TaskItem, store: DataStore) { TaskFlow.setDone(done, task: task, store: store) }
  /// Tick or untick a task (the checkbox).
  static func toggle(_ task: TaskItem, store: DataStore) { TaskFlow.toggle(task, store: store) }
  /// Check or uncheck a milestone by hand (cascade to the goal in the same undo step).
  static func setMilestone(_ m: Milestone, done: Bool, store: DataStore) { GoalFlow.setMilestone(m, done: done, store: store) }
  /// Complete or reopen a goal by hand.
  static func setGoal(_ g: Goal, done: Bool, store: DataStore) { GoalFlow.setGoal(g, done: done, store: store) }
  /// Check a habit for today (or clear it when already met).
  static func toggleHabitToday(_ habit: Habit, env: AppEnvironment) { env.toggleHabitToday(habit) }

  /// Complete or reopen one part of a task.
  static func setPartDone(_ done: Bool, taskId: UUID, partId: UUID, store: DataStore) {
    TaskFlow.setPartDone(done, taskId: taskId, partId: partId, store: store)
  }

  /// Complete or reopen a calendar block. A block for a part completes that part. Completing with no focus
  /// recorded credits the planned time (shown as credited, never as focus). Completing an already-done block,
  /// or reopening an open one, does nothing, so old work is never re-dated to now.
  static func setDone(_ done: Bool, block: Block, env: AppEnvironment) {
    let store = env.store
    let current = store.block(block.id) ?? block
    if let taskId = current.taskId, let partId = current.subtaskId,
       let task = store.task(taskId), !task.isDeleted, task.subtasks.contains(where: { $0.id == partId }) {
      setPartDone(done, taskId: taskId, partId: partId, store: store)
      env.mirror([])
      return
    }
    guard (current.completedAt != nil) != done else { return }
    var cascade: [MilestoneRules.Change] = []
    withAnimation(DS.animation(Theme.Motion.list)) {
      store.mutate { data in
        cascade = CompletionFlow.setBlockDone(current.id, done: done, in: &data, now: AppClock.now, cascade: MilestoneAutoCompleter.enabled)
      }
    }
    env.mirror([])
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
  }

  /// Complete several blocks at once (calendar multi-select): one step each, one chime.
  static func setDone(_ done: Bool, blocks: [Block], env: AppEnvironment) {
    for b in blocks { setDone(done, block: b, env: env) }
  }
}
