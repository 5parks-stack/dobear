import Foundation
import DoBearCore

/// The shareable Focus Clock: when the user's live focus happens, as 24 petals, and the bear it makes them.
/// It shows when they focus, not when they work best.
public struct BearClock: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case dawn, day, dusk, night }
    public enum Stage: Equatable, Sendable {
        /// Fewer than three focus days: no card yet.
        case soon(daysLeft: Int)
        /// Three to nine focus days: petals without a type.
        case first
        /// Ten focus days or more. The stretch starts at `start` and lasts four hours.
        case typed(Kind, start: Int)
    }

    public static let firstCardDays = 3
    /// The same bar as the "Ten focus days" achievement.
    public static let typeDays = Achievements.focusDaysNeeded
    public static let stretchHours = 4

    /// Focus in each hour of the day (0...23) as a share of the busiest hour, 0...1.
    public let petals: [Double]
    public let focusDays: Int
    public let stage: Stage

    public init(sessions: [FocusSession], through now: Date, calendar: Calendar = AppCalendar.current) {
        let seconds = Self.secondsByHour(sessions, through: now, calendar: calendar)
        let most = seconds.max() ?? 0
        petals = seconds.map { most > 0 ? Double($0) / Double(most) : 0 }
        focusDays = Achievements.focusDays(sessions, through: now, calendar: calendar).count
        if focusDays < Self.firstCardDays {
            stage = .soon(daysLeft: Self.firstCardDays - focusDays)
        } else if focusDays >= Self.typeDays, let start = Self.stretchStart(seconds) {
            stage = .typed(Self.kind(start: start), start: start)
        } else {
            stage = .first
        }
    }

    /// Live focus only: finished sessions, pauses taken out and spread evenly over the session, as in the season recap.
    /// Whole seconds, so ties are real ties.
    static func secondsByHour(_ sessions: [FocusSession], through now: Date, calendar: Calendar) -> [Int] {
        var hours = Array(repeating: 0.0, count: 24)
        var seen = Set<UUID>()
        let finished = sessions.filter { seen.insert($0.id).inserted && ($0.end ?? .distantFuture) <= now }
        TimeCredit.forEachFocusSpan(finished) { _, from, end, work, duration in
            let share = work / duration
            var cursor = from
            while cursor < end, let hour = calendar.dateInterval(of: .hour, for: cursor), hour.end > cursor {
                let next = min(end, hour.end)
                hours[calendar.component(.hour, from: cursor)] += next.timeIntervalSince(cursor) * share
                cursor = next
            }
        }
        return hours.map { Int($0.rounded()) }
    }

    /// "Your type is the four-hour stretch holding the most of your focus time."
    /// The stretch may run past midnight. On a tie, the one with more in its middle two hours wins, then the later start.
    static func stretchStart(_ seconds: [Int]) -> Int? {
        guard seconds.count == 24, seconds.contains(where: { $0 > 0 }) else { return nil }
        func sum(_ from: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 + seconds[(from + $1) % 24] } }
        return (0..<24).max { (sum($0, 4), sum($0 + 1, 2), $0) < (sum($1, 4), sum($1 + 1, 2), $1) }
    }

    /// By the middle of the stretch: 5 to 10 is Dawn, 10 to 17 Day, 17 to 21 Dusk and the rest Night.
    static func kind(start: Int) -> Kind {
        switch (start + stretchHours / 2) % 24 {
        case 5..<10: .dawn
        case 10..<17: .day
        case 17..<21: .dusk
        default: .night
        }
    }
}
