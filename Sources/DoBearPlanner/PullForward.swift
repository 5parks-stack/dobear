import Foundation
import DoBearCore

/// Today with nothing left to schedule: the next free gap, and the task from later this week that could fill it.
public enum PullForward {
    /// A gap shorter than this is not worth offering.
    public static let shortest: TimeInterval = 15 * 60

    /// The next stretch of free time in `day`, by the planner's own rules (hours, meals, buffers, freeze horizon).
    public static func nextFree(input: PlanningInput, day: DateInterval) -> DateInterval? {
        var today = input
        today.interval = day
        return FreeTime.intervals(input: today).first { $0.duration >= shortest }
    }

    /// Moves the next movable task block from later this week to the start of `gap`; nil when none fits.
    /// Pinned blocks, reservations, habits, routines, Top Things and tasks that aren't ready stay put.
    public static func proposal(input: PlanningInput, day: DateInterval, gap: DateInterval) -> ChangeSet? {
        let cal = input.calendar, rules = input.eligibility
        guard let week = cal.dateInterval(of: .weekOfYear, for: day.start) else { return nil }
        var seen = Set<UUID>()
        let later = input.blocks
            .filter { !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation && $0.start >= day.end && $0.start < week.end }
            .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
            // Only a task's first block moves, so its parts keep their order.
            .filter { $0.taskId.map { seen.insert($0).inserted } ?? false }
        let next = later.first { block in
            guard !block.isPinned, block.duration > 0, block.duration <= gap.duration,
                  let task = block.taskId.flatMap({ rules.byId[$0] }), task.habitId == nil, task.routine == nil,
                  task.topThingDay.map({ !cal.isDate($0, inSameDayAs: block.start) }) ?? true
            else { return false }
            if input.preferences.savedRules != nil {
                var today = input
                today.interval = day
                let end = gap.start.addingTimeInterval(block.duration)
                guard FreeTime.intervals(for: task, input: today).contains(where: { $0.start <= gap.start && end <= $0.end }) else { return false }
            }
            return rules.suggestable(task, allowScheduled: true)
        }
        guard let next else { return nil }
        var moved = next
        moved.start = gap.start
        moved.end = gap.start.addingTimeInterval(next.duration)
        return ChangeSet(source: .rule, title: "Pull \(next.title) forward",
                         ops: [.init(kind: .move, before: next, after: moved, reason: "Free time today")])
    }
}
