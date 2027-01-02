import Foundation

public enum WeeklyReview {
    public static func pins(goals: [Goal], milestones: [Milestone], seasonID: UUID?) -> [Milestone] {
        let active = Set(goals.filter {
            !$0.isDeleted && !$0.archived && !$0.isCompleted && (seasonID == nil || $0.seasonId == seasonID)
        }.map(\.id))
        return milestones.filter {
            $0.isPinned && !$0.isDone && !$0.isDeleted && active.contains($0.goalId)
        }.sorted {
            ($0.dueDate ?? .distantFuture, $0.order, $0.id.uuidString) <
            ($1.dueDate ?? .distantFuture, $1.order, $1.id.uuidString)
        }
    }

    public struct Summary {
        public let wins, slipped: [TaskItem]
        public let doneSessions, missedSessions: [Block]
        public let milestones: [Milestone]
        public let completed: Completion
        public var completion: Double? { completed.fraction }
        public var verdict: String {
            WeeklyReview.verdict(wins: wins.count, slipped: slipped.count, hits: milestones.count,
                                 doneSessions: doneSessions.count, missedSessions: missedSessions.count)
        }
    }

    /// Whether a block counts in a completion figure: it is done, or its time is over. A block still running or still to
    /// come doesn't count yet; reservations never do, and nor does a session without a task that was moved elsewhere.
    public static func countsTowardCompletion(_ b: Block, now: Date) -> Bool {
        guard !b.isDeleted, !b.kind.isReservation, b.end > b.start else { return false }
        return b.completedAt != nil || (b.end <= now && (b.taskId != nil || (b.moveCount ?? 0) == 0))
    }

    public struct Completion: Equatable, Sendable {
        public let done, total: Int
        /// nil when nothing counts yet.
        public var fraction: Double? { total == 0 ? nil : Double(done) / Double(total) }
        /// "6 of 7 blocks so far", or "6 of 7 blocks" once the period is over. nil when nothing counts yet.
        /// Shown beside the percentage: blocks still to come don't count, so 100% early in a week isn't a finished week.
        public func detail(soFar: Bool) -> String? {
            total == 0 ? nil : "\(done) of \(total) block\(total == 1 ? "" : "s")" + (soFar ? " so far" : "")
        }
    }

    /// Blocks done out of blocks that count (`countsTowardCompletion`), each in the period it starts in. The one
    /// completion figure: the daily and weekly review and Insights. Habit blocks count like any other.
    public static func completion(_ blocks: [Block], in period: DateInterval? = nil, now: Date) -> Completion {
        let due = blocks.filter { countsTowardCompletion($0, now: now) && (period?.includes($0.start) ?? true) }
        return Completion(done: due.filter { $0.completedAt != nil }.count, total: due.count)
    }

    /// Tasks with an open block running now or starting later today. They aren't overdue, slipped or rolled over yet.
    public static func plannedLaterToday(_ blocks: [Block], now: Date, calendar: Calendar = AppCalendar.current) -> Set<UUID> {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return Set(blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.completedAt == nil && $0.end > now && $0.start < tomorrow }
            .compactMap(\.taskId))
    }

    /// Callers supply the records visible in their context. Assign each session to one week by its start.
    /// `slipped` ("Slipped", "Rolled over") = open tasks whose block was missed or moved, or whose due or Top Thing day
    /// is over. Never tasks made by habits, and nothing still planned for later today.
    public static func summary(tasks: [TaskItem], blocks: [Block], milestones: [Milestone],
                               period: DateInterval, now: Date, calendar: Calendar = AppCalendar.current) -> Summary {
        func inside(_ date: Date?) -> Bool { date.map(period.includes) ?? false }
        func dayIsOver(_ date: Date) -> Bool { calendar.startOfDay(for: date) < calendar.startOfDay(for: now) }
        let work = blocks.filter { !$0.isDeleted && !$0.kind.isReservation &&
            $0.end > $0.start && inside($0.start) }
        let due = work.filter { countsTowardCompletion($0, now: now) }
        let later = plannedLaterToday(blocks, now: now, calendar: calendar)
        let sessions = due.filter { $0.taskId == nil }
        let live = tasks.filter { !$0.isDeleted }
        let wins = live.filter { inside($0.completedAt) }.sorted { ($0.completedAt ?? now) < ($1.completedAt ?? now) }
        let missed = Set(work.filter { ($0.moveCount ?? 0) > 0 || ($0.end <= now && $0.completedAt == nil) }.compactMap(\.taskId))
        let slipped = live.filter { task in
            guard !task.isDone, task.habitId == nil, !later.contains(task.id) else { return false }
            return missed.contains(task.id) || [task.dueDate, task.topThingDay].contains { inside($0) && $0.map(dayIsOver) == true }
        }
        return Summary(wins: wins, slipped: slipped, doneSessions: sessions.filter { $0.completedAt != nil },
                       missedSessions: sessions.filter { $0.completedAt == nil },
                       milestones: milestones.filter { !$0.isDeleted && inside($0.doneDate) },
                       completed: completion(work, now: now))
    }

    /// The daily review's one line. The counts match its Done and Not done lists.
    public static func dayLine(done: Int, ahead: Int, missed: Int) -> String {
        guard done + ahead + missed > 0 else { return "Nothing was planned today." }
        if ahead + missed == 0 { return "\(done) done, nothing left over." }
        var parts = [done == 0 ? "Nothing done yet" : "\(done) done"]
        if ahead > 0 { parts.append("\(ahead) still to come") }
        if missed > 0 { parts.append("\(missed) missed") }
        return parts.joined(separator: ", ") + "."
    }

    public static func verdict(wins: Int, slipped: Int, hits: Int, doneSessions: Int = 0, missedSessions: Int = 0) -> String {
        var parts: [String] = []
        if hits > 0 { parts.append("\(hits) milestone\(hits == 1 ? "" : "s") reached") }
        if wins > 0 { parts.append("\(wins) task\(wins == 1 ? "" : "s")" + (doneSessions == 0 ? " finished" : "")) }
        if doneSessions > 0 { parts.append("\(doneSessions) session\(doneSessions == 1 ? "" : "s") done") }
        if slipped > 0 { parts.append("\(slipped) slipped") }
        if missedSessions > 0 { parts.append("\(missedSessions) missed") }
        if parts.isEmpty { return "No finished or slipped tasks or sessions this week." }
        if slipped == 0 && missedSessions == 0 { parts.append("no misses") }
        return parts.joined(separator: ", ")
    }

    public static func reflection(_ text: String, antiGoal: String) -> String {
        let answer = antiGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return text }
        return [text, "Not doing this season: " + answer].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
