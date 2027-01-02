import Foundation
import DoBearCore

/// Pure helpers for the goal page and the Goals overview: burn-up data, display titles, shared dates, countdowns
/// and the "Coming up" list. No UI and no clock: callers pass `today`.
public enum GoalPage {
    // MARK: Burn-up

    public struct Point: Equatable, Sendable {
        public let day: Date
        public let hours: Double
        public init(day: Date, hours: Double) { self.day = day; self.hours = hours }
    }

    public struct BurnUp: Equatable, Sendable {
        /// Cumulative done hours, one point per day from the window start through today (or the window end).
        public let actual: [Point]
        /// Ideal straight line from 0 at the start to `target` on `deadline`; empty when there is no target.
        public let pace: [Point]
        public let target: Double
        public let start: Date
        public let end: Date
        public let deadline: Date
        /// Due dates of pinned milestones inside the window (the exam).
        public let markers: [Date]
        public var doneHours: Double { actual.last?.hours ?? 0 }
        /// Where the pace line says you should be on `day`.
        public func paceHours(on day: Date) -> Double {
            guard target > 0, deadline > start else { return 0 }
            return target * min(1, max(0, day.timeIntervalSince(start) / deadline.timeIntervalSince(start)))
        }
    }

    /// Hours target: `targetHours`, else the goal's task estimates, else weekly hours over the window. 0 = none.
    public static func targetHours(goal: Goal, milestones: [Milestone], tasks: [TaskItem], weeks: Double) -> Double {
        if let t = goal.targetHours, t > 0 { return t }
        let ids = Set(milestones.filter { $0.goalId == goal.id && !$0.isDeleted }.map(\.id))
        let minutes = tasks.filter { !$0.isDeleted && $0.skippedFor == nil && ($0.goalId == goal.id || $0.milestoneId.map(ids.contains) == true) }
            .reduce(0) { $0 + max(0, $1.estimateMinutes) }
        if minutes > 0 { return Double(minutes) / 60 }
        if let w = goal.weeklyHours, w > 0 { return w * max(0, weeks) }
        return 0
    }

    /// The goal's own span inside its season: its start and end dates when set, else the season's. At least one day long.
    public static func window(goal: Goal, season: Season, calendar: Calendar = AppCalendar.current) -> DateInterval {
        let start = calendar.startOfDay(for: max(season.start, goal.startDate ?? season.start))
        let end = min(season.end, goal.endDate ?? season.end)
        return DateInterval(start: start, end: end > start ? end : calendar.date(byAdding: .day, value: 1, to: start)!)
    }

    /// Hours done for a goal this season (`Analytics.goalHours` inside `window`): the season total on the goal page and
    /// in the season recap.
    public static func seasonHours(goal: Goal, season: Season, tasks: [TaskItem], blocks: [Block], sessions: [FocusSession],
                                   calendar: Calendar = AppCalendar.current) -> Double {
        Analytics.goalHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks, in: window(goal: goal, season: season, calendar: calendar))
    }

    /// Cumulative done hours (`Analytics.goalHours`) per day, plus the ideal pace line to the target by the
    /// last pinned milestone (or the season end). Empty data gives a flat zero line.
    public static func burnUp(goal: Goal, season: Season, milestones: [Milestone], tasks: [TaskItem], blocks: [Block],
                              sessions: [FocusSession], today: Date, calendar: Calendar = AppCalendar.current) -> BurnUp {
        let span = window(goal: goal, season: season, calendar: calendar)
        let windowStart = span.start, windowEnd = span.end
        let marks = milestones.filter { $0.goalId == goal.id && !$0.isDeleted }
        let markers = marks.filter(\.isPinned).compactMap(\.dueDate)
            .filter { $0 >= windowStart && $0 <= windowEnd }.sorted()
        let deadline = markers.last ?? windowEnd
        let weeks = deadline.timeIntervalSince(windowStart) / (7 * 86400)
        let target = targetHours(goal: goal, milestones: marks, tasks: tasks, weeks: weeks)

        var days = [DateInterval]()
        var cursor = windowStart
        let last = min(today, windowEnd)
        while cursor < last, days.count < 3660 {
            let next = calendar.date(byAdding: .day, value: 1, to: cursor)!
            days.append(DateInterval(start: cursor, end: min(next, windowEnd)))
            cursor = next
        }
        // Blocks ticked before their time are done already, so they count today.
        // Before the first day there is only that: work of this season finished ahead of it.
        if today < windowEnd { days.append(DateInterval(start: days.popLast()?.start ?? windowStart, end: windowEnd)) }
        let done = Analytics.creditedHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks, ranges: days)
        var actual = [Point(day: windowStart, hours: 0)]
        var total = 0.0
        for (day, hours) in zip(days, done) {
            total += hours
            actual.append(Point(day: max(windowStart, min(day.end, last)), hours: total))
        }
        let pace = target > 0 ? [Point(day: windowStart, hours: 0), Point(day: deadline, hours: target)] : []
        return BurnUp(actual: actual, pace: pace, target: target, start: windowStart, end: windowEnd, deadline: deadline, markers: markers)
    }

    /// Hours per day for the 7 days ending on `today` (oldest first), for the overview sparkline.
    public static func dailyHours(goal: UUID, blocks: [Block], sessions: [FocusSession], days: Int = 7, today: Date,
                                  calendar: Calendar = AppCalendar.current) -> [Double] {
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today))!
        let goalBlocks = blocks.filter { $0.goalId == goal }
        let ids = Set(goalBlocks.map(\.id))
        let goalSessions = sessions.filter { $0.goalId == goal || ($0.goalId == nil && $0.blockId.map(ids.contains) == true) }
        return (0..<max(0, days)).reversed().map { back in
            let dayEnd = calendar.date(byAdding: .day, value: -back, to: end)!
            let dayStart = calendar.date(byAdding: .day, value: -1, to: dayEnd)!
            return Analytics.goalHours(goal: goal, blocks: goalBlocks, sessions: goalSessions, in: DateInterval(start: dayStart, end: dayEnd))
        }
    }

    // MARK: Display text

    /// Strips a leading "Goal title – " (en/em dash, hyphen or colon) from a task title, for display only.
    public static func taskTitle(_ title: String, goalTitle: String) -> String {
        let goal = goalTitle.trimmingCharacters(in: .whitespaces)
        guard !goal.isEmpty, title.count > goal.count,
              title.range(of: goal, options: [.anchored, .caseInsensitive]) != nil else { return title }
        var rest = Substring(title.dropFirst(goal.count))
        let separators: Set<Character> = [" ", "–", "—", "-", ":", "·"]
        guard let first = rest.first, separators.contains(first) else { return title }
        while let c = rest.first, separators.contains(c) { rest = rest.dropFirst() }
        return rest.isEmpty ? title : String(rest)
    }

    /// Drops a trailing " · Wed 9 Dec"-style date from a milestone title when the milestone has a due date
    /// (the date is shown on its own). "Final exam · Wed 9 Dec" → "Final exam".
    public static func milestoneTitle(_ m: Milestone) -> String {
        guard m.dueDate != nil, let r = m.title.range(of: " · ", options: .backwards) else { return m.title }
        let tail = m.title[r.upperBound...].lowercased()
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        let words = tail.split(whereSeparator: { $0 == " " || $0 == "," })
        let dateLike = !words.isEmpty && words.count <= 4 && words.contains { w in months.contains { w.hasPrefix($0) } }
            && words.allSatisfy { w in w.allSatisfy(\.isNumber) || months.contains { w.hasPrefix($0) } || days.contains { w.hasPrefix($0) } }
        let head = m.title[..<r.lowerBound]
        return dateLike && !head.isEmpty ? String(head) : m.title
    }

    /// The due day most unpinned milestones share (at least two of them and more than half), else nil.
    public static func commonDueDay(_ milestones: [Milestone], calendar: Calendar = AppCalendar.current) -> Date? {
        let days = milestones.filter { !$0.isPinned && !$0.isDeleted }.compactMap(\.dueDate).map { calendar.startOfDay(for: $0) }
        let counts = Dictionary(days.map { ($0, 1) }, uniquingKeysWith: +)
        guard let best = counts.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }),
              best.value >= 2, Double(best.value) > Double(milestones.filter { !$0.isPinned && !$0.isDeleted }.count) / 2
        else { return nil }
        return best.key
    }

    /// "Today", "Tomorrow", "in 11 days", "Yesterday", "3 days ago".
    public static func countdown(to date: Date, from now: Date, calendar: Calendar = AppCalendar.current) -> String {
        let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch n {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case ..<0: return "\(-n) days ago"
        default: return "in \(n) days"
        }
    }

    /// Whole days from `now` to `date` (calendar days, never negative).
    public static func daysUntil(_ date: Date, from now: Date, calendar: Calendar = AppCalendar.current) -> Int {
        max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0)
    }

    // MARK: Coming up

    /// The next open dated milestones across `goals`, due today or later: pinned ones (exams) first, then by date.
    public static func comingUp(goals: [Goal], milestones: [Milestone], now: Date, limit: Int = 4,
                                calendar: Calendar = AppCalendar.current) -> [Milestone] {
        let ids = Set(goals.filter { !$0.isDeleted && !$0.isCompleted && !$0.archived }.map(\.id))
        let start = calendar.startOfDay(for: now)
        let open = milestones.filter { !$0.isDeleted && !$0.isDone && ids.contains($0.goalId) && ($0.dueDate ?? .distantPast) >= start }
        let sorted = open.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            if $0.dueDate != $1.dueDate { return $0.dueDate! < $1.dueDate! }
            return $0.order < $1.order
        }
        return Array(sorted.prefix(max(0, limit)))
    }

    /// The next open milestone to show in the overview table: the first open unpinned one, else the first open one.
    public static func nextMilestone(_ ordered: [Milestone]) -> Milestone? {
        ordered.first { !$0.isDone && !$0.isPinned } ?? ordered.first { !$0.isDone }
    }
}
