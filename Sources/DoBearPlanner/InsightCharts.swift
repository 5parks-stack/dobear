import DoBearCore
import Foundation

/// Insights › Charts: the range control.
public enum ChartRange: String, CaseIterable, Sendable {
    case week = "Week", month = "Month", season = "Season"

    /// The span shown: the week or month holding `day`, or the season (12 weeks up to `day` without one).
    public func interval(containing day: Date, season: Season?, calendar: Calendar) -> DateInterval {
        let week = calendar.dateInterval(of: .weekOfYear, for: day)!
        switch self {
        case .week: return week
        case .month: return calendar.dateInterval(of: .month, for: day)!
        case .season:
            if let season, season.end > season.start { return DateInterval(start: calendar.startOfDay(for: season.start), end: season.end) }
            return DateInterval(start: calendar.date(byAdding: .weekOfYear, value: -11, to: week.start)!, end: week.end)
        }
    }
}

/// Data for the Insights charts. The hours, credit and progress rules live in `InsightStats`, `TimeCredit` and
/// `Analytics`; these functions only cut them into buckets, so a chart always agrees with the rest of the app.
public enum InsightCharts {
    public struct Bucket: Hashable, Identifiable, Sendable {
        public let interval: DateInterval
        public var id: Date { interval.start }
    }

    /// Days for Week, calendar weeks (cut to the range at each end) otherwise.
    public static func buckets(_ range: ChartRange, in span: DateInterval, calendar: Calendar) -> [Bucket] {
        var out = [Bucket](), cursor = span.start
        while cursor < span.end, let unit = calendar.dateInterval(of: range == .week ? .day : .weekOfYear, for: cursor), unit.end > cursor {
            out.append(Bucket(interval: DateInterval(start: cursor, end: min(unit.end, span.end))))
            cursor = unit.end
        }
        return out
    }

    // MARK: Hours per goal

    public struct GoalShare: Identifiable, Sendable {
        public let goalId: UUID
        public let hours: Double
        /// 0...1 of all the hours shown.
        public let share: Double
        public var id: UUID { goalId }
    }

    /// Credited hours per goal over the weeks shown, largest first; goals without hours are left out.
    public static func shares(_ rows: [InsightStats.GoalWeek]) -> [GoalShare] {
        let totals = Dictionary(rows.map { ($0.goalId, $0.actualHours) }, uniquingKeysWith: +).filter { $0.value > 0 }
        let all = totals.values.reduce(0, +)
        return totals.map { GoalShare(goalId: $0.key, hours: $0.value, share: $0.value / all) }
            .sorted { ($1.hours, $0.goalId.uuidString) < ($0.hours, $1.goalId.uuidString) }
    }

    public static func totalHours(_ rows: [InsightStats.GoalWeek]) -> Double { rows.reduce(0) { $0 + $1.actualHours } }

    // MARK: Planned vs done

    public struct PlanPoint: Identifiable, Sendable {
        public let bucket: Bucket
        public let plannedHours, doneHours: Double
        public var id: Date { bucket.id }
    }

    /// Booked hours (`Figures.plannedHours`) and credited hours (`Analytics.creditedHours`, as in the weekly review).
    public static func plannedVsDone(_ buckets: [Bucket], blocks: [Block], tasks: [TaskItem], sessions: [FocusSession]) -> [PlanPoint] {
        let done = Analytics.creditedHours(goal: nil, blocks: blocks, sessions: sessions, tasks: tasks, ranges: buckets.map(\.interval))
        return zip(buckets, done).map { b, done in
            PlanPoint(bucket: b,
                      plannedHours: Figures.plannedHours(blocks, in: b.interval),
                      doneHours: done)
        }
    }

    /// The planned line: every point up to now, then only days or weeks ahead that really have something booked. It stops
    /// at the first empty one, so a week nobody has planned yet never reads as a planned zero.
    public static func plannedLine(_ points: [PlanPoint], now: Date) -> [PlanPoint] {
        Array(points.prefix { $0.id <= now || $0.plannedHours > 0 })
    }

    /// The done line: nothing can be done yet in days to come.
    public static func doneLine(_ points: [PlanPoint], now: Date) -> [PlanPoint] { points.filter { $0.id <= now } }

    // MARK: Goal progress

    public struct ProgressPoint: Identifiable, Sendable {
        public let date: Date
        /// nil after now, and where a typed count leaves no history.
        public let actual: Double?
        public let expected: Double
        public var id: Date { date }
    }

    /// Progress and expected progress over `span`, each point from `Analytics.trajectory` with the records as they stood
    /// then. A count typed by hand has no history, so such a goal draws one line from nothing at its start to now.
    /// A goal measured by a weekly amount (`GoalKindRules.weeklyAmount`) starts again from 0 every week, so its lines add
    /// up over the season instead: done so far, and due so far, out of the whole season's amount. They never fall.
    public static func progress(goal: Goal, season: Season, span: DateInterval, milestones: [Milestone], tasks: [TaskItem],
                                blocks: [Block], sessions: [FocusSession], log: [GoalLogEntry] = [], restDays: Set<Date> = [],
                                now: Date, calendar: Calendar) -> [ProgressPoint] {
        let first = max(span.start, calendar.startOfDay(for: max(season.start, goal.startDate ?? season.start)))
        let last = min(span.end, season.end)
        guard first < last else { return [] }
        let dates = progressDates(first: first, last: last, now: now, calendar: calendar)
        if let weekly = GoalKindRules.weeklyAmount(goal: goal, milestones: milestones) {
            return seasonProgress(goal: goal, weekly: weekly, dates: dates, window: GoalPage.window(goal: goal, season: season, calendar: calendar),
                                  tasks: tasks, blocks: blocks, sessions: sessions, log: log, now: now)
        }
        // Only this goal's records, so a year of data costs one pass and not one per point.
        let marks = milestones.filter { $0.goalId == goal.id }
        let own = Set(tasks.filter { $0.goalId == goal.id }.map(\.id))
        let allBlocks = blocks, allSessions = sessions
        var blocks = blocks.filter { $0.goalId == goal.id || $0.taskId.map(own.contains) == true }
        let blockIds = Set(blocks.map(\.id))
        var sessions = sessions.filter { $0.goalId == goal.id || $0.taskId.map(own.contains) == true || $0.blockId.map(blockIds.contains) == true }
        // And other goals' finished blocks and focus that share time with this goal's, since overlap counts once
        // (`Figures.creditedSpans`).
        func ran(_ s: FocusSession) -> DateInterval? { s.end.flatMap { $0 > s.start ? DateInterval(start: s.start, end: $0) : nil } }
        func finished(_ b: Block) -> DateInterval? { b.completedAt != nil && b.end > b.start ? DateInterval(start: b.start, end: b.end) : nil }
        let mine = Figures.union(blocks.compactMap(finished) + sessions.compactMap(ran))
        func shares(_ span: DateInterval?) -> Bool { span.map { Figures.pieces(of: $0, outside: mine) != [$0] } ?? false }
        let sessionIds = Set(sessions.map(\.id))
        sessions += allSessions.filter { !sessionIds.contains($0.id) && shares(ran($0)) }
        let theirs = Set(sessions.compactMap(\.blockId))
        blocks += allBlocks.filter { !blockIds.contains($0.id) && (theirs.contains($0.id) || shares(finished($0))) }
        let linked = own.union(blocks.compactMap(\.taskId)).union(sessions.compactMap(\.taskId))
        let tasks = tasks.filter { linked.contains($0.id) }
        let typed = goal.goalKind == .standard && goal.measure == .count && goal.progressValue > 0

        func at(_ date: Date) -> Trajectory {
            var g = goal, past = (milestones: marks, tasks: tasks, blocks: blocks, sessions: sessions), entries = log
            if date < now {
                past = Analytics.rewound(milestones: marks, tasks: tasks, blocks: blocks, sessions: sessions, to: date)
                entries = log.filter { $0.date <= date }
                if let done = g.completedAt, done > date { g.completedAt = nil }
                if let result = g.result, result.date > date { g.result = nil }
            }
            return Analytics.trajectory(goal: g, season: season, milestones: past.milestones, blocks: past.blocks,
                                        week: calendar.dateInterval(of: .weekOfYear, for: date)!, today: date, calendar: calendar,
                                        sessions: past.sessions, tasks: past.tasks, restDays: restDays, log: entries)
        }
        return dates.map { date in
            let t = at(date)
            let actual: Double? = date > now ? nil : !typed || date == now ? t.progressFraction : date == dates[0] ? 0 : nil
            return ProgressPoint(date: date, actual: actual, expected: t.expectedFraction)
        }
    }

    /// Daily up to a month, weekly beyond, plus now. Each point is the end of its day.
    private static func progressDates(first: Date, last: Date, now: Date, calendar: Calendar) -> [Date] {
        let step = last.timeIntervalSince(first) > 32 * 86_400 ? 7 : 1
        var dates = [first], day = calendar.startOfDay(for: first)
        while let next = calendar.date(byAdding: .day, value: step, to: day), next < last { dates.append(next.addingTimeInterval(-1)); day = next }
        dates.append(last.addingTimeInterval(-1))
        if now > first, now < last { dates.append(now) }
        return Array(Set(dates)).sorted()
    }

    private static func seasonProgress(goal: Goal, weekly: GoalKindRules.WeeklyAmount, dates: [Date], window: DateInterval, tasks: [TaskItem],
                                       blocks: [Block], sessions: [FocusSession], log: [GoalLogEntry], now: Date) -> [ProgressPoint] {
        func soFar(_ date: Date) -> DateInterval { DateInterval(start: window.start, end: max(window.start, min(date, window.end))) }
        let done: [Double], perWeek: Double
        switch weekly {
        case .hours(let hours):
            perWeek = hours
            done = Analytics.creditedHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks, ranges: dates.map { $0 == now ? window : soFar($0) })  // now: with blocks ticked early
        case .attempts(let attempts):
            perWeek = attempts
            let logged = log.filter { !$0.isDeleted && $0.goalId == goal.id && $0.kind == .attempt }.map(\.date)
            done = dates.map { date in Double(logged.filter { $0 >= window.start && $0 <= date }.count) }
        }
        let whole = perWeek * window.duration / (7 * 86_400)
        return zip(dates, done).map { date, done in
            let finished = goal.completedAt.map { $0 <= date } ?? false
            return ProgressPoint(date: date, actual: date > now ? nil : finished ? 1 : min(1, done / whole),
                                 expected: soFar(date).duration / window.duration)
        }
    }

    // MARK: Focus by hour

    /// `InsightStats.focusHeatmap` for focus run live inside `span`.
    public static func focusHours(sessions: [FocusSession], span: DateInterval, calendar: Calendar) -> [InsightStats.HeatCell] {
        InsightStats.focusHeatmap(sessions: sessions.filter { $0.credited != true }, since: span.start, until: span.end, calendar: calendar)
    }

    // MARK: Estimate accuracy

    public struct EstimatePoint: Identifiable, Sendable {
        public let id: UUID
        public let title: String
        public let goalId: UUID?
        public let finished: Date
        public let estimatedMinutes: Int
        public let actualMinutes: Double
    }

    /// Tasks finished inside `span` that had an estimate and focus time: the estimate against the minutes focused.
    public static func estimates(tasks: [TaskItem], blocks: [Block], sessions: [FocusSession], span: DateInterval) -> [EstimatePoint] {
        let index = TimeCredit.Index(blocks: blocks, sessions: sessions)
        return tasks.compactMap { t in
            guard !t.isDeleted, t.skippedFor == nil, t.estimateMinutes > 0, let done = t.completedAt, done >= span.start, done < span.end else { return nil }
            let actual = TimeCredit.focusedSeconds(t.id, index: index) / 60
            guard actual >= 1 else { return nil }
            return EstimatePoint(id: t.id, title: t.title, goalId: t.goalId, finished: done, estimatedMinutes: t.estimateMinutes, actualMinutes: actual)
        }
        .sorted { ($0.finished, $0.id.uuidString) < ($1.finished, $1.id.uuidString) }
    }
}

/// CSV for a chart: a header row, then one row per value. Dates are yyyy-MM-dd and decimals use a point in every locale.
public enum ChartCSV {
    public static func text(_ header: [String], _ rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func field(_ s: String) -> String {
        s.unicodeScalars.contains { ",\"\r\n".unicodeScalars.contains($0) } ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
    static func number(_ v: Double) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), v) }
    static func day(_ d: Date, _ cal: Calendar) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: cal.timeZone, from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func hoursPerGoal(_ rows: [InsightStats.GoalWeek], goals: [Goal], calendar: Calendar) -> String {
        let names = Dictionary(goals.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return text(["Week starting", "Goal", "Hours"], rows.map { [day($0.weekStart, calendar), names[$0.goalId] ?? "", number($0.actualHours)] })
    }
    public static func plannedVsDone(_ points: [InsightCharts.PlanPoint], calendar: Calendar) -> String {
        text(["From", "Planned hours", "Done hours"], points.map { [day($0.id, calendar), number($0.plannedHours), number($0.doneHours)] })
    }
    public static func progress(_ points: [InsightCharts.ProgressPoint], goal: Goal, calendar: Calendar) -> String {
        text(["Date", "Goal", "Progress %", "Expected %"],
             points.map { [day($0.date, calendar), goal.title, $0.actual.map { number($0 * 100) } ?? "", number($0.expected * 100)] })
    }
    public static func focusHours(_ cells: [InsightStats.HeatCell], calendar: Calendar) -> String {
        text(["Weekday", "Hour", "Focus minutes"], cells.map {
            [calendar.weekdaySymbols[($0.weekday + calendar.firstWeekday - 1) % 7], String(format: "%02d:00", $0.hour), number($0.minutes)]
        })
    }
    public static func estimates(_ points: [InsightCharts.EstimatePoint], goals: [Goal], calendar: Calendar) -> String {
        let names = Dictionary(goals.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return text(["Finished", "Task", "Goal", "Estimated minutes", "Actual minutes"], points.map {
            [day($0.finished, calendar), $0.title, $0.goalId.flatMap { names[$0] } ?? "", String($0.estimatedMinutes), number($0.actualMinutes)]
        })
    }
}
