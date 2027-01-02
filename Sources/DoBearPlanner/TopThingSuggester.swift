import Foundation
import DoBearCore

/// Picks today's Top Thing without AI (round 7a). Pure and deterministic.
public enum TopThingSuggester {
    public struct Suggestion: Equatable, Sendable {
        public let taskId: UUID
        public let goalId: UUID?
        public let milestoneId: UUID?
        /// "Strength is 18 points behind", "Next on Pass the cloud exam", "Overdue since Mon".
        public let reason: String
        /// Set when the goal's next task is locked and this suggestion is its prerequisite ("Unblocks X").
        public var unblocks: UUID? = nil
    }

    /// 1. Must goals, most behind first (gap = progress − expected; ties by title).
    /// 2. That goal's open milestone due soonest, else the next in order.
    /// 3. That milestone's first open task that fits `freeMinutes` (overdue and due-today first), then the goal's
    ///    unmilestoned tasks the same way.
    /// 4. Falls back to any overdue task (the last seven days first, then older; oldest due first in each).
    /// `exclude` skips tasks (for "Pick another").
    public static func suggest(goals: [Goal], milestones: [Milestone], tasks: [TaskItem],
                               progress: [UUID: (progress: Double, expected: Double)],
                               today: Date, freeMinutes: Int, calendar: Calendar = AppCalendar.current,
                               exclude: Set<UUID> = [], blocks: [Block] = [], leavePastEventsAlone: Bool = false) -> Suggestion? {
        let dayEnd = calendar.dateInterval(of: .day, for: today)!.end
        // Shared rules: waiting, locked, skipped, decided either/or groups and tombstoned goals/milestones are out.
        // A scheduled task can still be the Top Thing.
        let rules = TaskRules.Eligibility(tasks: tasks, blocks: blocks, goals: goals, milestones: milestones, now: today, leavePastEventsAlone: leavePastEventsAlone)
        let open = rules.suggestions(tasks.filter { $0.habitId == nil && !exclude.contains($0.id) }, allowScheduled: true)
        // Candidates for "the goal's next task": open and not waiting, possibly locked (then its prerequisite is used).
        let next = tasks.filter { $0.habitId == nil && !exclude.contains($0.id) && rules.ineligible($0, allowScheduled: true).map { $0 == .locked } ?? true }
        func deadline(_ t: TaskItem) -> Date? {
            guard let d = t.dueDate else { return nil }
            // A due date at midnight means the end of that day.
            return calendar.startOfDay(for: d) == d ? calendar.dateInterval(of: .day, for: d)!.end : d
        }
        func urgency(_ t: TaskItem) -> Int {
            guard let d = deadline(t) else { return 2 }
            return d <= today ? 0 : d <= dayEnd ? 1 : 2
        }
        func rank(_ list: [TaskItem]) -> [TaskItem] {
            list.sorted { a, b in
                (urgency(a), TaskRules.isPartlyDone(a) ? 0 : 1, deadline(a) ?? .distantFuture, a.createdAt, a.id.uuidString)
                    < (urgency(b), TaskRules.isPartlyDone(b) ? 0 : 1, deadline(b) ?? .distantFuture, b.createdAt, b.id.uuidString)
            }
        }
        func fits(_ t: TaskItem) -> Bool { freeMinutes <= 0 ? urgency(t) < 2 : TaskRules.remainingMinutes(t) <= freeMinutes || urgency(t) < 2 }

        /// First ranked task whose actionable form (itself, or its first open prerequisite) fits.
        func pick(_ list: [TaskItem]) -> (task: TaskItem, unblocks: TaskItem?)? {
            for t in rank(list) {
                guard let a = rules.actionable(t, allowScheduled: true), !exclude.contains(a.task.id), fits(a.task) else { continue }
                return a
            }
            return nil
        }
        func suggestion(_ a: (task: TaskItem, unblocks: TaskItem?), goal: Goal, milestone: UUID?, reason: String) -> Suggestion {
            if let u = a.unblocks {
                return .init(taskId: a.task.id, goalId: a.task.goalId ?? goal.id, milestoneId: a.task.milestoneId,
                             reason: "Unblocks " + u.title, unblocks: u.id)
            }
            return .init(taskId: a.task.id, goalId: goal.id, milestoneId: milestone, reason: reason)
        }

        let musts = goals.filter { !$0.isDeleted && !$0.archived && !$0.isCompleted && !$0.isSupportArea && $0.priority == .must }
            .sorted { a, b in
                let ga = progress[a.id].map { $0.progress - $0.expected } ?? 0
                let gb = progress[b.id].map { $0.progress - $0.expected } ?? 0
                return (ga, a.title, a.id.uuidString) < (gb, b.title, b.id.uuidString)
            }
        for goal in musts {
            let marks = MilestoneRules.ordered(milestones, goal: goal.id).filter { !$0.isDone }
                .sorted { a, b in
                    switch (a.dueDate, b.dueDate) {
                    case let (x?, y?): return x != y ? x < y : a.order < b.order
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: return a.order < b.order
                    }
                }
            let reason = goalReason(goal, progress[goal.id])
            for m in marks {
                if let a = pick(next.filter { $0.milestoneId == m.id }) {
                    return suggestion(a, goal: goal, milestone: m.id, reason: reason)
                }
            }
            if let a = pick(next.filter { $0.goalId == goal.id && $0.milestoneId == nil }) {
                return suggestion(a, goal: goal, milestone: nil, reason: reason)
            }
        }
        // This week's slips first: something weeks old is more likely forgotten than today's most important thing.
        let recent = today.addingTimeInterval(-7 * 86400)
        func age(_ t: TaskItem) -> Int { deadline(t)! >= recent ? 0 : 1 }
        let overdue = open.filter { urgency($0) == 0 }.sorted { (age($0), deadline($0)!, $0.id.uuidString) < (age($1), deadline($1)!, $1.id.uuidString) }
        if let t = overdue.first {
            return .init(taskId: t.id, goalId: t.goalId, milestoneId: t.milestoneId,
                         reason: "Overdue since " + TimeFormat.weekday(deadline(t)!.addingTimeInterval(-1)))
        }
        return nil
    }

    /// Q3: the morning's two picks. `goal` is the goal step (`suggest`, unchanged); `urgent` is the most urgent item, the
    /// oldest overdue task, else the nearest deadline, when it differs from the goal pick. With no choice made, the goal pick stays.
    public struct Picks: Equatable, Sendable {
        public let goal: Suggestion?
        public let urgent: Suggestion?
    }

    public static func picks(goals: [Goal], milestones: [Milestone], tasks: [TaskItem],
                             progress: [UUID: (progress: Double, expected: Double)],
                             today: Date, freeMinutes: Int, calendar: Calendar = AppCalendar.current,
                             exclude: Set<UUID> = [], blocks: [Block] = []) -> Picks {
        let goal = suggest(goals: goals, milestones: milestones, tasks: tasks, progress: progress, today: today,
                           freeMinutes: freeMinutes, calendar: calendar, exclude: exclude, blocks: blocks)
        let skip = exclude.union(goal.map { [$0.taskId] } ?? [])
        return Picks(goal: goal, urgent: urgent(goals: goals, milestones: milestones, tasks: tasks, today: today,
                                                calendar: calendar, exclude: skip, blocks: blocks))
    }

    /// The most urgent open task: the oldest overdue first, else the nearest binding deadline. nil when nothing has a date.
    public static func urgent(goals: [Goal], milestones: [Milestone], tasks: [TaskItem], today: Date,
                              calendar: Calendar = AppCalendar.current, exclude: Set<UUID> = [], blocks: [Block] = [], leavePastEventsAlone: Bool = false) -> Suggestion? {
        let rules = TaskRules.Eligibility(tasks: tasks, blocks: blocks, goals: goals, milestones: milestones, now: today, leavePastEventsAlone: leavePastEventsAlone)
        let open = rules.suggestions(tasks.filter { $0.habitId == nil && !exclude.contains($0.id) && $0.dueDate != nil }, allowScheduled: true)
        func deadline(_ t: TaskItem) -> Date {
            let d = t.dueDate!
            return calendar.startOfDay(for: d) == d ? calendar.dateInterval(of: .day, for: d)!.end : d
        }
        guard let t = open.min(by: { (deadline($0), $0.createdAt, $0.id.uuidString) < (deadline($1), $1.createdAt, $1.id.uuidString) })
        else { return nil }
        let due = deadline(t)
        let dayEnd = calendar.dateInterval(of: .day, for: today)!.end
        let reason: String
        if due <= today {
            reason = "Overdue since " + TimeFormat.weekday(due.addingTimeInterval(-1))
        } else if due <= dayEnd {
            reason = "Due today"
        } else {
            reason = "Due " + TimeFormat.weekday(due.addingTimeInterval(-1))
        }
        return .init(taskId: t.id, goalId: t.goalId, milestoneId: t.milestoneId, reason: reason)
    }

    public static func goalReason(_ goal: Goal, _ p: (progress: Double, expected: Double)?) -> String {
        guard let p else { return "Next on \(goal.title)" }
        let points = -Analytics.paceGap(progress: p.progress, expected: p.expected)
        return points >= 1 ? "\(goal.title) is \(points)% behind plan" : "Next on \(goal.title)"
    }
}
