import Foundation
import DoBearCore

/// Q11 offline rule: some goals can't be done in one go. Habits, routines and goals with a weekly session target
/// (a workout goal with 3 sessions a week) are always spread across days, never grouped back to back, whatever the
/// work style. "Finish one thing first" groups only the other goals.
public enum SpreadRule {
    /// Goals whose work is spread over days: sessions a week set on the goal, a live habit linked to it, or a live
    /// routine or habit task under it.
    public static func goals(_ goals: [Goal], tasks: [TaskItem], habits: [Habit]) -> Set<UUID> {
        var ids = Set(habits.filter { !$0.isDeleted && !$0.archived }.compactMap(\.goalId))
        ids.formUnion(goals.filter { !$0.isDeleted && ($0.weekRhythm?.sessions ?? 0) > 0 }.map(\.id))
        for t in tasks where !t.isDeleted && (t.routine != nil || t.habitId != nil) {
            if let g = t.goalId { ids.insert(g) }
        }
        return ids
    }

    /// The rule in plain words, for the Coach's planning instructions.
    public static let instruction = "Goals that are habits, routines or have a weekly session target are spread across days, "
        + "never booked back to back, whatever the work style."
}
