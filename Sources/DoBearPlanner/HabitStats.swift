import Foundation
import DoBearCore

/// Deterministic habit math: auto-check matching, streaks (with rest days and N× per week) and the consistency grid.
public enum HabitStats {
    // MARK: Matching

    /// Lowercased, accent-folded, punctuation-free, single-spaced.
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let cleaned = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleaned).split(separator: " ").joined(separator: " ")
    }

    /// True when the item's title contains the link as whole words, or its goal's title equals the link.
    public static func matches(link: String?, title: String, goalTitle: String?) -> Bool {
        guard let link else { return false }
        let l = normalize(link)
        guard !l.isEmpty else { return false }
        let t = " " + normalize(title) + " "
        if t.contains(" " + l + " ") { return true }
        if let goalTitle, normalize(goalTitle) == l { return true }
        return false
    }

    /// Values credited per day by completed sessions, blocks and tasks matching the habit's link.
    /// A block run as a session, or a task done through a block/session, is counted once.
    /// With `preferences`, work after midnight belongs to the work day it is part of, as on Today.
    public static func autoValues(habit: Habit, goals: [Goal], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession],
                                  calendar: Calendar, preferences: PlannerPreferences? = nil) -> [Date: Double] {
        guard let link = habit.link, !normalize(link).isEmpty else { return [:] }
        let goalTitle = Dictionary(goals.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        var out = [Date: Double]()
        func credit(_ date: Date, minutes: Double) {
            let v: Double = habit.target == .minutes ? minutes : 1
            out[preferences?.anchorDay(containing: date, calendar: calendar) ?? calendar.startOfDay(for: date), default: 0] += v
        }
        let live = sessions.filter { !$0.isDeleted && InsightStats.focusedHours($0) > 0 }
        var coveredBlocks = Set(live.compactMap(\.blockId))
        var coveredTasks = Set(live.compactMap(\.taskId))
        for s in live where matches(link: link, title: s.title, goalTitle: s.goalId.flatMap { goalTitle[$0] }) {
            credit(s.start, minutes: InsightStats.focusedHours(s) * 60)
        }
        let doneBlocks = blocks.filter { !$0.isDeleted && $0.completedAt != nil && !coveredBlocks.contains($0.id) }
        for b in doneBlocks {
            coveredBlocks.insert(b.id)
            if let t = b.taskId { coveredTasks.insert(t) }
            if matches(link: link, title: b.title, goalTitle: b.goalId.flatMap { goalTitle[$0] }) { credit(b.start, minutes: Double(b.minutes)) }
        }
        for t in tasks where !t.isDeleted && !coveredTasks.contains(t.id) {
            guard let done = t.completedAt, matches(link: link, title: t.title, goalTitle: t.goalId.flatMap { goalTitle[$0] }) else { continue }
            credit(done, minutes: Double(t.estimateMinutes))
        }
        return out
    }

    // MARK: Values

    /// Manual entries win over auto-check (so an auto-check can be undone by setting 0).
    public static func value(_ habit: Habit, on day: Date, auto: [Date: Double]) -> Double {
        habit.completions[day] ?? auto[day] ?? 0
    }

    public static func isMet(_ habit: Habit, value: Double) -> Bool {
        switch habit.target {
        case .check: value >= 1
        case .count, .minutes: value >= max(1, habit.targetValue)
        }
    }

    public static func isDue(_ habit: Habit, on day: Date, calendar: Calendar) -> Bool {
        switch habit.schedule {
        case .daily, .timesPerWeek: true
        case .weekdays: habit.weekdays.isEmpty || habit.weekdays.contains(calendar.component(.weekday, from: day))
        }
    }

    // MARK: Streaks

    public enum StreakUnit: Sendable { case days, weeks }

    public struct Summary: Sendable {
        public let current: Int
        public let best: Int
        public let unit: StreakUnit
        public let todayValue: Double
        public let doneToday: Bool
        /// Met days this week (for N× per week).
        public let thisWeek: Int
    }

    static func firstDay(_ habit: Habit, auto: [Date: Double], calendar: Calendar) -> Date {
        let keys = Array(habit.completions.keys) + Array(auto.keys) + Array(habit.skips)
        return calendar.startOfDay(for: ([habit.createdAt] + keys).min()!)
    }

    /// The habit with rest days added to its skips, so streaks and grids treat them as neutral.
    public static func withRest(_ habit: Habit, _ restDays: Set<Date>?, calendar cal: Calendar) -> Habit {
        guard let restDays, !restDays.isEmpty else { return habit }
        var h = habit
        h.skips.formUnion(restDays.map { cal.startOfDay(for: $0) })
        return h
    }

    /// Day streaks for daily/weekday habits, week streaks for N× per week.
    /// Rest days and non-scheduled days are neutral; an unfinished today (or this week) never breaks the streak.
    public static func streak(_ habit: Habit, auto: [Date: Double], today: Date, calendar cal: Calendar) -> Summary {
        let today = cal.startOfDay(for: today)
        let todayValue = value(habit, on: today, auto: auto)
        var current = 0, best = 0
        let start = min(firstDay(habit, auto: auto, calendar: cal), today)
        let thisWeek = cal.dateInterval(of: .weekOfYear, for: today)!
        var weekMet = 0
        do {
            var d = thisWeek.start
            while d <= today {
                if !habit.skips.contains(d) && isMet(habit, value: value(habit, on: d, auto: auto)) { weekMet += 1 }
                d = cal.dateInterval(of: .day, for: d)!.end
            }
        }
        switch habit.schedule {
        case .daily, .weekdays:
            var d = start
            while d <= today {
                defer { d = cal.dateInterval(of: .day, for: d)!.end }
                guard isDue(habit, on: d, calendar: cal), !habit.skips.contains(d) else { continue }
                if isMet(habit, value: value(habit, on: d, auto: auto)) { current += 1; best = max(best, current) }
                else if d < today { current = 0 }
            }
            return Summary(current: current, best: best, unit: .days, todayValue: todayValue,
                           doneToday: isMet(habit, value: todayValue), thisWeek: weekMet)
        case .timesPerWeek:
            var week = cal.dateInterval(of: .weekOfYear, for: start)!
            while week.start <= today {
                var met = 0, skipped = 0
                var d = week.start
                while d < week.end && d <= today {
                    if habit.skips.contains(d) { skipped += 1 }
                    else if isMet(habit, value: value(habit, on: d, auto: auto)) { met += 1 }
                    d = cal.dateInterval(of: .day, for: d)!.end
                }
                let required = max(0, max(1, habit.timesPerWeek) - skipped)
                let isCurrent = week.includes(today)
                if required > 0 {
                    if met >= required { current += 1; best = max(best, current) }
                    else if !isCurrent { current = 0 }
                }
                week = cal.dateInterval(of: .weekOfYear, for: week.end)!
            }
            return Summary(current: current, best: best, unit: .weeks, todayValue: todayValue,
                           doneToday: isMet(habit, value: todayValue), thisWeek: weekMet)
        }
    }

    // MARK: Consistency grid

    public enum DayState: Sendable { case done, partial, missed, skipped, open, future }

    public struct GridDay: Identifiable, Sendable {
        public let date: Date
        public let state: DayState
        /// 0…1 completion; for the combined grid the share of due habits met.
        public let level: Double
        public var id: Date { date }
    }

    /// The days of the last `weeks` calendar weeks (oldest first, week by week), ending with the current week.
    public static func gridDays(weeks: Int, today: Date, calendar cal: Calendar) -> [Date] {
        let thisWeek = cal.dateInterval(of: .weekOfYear, for: today)!.start
        let start = cal.date(byAdding: .weekOfYear, value: -(max(1, weeks) - 1), to: thisWeek)!
        return (0..<(max(1, weeks) * 7)).map {
            cal.startOfDay(for: cal.date(byAdding: .day, value: $0, to: start)!)
        }
    }

    public static func grid(_ habit: Habit, auto: [Date: Double], weeks: Int, today: Date, calendar cal: Calendar) -> [GridDay] {
        let today = cal.startOfDay(for: today)
        return gridDays(weeks: weeks, today: today, calendar: cal).map { d in
            if d > today { return GridDay(date: d, state: .future, level: 0) }
            if habit.skips.contains(d) { return GridDay(date: d, state: .skipped, level: 0) }
            let v = value(habit, on: d, auto: auto)
            if isMet(habit, value: v) { return GridDay(date: d, state: .done, level: 1) }
            let goal = habit.target == .check ? 1 : max(1, habit.targetValue)
            if v > 0 { return GridDay(date: d, state: .partial, level: min(0.99, v / goal)) }
            let due = habit.schedule != .timesPerWeek && isDue(habit, on: d, calendar: cal) && d < today
            return GridDay(date: d, state: due ? .missed : .open, level: 0)
        }
    }

    /// Share of scheduled habits met per day across all habits.
    public static func combinedGrid(_ habits: [Habit], auto: [UUID: [Date: Double]], weeks: Int, today: Date, calendar cal: Calendar) -> [GridDay] {
        let today = cal.startOfDay(for: today)
        return gridDays(weeks: weeks, today: today, calendar: cal).map { d in
            if d > today { return GridDay(date: d, state: .future, level: 0) }
            let due = habits.filter { firstDay($0, auto: auto[$0.id] ?? [:], calendar: cal) <= d }
                .filter { isDue($0, on: d, calendar: cal) && !$0.skips.contains(d) }
            guard !due.isEmpty else { return GridDay(date: d, state: .open, level: 0) }
            let met = due.filter { isMet($0, value: value($0, on: d, auto: auto[$0.id] ?? [:])) }.count
            let level = Double(met) / Double(due.count)
            return GridDay(date: d, state: met == due.count ? .done : met > 0 ? .partial : .open, level: level)
        }
    }
}
