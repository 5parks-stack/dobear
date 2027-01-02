import Foundation
import DoBearCore
import DoBearPlanner

/// Coach side of bug 1: a skill that returns nothing, or only no-op ops, must not leave a card or bar behind.
public enum CoachPlanHygiene {
  /// The shared review controls are the only source of an explicit Keep.
  public static func canCommit(_ proposal: ChangeSet, pending: UUID?, kept: Bool, inCoach: Bool) -> Bool {
    if kept { return pending == proposal.id }
    return !inCoach || proposal.source == .user
  }

  public static let nothingToChange = "Nothing to change."

  /// True when an op changes nothing (a move/edit whose block is unchanged, or a remove/add with no block).
  public static func isNoOp(_ op: ChangeOp) -> Bool { ChangeSetHygiene.isNoOp(op) }
  /// The plan without no-op block ops; nil when nothing is left (block ops, rest day or edits).
  public static func effective(_ plan: ChangeSet?) -> ChangeSet? {
    ChangeSetHygiene.effective(plan)
  }
}
