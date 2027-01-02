import Foundation
import DoBearCore

// The end of a scheduled block, and when the reviews are due. Pure and deterministic (AI-off parity); callers pass
// the clock. Used by the focus panels (one prompt per block end) and Today's Reflect card.

public enum EndOfBlock {
    /// Whether an ended task block still needs the "Block ended" prompt (Keep going / Start next / Done).
    /// No prompt when the block is ticked, the task is done, skipped or a habit occurrence, or when a focus session on
    /// that block (or on its task during the block) already finished: its result card asked the same question.
    public static func needsPrompt(block: Block, task: TaskItem?, sessions: [FocusSession]) -> Bool {
        guard !block.isDeleted, block.kind == .task, block.subtaskId == nil, block.completedAt == nil,
              let task, task.id == block.taskId, !task.isDeleted, !task.isDone,
              task.habitId == nil, task.skippedFor == nil else { return false }
        return !sessions.contains { s in
            guard !s.isDeleted, let end = s.end else { return false }
            if s.blockId == block.id { return true }
            return s.taskId == task.id && s.start < block.end && end > block.start
        }
    }

    /// The block to offer as "Start next" after a session: the first unticked block that starts after `now` (or is
    /// running) and before `dayEnd`, other than the one just worked on. Protected windows are not work.
    public static func nextBlock(after current: UUID?, blocks: [Block], now: Date, dayEnd: Date) -> Block? {
        blocks.filter {
            !$0.isDeleted && $0.id != current && $0.completedAt == nil && !$0.kind.isReservation
                && $0.end > now && $0.start < dayEnd
        }.min { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }
}

public enum ReviewSchedule {
    /// Evening starts at 17:00, or at the end of work hours when that is earlier (overnight hours use 17:00).
    public static func isEvening(_ now: Date, hours: WorkHours, calendar: Calendar) -> Bool {
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let end = hours.isOvernight ? 17 * 60 : min(17 * 60, hours.endMinute)
        return minute >= end
    }

    /// How long after hours that end past midnight the daily review is still about the evening just finished.
    public static let lateGrace: TimeInterval = 3 * 3600

    /// A moment in the day a daily review opened at `now` is about: the evening just worked for the first hours after
    /// late hours end, otherwise now.
    public static func reviewedDayDate(now: Date, prefs: PlannerPreferences, calendar: Calendar) -> Date {
        let day = prefs.anchorDay(containing: now.addingTimeInterval(-lateGrace), calendar: calendar)
        let hours = prefs.hours(on: day, calendar: calendar)
        guard hours.effectiveEndMinute >= 1440, prefs.isWorking(day, calendar: calendar) else { return now }
        let end = hours.window(on: day, calendar: calendar).end, last = end.addingTimeInterval(-60)
        guard now >= end, now < end.addingTimeInterval(lateGrace),
              prefs.anchorDay(containing: last, calendar: calendar) == day else { return now }
        return last
    }

    /// The week a weekly review opened at `now` is about: last week while it has no saved review and this week's
    /// first work day hasn't ended yet (e.g. opened on Sunday with a Sunday week start), otherwise this week.
    /// Returns a date inside that week.
    public static func reviewedWeekDate(now: Date, prefs: PlannerPreferences, reflections: [Reflection],
                                        calendar: Calendar) -> Date {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now),
              let lastWeekDay = calendar.date(byAdding: .day, value: -1, to: week.start),
              let lastWeek = calendar.dateInterval(of: .weekOfYear, for: lastWeekDay) else { return now }
        let saved = reflections.contains { !$0.isDeleted && $0.kind == .weekly && lastWeek.includes($0.date) }
        if saved { return now }
        var cursor = week.start
        var firstWork: Date?
        for _ in 0..<7 {
            if prefs.workDays.contains(calendar.component(.weekday, from: cursor)) { firstWork = cursor; break }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        let today = calendar.startOfDay(for: now)
        return today <= (firstWork ?? week.start) ? lastWeekDay.addingTimeInterval(12 * 3600) : now
    }

    /// The weekly review is due from the evening of the week's last work day until the week ends, while no weekly
    /// review has been saved this week. With no work days set, the week's last day counts.
    public static func weeklyDue(now: Date, prefs: PlannerPreferences, reflections: [Reflection],
                                 calendar: Calendar) -> Bool {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return false }
        if reflections.contains(where: { !$0.isDeleted && $0.kind == .weekly && week.includes($0.date) }) { return false }
        var days: [Date] = []
        var cursor = week.start
        while cursor < week.end, days.count < 7 {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        let work = days.filter { prefs.workDays.contains(calendar.component(.weekday, from: $0)) }
        guard let last = work.last ?? days.last else { return false }
        let today = calendar.startOfDay(for: now)
        if today > last { return true }
        return today == last && isEvening(now, hours: prefs.hours, calendar: calendar)
    }
}
