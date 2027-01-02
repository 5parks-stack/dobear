import Foundation
import DoBearCore

/// Days the owner has just emptied by hand. Their tasks are still on the list, so Replan can offer them new time.
public enum ClearedDays {
    /// Upcoming blocks taken off in the latest clear-out (within the last day), from days that now hold no open work. A day that kept some of its work
    /// was made lighter on purpose, so its blocks are left alone.
    public static func blocks(_ data: AppData, now: Date, calendar: Calendar) -> [Block] {
        let live = data.blocks.filter { !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation }
        let booked = Set(live.compactMap(\.taskId))
        let open = Set(data.tasks.filter { !$0.isDeleted && !$0.isDone && $0.habitId == nil }.map(\.id))
        let busy = Set(live.filter { $0.end > now }.map { calendar.startOfDay(for: $0.start) })
        let today = calendar.startOfDay(for: now)
        // Long-overdue errands were on their way out anyway.
        let stale = Set(data.tasks.filter { t in t.goalId == nil && t.dueDate.map { $0 < now.addingTimeInterval(-7 * 86_400) } ?? false }.map(\.id))
        var seen = Set<UUID>()
        let off = data.blocks.filter { b in
            guard let off = b.deletedAt, off > now.addingTimeInterval(-86_400), b.end > off, b.completedAt == nil, !b.kind.isReservation,
                  b.start >= today, b.start < now.addingTimeInterval(7 * 86_400),
                  let id = b.taskId, open.contains(id), !stale.contains(id), !booked.contains(id) else { return false }
            return !busy.contains(calendar.startOfDay(for: b.start))
        }
        // One clear-out: earlier ones, such as last night's, were another decision.
        let latest = off.compactMap(\.deletedAt).max() ?? now
        return off.filter { $0.deletedAt! > latest.addingTimeInterval(-3600) }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }.filter { seen.insert($0.taskId!).inserted }
    }
}

extension PlannerService {
    /// New time for cleared blocks, by Replan's own rules: due work first, steps in order, no day overfilled.
    public func replace(cleared: [Block]) -> PlanResult {
        guard let last = cleared.map(\.start).max() else { return plan(.today, .replan) }
        // Seen as missed in the last days, in the order they had.
        let start = interval(.today).start
        let back = -(calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: last).day! + 1)
        let ghosts = cleared.map { b -> Block in
            var g = b
            g.deletedAt = nil
            g.start = calendar.date(byAdding: .day, value: back, to: b.start)!
            g.end = g.start.addingTimeInterval(b.duration)
            return g
        }
        let ids = Set(ghosts.map(\.id))
        let service = PlannerService(preferences: preferences, calendar: calendar, now: now) { range in
            var s = self.input(range)
            s.blocks = s.blocks.filter { !ids.contains($0.id) } + ghosts
            return s
        }
        let result = service.plan(.today, .replan)
        var changes = result.changeSet
        changes.title = "Replan cleared days"
        changes.ops = changes.ops.compactMap { op in
            guard let old = op.before, ids.contains(old.id) else { return op }
            guard let to = op.after else { return nil }
            var new = Block(title: to.title, taskId: to.taskId, goalId: to.goalId, kind: to.kind, start: to.start, end: to.end, now: now)
            new.subtaskId = to.subtaskId
            var add = ChangeOp(kind: .add, before: nil, after: new, reason: "You cleared this")
            add.resizeAllowed = op.resizeAllowed
            return add
        }
        return PlanResult(changeSet: changes, infeasible: result.infeasible)
    }
}
