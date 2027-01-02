import Combine
import Foundation
import DoBearCore
import DoBearPlanner

/// Records goal history: a status entry when a goal's trajectory status changes (deduped against its last entry)
/// and one entry per completed milestone. Runs on launch, a few seconds after edits settle, and hourly
/// (so day-to-day pace changes are caught). Writes are not undo steps.
@MainActor final class GoalHistoryRecorder {
  static let shared = GoalHistoryRecorder()
  private weak var env: AppEnvironment?
  private var observer: AnyCancellable?
  private var timer: AnyCancellable?

  func attach(_ env: AppEnvironment) {
    guard self.env !== env else { return }
    self.env = env
    observer = env.store.$data
      .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
      .sink { [weak self] _ in self?.run() }
    timer = Timer.publish(every: 3600, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.run() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.run() }
  }

  /// Observations for goals in a season that's under way (support areas skipped).
  static func observations(env: AppEnvironment, now: Date) -> [GoalHistory.Observation] {
    let store = env.store
    return store.goals.compactMap { goal in
      guard !goal.isSupportArea,
        let season = store.data.seasons.first(where: { $0.id == goal.seasonId && !$0.isDeleted }),
        season.start <= now, now < season.end
      else { return nil }
      let t = env.trajectory(goal)
      let detail = GoalHistory.detail(
        goal: goal, milestones: store.milestones, progress: t.progressFraction, totalHours: t.totalHours,
        daysLeft: GoalHistory.daysLeft(goal: goal, season: season, today: now, calendar: env.calendar))
      return GoalHistory.Observation(goalId: goal.id, status: GoalHistoryStatus(t.status, isDone: t.isDone), detail: detail)
    }
  }

  func run() {
    guard let env else { return }
    let now = AppClock.now
    let observations = Self.observations(env: env, now: now)
    // Check on a copy first so a no-op never re-publishes the store.
    var copy = env.store.data
    GoalHistory.record(observations, into: &copy, now: now)
    guard copy.goalHistory != env.store.data.goalHistory else { return }
    let history = copy.goalHistory
    env.store.mutate(undoable: false) { $0.goalHistory = history }
  }
}
