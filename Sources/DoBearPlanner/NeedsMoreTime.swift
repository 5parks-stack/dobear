import Foundation
import DoBearCore

/// Round 2: right-click "Needs more time" on a task or its block. Books the extra time as a new block of the same task
/// in the next free slot (earliest gap from now that holds it whole, within `Planner.replanSpillDays`), and extends the
/// task's allocation by that much (`TimeCredit.extending`): a done task reopens, the time already done stays credited.
public enum NeedsMoreTime {
    /// Menu presets in minutes (plus "Custom…").
    public static let presets = [15, 30, 60, 120]

    public struct Plan {
        /// One `add` op (source `.user`, so the block keeps exactly the asked length). Nil when no slot fits.
        public let changeSet: ChangeSet?
        /// The task with its new allocation (reopened when it was done).
        public let task: TaskItem
    }

    /// Whether the menu item applies: a live task that isn't a habit occurrence or an either/or member skipped by a sibling.
    public static func applies(to t: TaskItem) -> Bool { !t.isDeleted && t.habitId == nil && t.skippedFor == nil }

    /// `input.interval` is ignored: the search runs from `input.now` over the spill horizon.
    public static func plan(task: TaskItem, minutes: Int, input: PlanningInput, spillDays: Int = Planner.replanSpillDays) -> Plan? {
        guard applies(to: task), minutes > 0 else { return nil }
        let updated = TimeCredit.extending(task, by: minutes, blocks: input.blocks, sessions: input.sessions)
        let need = Double(minutes) * 60
        var search = input
        let end = input.calendar.date(byAdding: .day, value: max(1, spillDays), to: input.now) ?? input.now.addingTimeInterval(86_400 * 14)
        search.interval = .init(start: input.now, end: end)
        search.preferences.freezeHorizonMinutes = 0
        func roundUp(_ d: Date) -> Date {
            let step = 300.0, t = d.timeIntervalSinceReferenceDate
            return Date(timeIntervalSinceReferenceDate: (t / step).rounded(.up) * step)
        }
        let start = (FreeTime.intervals(for: updated, input: search) + ProtectedWindows.gaps(for: updated, input: search)).compactMap { g -> Date? in
            let s = roundUp(g.start)
            if s.addingTimeInterval(need) <= g.end { return s }
            return g.start.addingTimeInterval(need) <= g.end ? g.start : nil
        }.min()
        guard let start else { return Plan(changeSet: nil, task: updated) }
        var block = Block(title: task.title, taskId: task.id, goalId: task.goalId, kind: .task,
                          start: start, end: start.addingTimeInterval(need), now: input.now)
        if updated.subtasks.count > task.subtasks.count, let part = updated.subtasks.last {
            TaskParts.link(&block, to: part, of: updated)
        }
        let label = TimeFormat.duration(minutes: minutes)
        var op = ChangeOp(kind: .add, before: nil, after: block, reason: "Needs more time · " + label)
        op.resizeAllowed = true
        let cs = ChangeSet(source: .user, title: "Needs more time", summary: label + " more for " + task.title, ops: [op],
                           createdAt: input.now)
        return Plan(changeSet: cs, task: updated)
    }
}
