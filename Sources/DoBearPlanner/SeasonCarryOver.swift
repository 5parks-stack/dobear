import Foundation
import DoBearCore

/// Moving unfinished goals into a new season, and how the recap describes a goal of each kind. Pure.
public enum SeasonCarryOver {
    public struct Candidate: Identifiable, Equatable, Sendable {
        public var goal: Goal
        /// Keep-up and running project goals start ticked; outcomes and standard goals start unticked.
        public var preselected: Bool
        public var id: UUID { goal.id }
    }

    /// The season that ended most recently before `start` (the one a new season follows).
    public static func previousSeason(before start: Date, seasons: [Season]) -> Season? {
        seasons.filter { !$0.isDeleted && $0.start < start }.max { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Unfinished goals of `season` that could move on: not deleted, archived or completed, and not an outcome whose
    /// result is logged. Ordered keep-up, project, stretch, standard, outcome, then by title.
    public static func candidates(from season: UUID?, goals: [Goal]) -> [Candidate] {
        guard let season else { return [] }
        let order: [GoalKind] = [.keepUp, .project, .stretch, .standard, .outcome]
        return goals.filter { g in
            !g.isDeleted && !g.archived && !g.isCompleted && g.seasonId == season
                && !(g.goalKind == .outcome && g.result != nil)
        }
        .sorted {
            let a = order.firstIndex(of: $0.goalKind) ?? 9, b = order.firstIndex(of: $1.goalKind) ?? 9
            return (a, $0.title.lowercased()) < (b, $1.title.lowercased())
        }
        .map { Candidate(goal: $0, preselected: $0.goalKind == .keepUp || ($0.goalKind == .project && !$0.isPaused)) }
    }

    /// Moves the chosen goals to `season`. A start or end date that falls before the new season begins is cleared, so
    /// the goal's window can't sit outside its season. Returns the ids actually moved.
    @discardableResult
    public static func apply(_ ids: Set<UUID>, to season: Season, in data: inout AppData, now: Date) -> [UUID] {
        var moved: [UUID] = []
        for i in data.goals.indices where ids.contains(data.goals[i].id) && !data.goals[i].isDeleted
            && data.goals[i].seasonId != season.id {
            data.goals[i].seasonId = season.id
            if let s = data.goals[i].startDate, s < season.start { data.goals[i].startDate = nil }
            if let e = data.goals[i].endDate, e < season.start { data.goals[i].endDate = nil }
            data.goals[i].updatedAt = now
            moved.append(data.goals[i].id)
        }
        return moved
    }

    /// True once `season` is over and no other live season covers `now` (so Today can offer the recap).
    public static func seasonEnded(_ season: Season?, seasons: [Season], now: Date) -> Bool {
        guard let season, season.end <= now else { return false }
        return !seasons.contains { !$0.isDeleted && $0.start <= now && now < $0.end }
    }
}

extension GoalKindRules {
    /// The hours to show under `recapLine`: only for the goals whose line leaves them out (keep-up goals and outcomes with
    /// a result), so they never appear twice.
    public static func recapHoursBelow(goal: Goal, hours: Double) -> String? {
        switch goal.goalKind {
        case .keepUp: TimeFormat.duration(hours: hours)
        case .outcome where goal.result != nil && goal.result?.noResult != true: TimeFormat.duration(hours: hours)
        case .standard, .outcome, .stretch, .project: nil
        }
    }

    /// The recap's one-line summary of a goal for its season: the result for outcomes, time in range for keep-up,
    /// attempts for stretch, shipped work for projects, hours and progress for standard goals.
    public static func recapLine(goal: Goal, season: DateInterval, log: [GoalLogEntry], hours: Double,
                                 fraction: Double) -> String {
        let entries = log.filter { !$0.isDeleted && $0.goalId == goal.id && season.contains($0.date) }
        let h = TimeFormat.duration(hours: hours)
        switch goal.goalKind {
        case .standard:
            return "\(h) · " + Percent.text(fraction.isFinite ? max(0, min(1, fraction)) : 0)
        case .outcome:
            guard let r = goal.result else { return "Awaiting result · \(h)" }
            if r.noResult == true { return "No result · \(h)" }
            let target = goal.targetText.map { " (target \($0))" } ?? ""
            return "\(r.verdict) · \(r.text)\(target)"
        case .keepUp:
            let checks = entries.filter { $0.kind == .checkIn && $0.value != nil }
            guard !checks.isEmpty else { return "No check-ins" }
            let inside = checks.filter { inBand($0.value!, goal: goal) }.count
            return "In range \(inside) of \(checks.count)"
        case .stretch:
            let n = entries.filter { $0.kind == .attempt }.count
            return "\(n) attempt\(n == 1 ? "" : "s") · \(h)"
        case .project:
            let n = entries.filter { $0.kind == .shipped }.count
            return n > 0 ? "Shipped \(n) · \(h)" : h
        }
    }
}
