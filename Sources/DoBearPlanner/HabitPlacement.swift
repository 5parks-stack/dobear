import Foundation
import DoBearCore

/// Owner rule for habit-backed tasks (`TaskItem.habitId`): a habit gets at most one block per work day, only on
/// days from today up to the task's due day (a daily habit's task: its own day; N× per week: any day of the week,
/// spread across distinct days), placed at the habit's reminder time when it has one.
struct HabitPlacement {
    let calendar: Calendar
    let preferences: PlannerPreferences
    let habitOf: [UUID: UUID]
    let tasks: [UUID: TaskItem]
    let reminder: [UUID: Int]
    /// Habit id → work days (anchor dates) that already hold one of its blocks.
    private(set) var days: [UUID: Set<Date>] = [:]

    init(_ input: PlanningInput, blocks: [Block]) {
        calendar = input.calendar
        preferences = input.preferences
        var habitOf: [UUID: UUID] = [:], tasks: [UUID: TaskItem] = [:]
        for t in input.tasks where !t.isDeleted { if let h = t.habitId { habitOf[t.id] = h; tasks[t.id] = t } }
        self.habitOf = habitOf
        self.tasks = tasks
        var reminder: [UUID: Int] = [:]
        for h in input.habits where !h.isDeleted { if let m = h.reminderMinute { reminder[h.id] = m } }
        self.reminder = reminder
        for b in blocks where !b.isDeleted && !b.kind.isReservation {
            if let id = b.taskId, let h = habitOf[id] { days[h, default: []].insert(anchor(b.start)) }
        }
    }

    func anchor(_ date: Date) -> Date { preferences.anchorDay(containing: date, calendar: calendar) }
    func habit(of taskId: UUID?) -> UUID? { taskId.flatMap { habitOf[$0] } }

    /// The task's last allowed work day (its due day), if any.
    func lastDay(_ taskId: UUID) -> Date? { tasks[taskId]?.dueDate.map { calendar.startOfDay(for: $0) } }

    /// True when a habit task may start at `start`: a day up to its due day with no other block of the habit.
    func allows(_ taskId: UUID, at start: Date) -> Bool {
        guard let h = habitOf[taskId] else { return true }
        let day = anchor(start)
        if let last = lastDay(taskId), day > last { return false }
        return !(days[h]?.contains(day) ?? false)
    }

    /// A habit task whose due day has passed is stale (a missed daily occurrence): it is never scheduled later.
    func isStale(_ taskId: UUID, now: Date) -> Bool {
        guard habitOf[taskId] != nil, let last = lastDay(taskId) else { return false }
        return last < anchor(now)
    }

    mutating func record(_ taskId: UUID?, at start: Date) {
        guard let h = habit(of: taskId) else { return }
        days[h, default: []].insert(anchor(start))
    }

    mutating func forget(_ block: Block, remaining: [Block]) {
        guard let h = habit(of: block.taskId) else { return }
        let day = anchor(block.start)
        let still = remaining.contains { $0.id != block.id && !$0.isDeleted && !$0.kind.isReservation && habit(of: $0.taskId) == h && anchor($0.start) == day }
        if !still { days[h]?.remove(day) }
    }

    /// Existing extra blocks of one habit on one work day (the first one that day is kept; done or pinned ones stay).
    func duplicates(in blocks: [Block], interval: DateInterval, now: Date) -> [Block] {
        var groups: [String: [Block]] = [:]
        for b in blocks where !b.isDeleted && !b.kind.isReservation && interval.includes(b.start) {
            guard let h = habit(of: b.taskId) else { continue }
            groups["\(h)|\(anchor(b.start).timeIntervalSinceReferenceDate)", default: []].append(b)
        }
        var out: [Block] = []
        for (_, group) in groups where group.count > 1 {
            let ordered = group.sorted {
                let a = ($0.completedAt != nil || $0.isPinned || $0.start < now), b = ($1.completedAt != nil || $1.isPinned || $1.start < now)
                if a != b { return a }
                return ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString)
            }
            out += ordered.dropFirst().filter { $0.completedAt == nil && !$0.isPinned && $0.start >= now }
        }
        return out.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }

    /// Free time a habit task may use (allowed days only, each gap long enough for `minutes`).
    func free(_ taskId: UUID, _ free: [DateInterval], minutes: Int) -> [DateInterval] {
        let need = Double(minutes) * 60
        return free.filter { $0.duration >= need && allows(taskId, at: $0.start) && allows(taskId, at: $0.end.addingTimeInterval(-need)) }
    }

    /// One whole slot at the habit's reminder time (closest on the earliest allowed day); nil without a reminder.
    func reminderSlot(_ taskId: UUID, _ free: [DateInterval], minutes: Int) -> DateInterval? {
        guard let h = habitOf[taskId], let minute = reminder[h] else { return nil }
        let need = Double(minutes) * 60
        var best: (day: Date, distance: Double, start: Date)?
        for gap in self.free(taskId, free, minutes: minutes) {
            let day = anchor(gap.start)
            var start = clock(minute, day: day, calendar: calendar)
            // Overnight hours: a reminder before the window opens belongs to the night after this day.
            let hours = preferences.hours
            if hours.spillMinutes > 0, minute < hours.startMinute, minute + 1440 <= hours.effectiveEndMinute {
                start = clock(minute + 1440, day: day, calendar: calendar)
            }
            let target = start
            start = min(max(start, gap.start), gap.end.addingTimeInterval(-need))
            guard allows(taskId, at: start) else { continue }
            let distance = abs(start.timeIntervalSince(target))
            if best == nil || day < best!.day || (day == best!.day && distance < best!.distance) {
                best = (day, distance, start)
            }
        }
        return best.map { DateInterval(start: $0.start, duration: need) }
    }
}
