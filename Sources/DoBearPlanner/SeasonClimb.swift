import Foundation
import DoBearCore

/// The shareable Season Climb. Left to right is time; height is the share of the planned milestones finished by that date.
/// Every goal counts the same, and its milestones share it by weight, so splitting a milestone gains no height.
public struct SeasonClimb: Equatable, Sendable {
    public struct Flag: Identifiable, Equatable, Sendable {
        /// The milestone.
        public let id: UUID
        public let goalId: UUID
        public let colorIndex: Int
        /// 0 is the season's first day and 1 its end.
        public let time: Double
        /// Height once this milestone is finished, 0...1.
        public let height: Double
    }
    public struct Route: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let colorIndex: Int
        public let flags: Int
    }

    /// In the order they were finished. Flags from one day share the same `time`.
    public let flags: [Flag]
    /// The goals on the climb, in goal order.
    public let goals: [Route]
    /// Where the bear is, 0...1.
    public let time: Double
    /// Weeks so far, counting the current one, or the season's length once it has finished.
    public let weeks: Int
    /// The middle of each full week that has passed without a finished milestone.
    public let quietWeeks: [Double]
    public let isFinished: Bool
    /// One of four, fixed for the season, so each season gets its own colours.
    public let palette: Int

    public var height: Double { flags.last?.height ?? 0 }
    public var isBaseCamp: Bool { flags.isEmpty }
    /// Every planned milestone is finished, even if the season is still running.
    public var isAtTop: Bool { height >= 1 }

    /// nil when no goal in the season has a milestone. Private, archived, deleted and support goals are left out entirely:
    /// the picture is for other people, so a private goal must not even add a flag.
    public init?(season: Season, goals: [Goal], milestones: [Milestone], now: Date, calendar: Calendar = AppCalendar.current) {
        let first = calendar.startOfDay(for: season.start)
        func day(_ date: Date) -> Int { calendar.dateComponents([.day], from: first, to: calendar.startOfDay(for: date)).day ?? 0 }
        let total = max(1, day(season.end))
        let through = min(now, season.end)
        let done = season.end <= now
        let today = min(total - 1, max(0, day(now)))
        func position(_ day: Int) -> Double { (Double(min(total - 1, max(0, day))) + 0.5) / Double(total) }

        var routes = [Route](), finishes = [(milestone: Milestone, goal: Goal, date: Date, gain: Double, order: Int)]()
        let climbing = goals.filter {
            $0.seasonId == season.id && !$0.isDeleted && !$0.archived && !$0.isPrivate && !$0.isSupportArea
        }.compactMap { goal -> (Goal, [Milestone])? in
            let planned = MilestoneRules.ordered(milestones, goal: goal.id)
            return planned.isEmpty ? nil : (goal, planned)
        }
        guard !climbing.isEmpty else { return nil }
        for (goal, planned) in climbing {
            let weights = MilestoneRules.effectiveWeights(planned)
            let sum = weights.values.reduce(0, +)
            var count = 0
            for m in planned {
                guard let date = m.doneDate, date <= through else { continue }
                let share = sum > 0 ? (weights[m.id] ?? 0) / sum : 1 / Double(planned.count)
                finishes.append((m, goal, date, share / Double(climbing.count), finishes.count))
                count += 1
            }
            routes.append(Route(id: goal.id, title: goal.title, colorIndex: goal.colorIndex, flags: count))
        }
        finishes.sort { ($0.date, $0.order) < ($1.date, $1.order) }

        let everything = finishes.count == climbing.reduce(0) { $0 + $1.1.count }
        var climbed = 0.0, planted = [Flag]()
        for (i, f) in finishes.enumerated() {
            climbed = everything && i == finishes.count - 1 ? 1 : min(1, climbed + f.gain)
            planted.append(Flag(id: f.milestone.id, goalId: f.goal.id, colorIndex: f.goal.colorIndex,
                                time: position(day(f.date)), height: climbed))
        }
        flags = planted
        self.goals = routes
        isFinished = done
        palette = withUnsafeBytes(of: season.id.uuid) { $0.reduce(0) { $0 + Int($1) } } % 4
        time = done ? 1 : now < season.start ? 0 : position(today)
        weeks = done ? (total + 6) / 7 : today / 7 + 1

        let busy = Set(finishes.map { max(0, day($0.date)) / 7 })
        let passed = done ? total / 7 : now < season.start ? 0 : today / 7
        quietWeeks = (0..<passed).filter { !busy.contains($0) }.map { (Double($0 * 7) + 3.5) / Double(total) }
    }
}
