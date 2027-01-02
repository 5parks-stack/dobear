import Foundation
import DoBearCore

/// The coach bear's expression. One pure mapping from what the coach is doing to how it looks, so every
/// surface agrees: warm when reviewing, focused when pushing on something that keeps getting put off,
/// alert when something new needs a look (a fresh proposal, a late start, the coach thinking).
public enum CoachMood: String, CaseIterable, Sendable {
  case alert, warm, focused
}

/// Where the coach mark is shown, for surfaces that are not a single nudge.
public enum CoachMoodContext: String, CaseIterable, Sendable {
  // Reviewing
  case planReview, changeReview, dailyReview, weeklyReview, applied, chatIdle, coachButton, coachHeader
  // Something new
  case proposalReady, lateStart, notificationsOff, thinking
  // Pushing on put-off work
  case topThingNotStarted, goalAtRisk
}

extension CoachMood {
  /// Moves at or above this count mean the owner keeps putting the work off.
  public static let putOffMoves = 3

  public static func `for`(context: CoachMoodContext) -> CoachMood {
    switch context {
    case .planReview, .changeReview, .dailyReview, .weeklyReview, .applied, .chatIdle, .coachButton, .coachHeader:
      return .warm
    case .proposalReady, .lateStart, .notificationsOff, .thinking:
      return .alert
    case .topThingNotStarted, .goalAtRisk:
      return .focused
    }
  }

  /// The coach wears headphones only while an AI request is in flight.
  public static func headphones(for context: CoachMoodContext) -> Bool { context == .thinking }

  /// `moves` is how often the nudge's task or block has been moved already.
  public static func `for`(nudge kind: NudgeKind, moves: Int) -> CoachMood {
    if moves >= putOffMoves { return .focused }
    switch kind {
    case .overdueTask, .repeatedReschedules, .goalBehind, .untouchedTopThing:
      return .focused
    case .missedBlock:
      // A block that was already rescheduled once and missed again is being put off.
      return moves > 0 ? .focused : .alert
    case .lateStart, .overrunBlock, .overbookedDay, .meetingWithoutPrep:
      return .alert
    case .noDailySync, .streakRisk, .ifThenPlan, .missedHabit, .lightDay:
      return .warm
    }
  }

  /// Mood for a nudge, reading move counts from the data (the task's blocks or the block itself).
  public static func `for`(nudge: Nudge, data: AppData) -> CoachMood {
    let moves = data.blocks
      .filter { !$0.isDeleted && (($0.id == nudge.blockID && nudge.blockID != nil) || (nudge.taskID != nil && $0.taskId == nudge.taskID)) }
      .map { $0.moveCount ?? 0 }.max() ?? 0
    return .for(nudge: nudge.kind, moves: moves)
  }
}
