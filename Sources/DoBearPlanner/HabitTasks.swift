import Foundation
import DoBearCore

/// Habits as recurring tasks (round 7c). Pure and deterministic: the same inputs always give the same tasks,
/// with ids derived from (habit, day), so running it twice never creates duplicates.
public enum HabitTasks {
    /// Tasks to create for `today`.
    /// - daily / specific weekdays: one task dated today, when today is scheduled and not a rest day.
    /// - N× per week: up to N undated-by-day tasks for the current week (due on the week's last day), less the
    ///   ones already generated this week (done, open or deleted).
    /// Already-generated tasks (even deleted ones) are never recreated. A habit already met today gets none.
    public static func plan(habits: [Habit], tasks: [TaskItem], today: Date, calendar cal: Calendar,
                            now: Date = Date(), restDays: Set<Date>? = nil) -> [TaskItem] {
        let day = cal.startOfDay(for: today)
        // No habit tasks are generated on a rest day (any schedule).
        if restDays?.contains(where: { cal.isDate($0, inSameDayAs: day) }) == true { return [] }
        guard let week = cal.dateInterval(of: .weekOfYear, for: day) else { return [] }
        let lastDay = cal.date(byAdding: .day, value: -1, to: week.end).map(cal.startOfDay) ?? day
        let existingIds = Set(tasks.map(\.id))
        var byHabit: [UUID: [TaskItem]] = [:]
        for t in tasks { if let h = t.habitId { byHabit[h, default: []].append(t) } }
        var out: [TaskItem] = []
        for habit in habits where !habit.isDeleted && !habit.archived {
            let mine = byHabit[habit.id] ?? []
            func make(_ key: Date, slot: Int, due: Date) -> TaskItem? {
                let id = taskId(habit: habit.id, day: key, slot: slot, calendar: cal)
                guard !existingIds.contains(id) else { return nil }
                var t = TaskItem(id: id, title: habit.title, goalId: habit.goalId,
                                 estimateMinutes: habit.sessionMinutes,
                                 dueDate: due, now: now)
                t.habitId = habit.id
                t.areaId = habit.areaId
                return t
            }
            switch habit.schedule {
            case .daily, .weekdays:
                guard HabitStats.isDue(habit, on: day, calendar: cal), !habit.skips.contains(day) else { continue }
                guard !HabitStats.isMet(habit, value: habit.completions[day] ?? 0) else { continue }
                guard !mine.contains(where: { $0.dueDate.map { cal.isDate($0, inSameDayAs: day) } == true }) else { continue }
                if let t = make(day, slot: 0, due: day) { out.append(t) }
            case .timesPerWeek:
                let n = max(0, min(7, habit.timesPerWeek))
                let thisWeek = mine.filter { $0.dueDate.map(week.includes) == true }
                var slot = 0
                var have = thisWeek.count
                while have < n && slot < 7 {
                    if let t = make(week.start, slot: slot, due: lastDay) { out.append(t); have += 1 }
                    slot += 1
                }
            }
        }
        return out
    }

    /// Deterministic id for (habit, day, slot): the habit's UUID bytes mixed with the day ordinal and slot.
    public static func taskId(habit: UUID, day: Date, slot: Int, calendar cal: Calendar) -> UUID {
        let c = cal.dateComponents([.year, .month, .day], from: day)
        let key = UInt32((c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0))
        var b = habit.uuid
        // Fixed marker so generated ids never collide with the habit's own id, then the day and slot.
        b.0 ^= 0x7C
        b.8 ^= UInt8(truncatingIfNeeded: slot)
        b.12 ^= UInt8(truncatingIfNeeded: key >> 24); b.13 ^= UInt8(truncatingIfNeeded: key >> 16)
        b.14 ^= UInt8(truncatingIfNeeded: key >> 8); b.15 ^= UInt8(truncatingIfNeeded: key)
        return UUID(uuid: b)
    }

    /// Inbox view of `tasks`: a habit shows at most one open instance (earliest due), and none when that habit
    /// already has a block on `day` (the schedule shows it). Non-habit tasks pass through in order.
    /// `allTasks` resolves which habit a block belongs to.
    public static func inbox(_ tasks: [TaskItem], allTasks: [TaskItem], blocks: [Block], day: DateInterval) -> [TaskItem] {
        var habitOf: [UUID: UUID] = [:]
        for t in allTasks { if let h = t.habitId { habitOf[t.id] = h } }
        let scheduledToday = Set(blocks.filter { !$0.isDeleted && $0.start < day.end && $0.end > day.start }
            .compactMap { $0.taskId.flatMap { habitOf[$0] } })
        var pick: [UUID: TaskItem] = [:]
        for t in tasks {
            guard let h = t.habitId, !scheduledToday.contains(h) else { continue }
            if let cur = pick[h], (cur.dueDate ?? .distantFuture) <= (t.dueDate ?? .distantFuture) { continue }
            pick[h] = t
        }
        return tasks.filter { t in t.habitId.map { pick[$0]?.id == t.id } ?? true }
    }

    /// Habit values credited by completed generated tasks: the task's due day for daily/weekday habits,
    /// the completion day for N× per week. Minutes habits get the task estimate, others 1.
    public static func credits(habit: Habit, tasks: [TaskItem], calendar cal: Calendar, preferences: PlannerPreferences? = nil) -> [Date: Double] {
        var out: [Date: Double] = [:]
        for t in tasks where t.habitId == habit.id && !t.isDeleted {
            guard let done = t.completedAt else { continue }
            let doneDay = preferences?.anchorDay(containing: done, calendar: cal) ?? done
            let day = habit.schedule == .timesPerWeek ? doneDay : (t.dueDate ?? doneDay)
            out[cal.startOfDay(for: day), default: 0] += habit.target == .minutes ? Double(t.estimateMinutes) : 1
        }
        return out
    }
}

/// Keeps proposal bars honest: drops ops that would change nothing.
public enum ChangeSetHygiene {
    public static func isNoOp(_ op: ChangeOp) -> Bool {
        switch op.kind {
        case .add: return op.after == nil
        case .remove: return op.before == nil
        case .move, .edit:
            guard let a = op.after, let b = op.before else { return true }
            return a.start == b.start && a.end == b.end && a.title == b.title && a.kind == b.kind && a.completedAt == b.completedAt
                && a.isPinned == b.isPinned && a.goalId == b.goalId && a.taskId == b.taskId
        }
    }
    /// The change set without no-op ops; nil when nothing is left to change (block ops, a rest day or edits).
    public static func effective(_ cs: ChangeSet?) -> ChangeSet? {
        guard var cs else { return nil }
        cs.ops = cs.ops.filter { !isNoOp($0) }
        if cs.edits?.isEmpty == true { cs.edits = nil }
        // Edits to tasks (delete, rename, due dates…) are changes too, and a rest-day set still marks the day.
        return cs.isEmpty ? nil : cs
    }
}
