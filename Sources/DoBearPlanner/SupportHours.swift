import Foundation
import DoBearCore

/// Hours spent on a support area (or any goal) this week, by the one hours rule (`Analytics.goalHours`).
public enum SupportHours {
    /// Hours inside `week` for `goal` (`Analytics.goalHours` clipped to the week). Screens that already have the goal's
    /// trajectory read the same figure from `Trajectory.doneHours`.
    public static func hours(goal: UUID, blocks: [Block], sessions: [FocusSession], tasks: [TaskItem] = [], week: DateInterval) -> Double {
        Analytics.goalHours(goal: goal, blocks: blocks, sessions: sessions, tasks: tasks, in: week)
    }

    /// The current week for `now`.
    public static func week(containing now: Date, calendar: Calendar = AppCalendar.current) -> DateInterval {
        calendar.dateInterval(of: .weekOfYear, for: now) ?? DateInterval(start: now, duration: 7 * 86_400)
    }

    /// "3h this week", "1.5h this week", "0h this week".
    public static func label(_ hours: Double) -> String { TimeFormat.duration(hours: hours) + " this week" }
}
