import DoBearCore
import DoBearPlanner
import SwiftUI

/// App-side wiring for the owner's planning decisions (Q2, Q5, Q7, Q9, Q14, Q19). Every schedule change is a
/// `ChangeSet` proposed for review (or applied as one undo step); the rules themselves live in DoBearPlanner.
extension AppEnvironment {
  /// The rest of this week from now, for options that plan "this week".
  var restOfWeek: DateInterval {
    let now = AppClock.now
    let week = calendar.dateInterval(of: .weekOfYear, for: now)!
    return DateInterval(start: now, end: max(now, week.end))
  }

  /// Next calendar week.
  var nextWeekRange: DateInterval {
    let week = calendar.dateInterval(of: .weekOfYear, for: AppClock.now)!
    return calendar.dateInterval(of: .weekOfYear, for: week.end.addingTimeInterval(3600))!
  }

  // MARK: Q5 Not placed

  /// Remembers tasks a plan couldn't place, so they stay visible until they're booked, done or deleted.
  func park(_ ids: [UUID]) {
    guard !ids.isEmpty else { return }
    let current = store.data.notPlaced ?? []
    let added = ids.filter { !current.contains($0) }
    guard !added.isEmpty else { return }
    store.mutate(undoable: false) { $0.notPlaced = current + added }
  }

  /// Not placed work, oldest first.
  var notPlacedItems: [NotPlaced.Item] {
    guard store.data.notPlaced?.isEmpty == false else { return [] }
    let items = NotPlaced.items(parked: store.data.notPlaced ?? [], tasks: store.tasks, blocks: store.blocks,
                                goals: store.goals, milestones: store.milestones, now: AppClock.now, leavePastEventsAlone: store.settings.planner.leavePastEventsAlone)
    return WorkPick.waiting(items, input: input(restOfWeek))
  }

  /// Evening or weekend slots this week for one task (work hours never change).
  func outsideHoursSlots(_ task: TaskItem) -> [DateInterval] {
    NotPlaced.outsideHours(task, input: liveInput(restOfWeek))
  }

  func placeOutsideHours(_ task: TaskItem, at slot: DateInterval) {
    store.propose(NotPlaced.place(task, at: slot, now: AppClock.now))
  }

  func makeRoomOptions(_ task: TaskItem) -> [NotPlaced.RoomOption] {
    NotPlaced.makeRoom(for: task, input: liveInput(restOfWeek), nextWeek: liveInput(nextWeekRange))
  }

  func proposeNextWeek(_ task: TaskItem) {
    guard let result = NotPlaced.nextWeek(task, input: liveInput(nextWeekRange)) else {
      notice = "No free time fits next week"
      return
    }
    store.propose(result.changeSet)
  }

  // MARK: Q9 Split question

  /// Remembers the answer to "Split into 2 parts?" on the task. Keep whole also sets Keep whole; Not placed parks it.
  func answerSplit(_ choice: SplitChoice, taskId: UUID) {
    store.mutate { d in
      guard let i = d.tasks.firstIndex(where: { $0.id == taskId }) else { return }
      d.tasks[i].splitChoice = choice
      if choice == .whole { d.tasks[i].keepWhole = true }
      d.tasks[i].updatedAt = AppClock.now
    }
    if choice == .notPlaced { park([taskId]) }
  }

  // MARK: Q2 Goal blocks without a task

  func linkGoalBlock(_ block: Block, to task: TaskItem) {
    let linked = GoalBlockPrompt.link(block, to: task, now: AppClock.now)
    store.mutate { d in if let i = d.blocks.firstIndex(where: { $0.id == block.id }) { d.blocks[i] = linked } }
    answeredStart(linked)
  }

  /// The person has just said what they are working on, so its start card has nothing left to say. Its files still open.
  private func answeredStart(_ block: Block) {
    mirror([block])
    if store.settings.focus.atTaskStart != .focus, block.start <= AppClock.now { OpenAtStart.shared.fire(block, env: self, startFocus: false) }
  }

  /// Creates a task (title only) under the block's goal and links the block to it.
  func createTaskForGoalBlock(_ block: Block, title: String) {
    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    let task = TaskItem(title: clean, goalId: block.goalId, estimateMinutes: max(5, block.minutes), now: AppClock.now)
    let linked = GoalBlockPrompt.link(block, to: task, now: AppClock.now)
    store.mutate { d in
      d.tasks.append(task)
      if let i = d.blocks.firstIndex(where: { $0.id == block.id }) { d.blocks[i] = linked }
    }
    answeredStart(linked)
  }

  func skipGoalBlockPrompt(_ block: Block) {
    let skipped = GoalBlockPrompt.skip(block, now: AppClock.now)
    store.mutate(undoable: false) { d in if let i = d.blocks.firstIndex(where: { $0.id == block.id }) { d.blocks[i] = skipped } }
  }

  // MARK: Q7 Daily missed-work review

  private var missedSince: Date {
    MissedWork.since(reviewedThrough: store.data.missedReviewedThrough, now: AppClock.now, calendar: calendar)
  }

  /// Rows for the daily review, from the day after the last review until now.
  var missedItems: [MissedWork.Item] { missedItems(since: missedSince) }

  /// The same rows, always with `block`: its day may have been reviewed already.
  func missedItems(with block: Block) -> [MissedWork.Item] {
    missedItems(since: min(missedSince, calendar.startOfDay(for: block.start)))
  }

  private func missedItems(since: Date) -> [MissedWork.Item] {
    let now = AppClock.now
    let range = DateInterval(start: min(since, now), end: calendar.date(byAdding: .day, value: 14, to: now)!)
    return MissedWork.items(input: liveInput(range), since: since)
  }

  /// True when the daily review should show now (end of work hours, or next opening after a closed day).
  var missedReviewDue: Bool {
    let now = AppClock.now
    let since = missedSince
    let input = input(DateInterval(start: min(since, now), end: now.addingTimeInterval(1)))
    let missed = MissedWork.blocks(input: input, since: since), today = currentWorkDay.start
    return MissedWork.isDue(now: now, preferences: store.settings.planner, reviewedThrough: store.data.missedReviewedThrough,
                            auto: store.settings.autoApply.replanMissedAutomatically,
                            hasMissed: !missed.isEmpty, missedEarlier: missed.contains { $0.start < today }, calendar: calendar)
  }

  /// Closes the review for every day up to today (or yesterday when work hours are still running).
  func finishMissedReview() {
    let p = store.settings.planner, now = AppClock.now
    let today = p.anchorDay(containing: now, calendar: calendar)
    let end = p.hours(on: today, calendar: calendar).window(on: today, calendar: calendar).end
    let through = now >= end ? today : calendar.date(byAdding: .day, value: -1, to: today)!
    store.mutate(undoable: false) { $0.missedReviewedThrough = through }
  }

  func moveMissed(_ block: Block, to slot: DateInterval, reason: String) {
    accept(MissedWork.move(block, to: slot, reason: reason, now: AppClock.now))
  }

  func parkMissed(_ block: Block) {
    accept(MissedWork.park(block, now: AppClock.now))
    if let id = block.taskId { park([id]) }
  }

  // MARK: Q19 Goal at risk

  func recoveryContext(_ goal: Goal) -> GoalRecovery.Context {
    let range = restOfWeek
    // Time is only ever borrowed from goals with work booked in these days: past seasons' goals need no pace.
    var needed = Set(store.blocks(in: range).compactMap(\.goalId))
    needed.insert(goal.id)
    let paces = store.goals.filter { needed.contains($0.id) }.map { ($0.id, trajectory($0)) }
    return GoalRecovery.Context(goal: goal, goals: store.goals, trajectories: Dictionary(uniqueKeysWithValues: paces),
                                milestones: store.milestones, input: liveInput(range))
  }
}
