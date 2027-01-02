import Foundation
import DoBearCore

/// A projection of dated records. No persisted unlock state or clock dependencies.
public enum Achievements {
    public enum Kind: String, Hashable, Sendable {
        case outcome = "First outcome hit"
        case shipped = "Project shipped"
        case reviews = "Four review weeks"
        case focus = "Ten focus days"
        case range = "A month in range"
    }

    public struct Mark: Identifiable, Equatable, Sendable {
        public let id: Kind
        public let date: Date
        public let evidence: String
    }

    public static let focusDaysNeeded = 10

    /// Days with 25 minutes or more of real focus (credited ticks don't count), oldest first.
    public static func focusDays(_ sessions: [FocusSession], through now: Date, calendar cal: Calendar) -> [Date] {
        var focused: [Date: Double] = [:]
        for s in sessions where !s.isDeleted && s.credited != true {
            guard let end = s.end, end <= now else { continue }
            focused[cal.startOfDay(for: s.start), default: 0] += TimeCredit.workSeconds(s)
        }
        return focused.filter { $0.value >= 25 * 60 }.keys.sorted()
    }

    public static func earned(_ data: AppData, through now: Date, calendar cal: Calendar) -> [Mark] {
        var marks: [Kind: Mark] = [:]
        func offer(_ kind: Kind, _ date: Date, _ evidence: String) {
            guard date <= now else { return }
            if let old = marks[kind], old.date < date || (old.date == date && old.evidence <= evidence) { return }
            marks[kind] = Mark(id: kind, date: date, evidence: evidence)
        }

        let logs = Dictionary(grouping: data.goalLogList.filter { !$0.isDeleted && $0.date <= now }, by: \.goalId)
        for goal in data.goals where !goal.isDeleted {
            switch goal.goalKind {
            case .outcome:
                if let r = goal.result, r.hit == true, r.noResult != true {
                    offer(.outcome, r.date, [goal.title, r.text].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            case .project:
                for item in logs[goal.id] ?? [] where item.kind == .shipped {
                    offer(.shipped, item.date, [goal.title, item.text].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            case .keepUp:
                guard goal.bandMin != nil || goal.bandMax != nil else { continue }
                let checks = GoalKindRules.checkIns(goal: goal.id, log: logs[goal.id] ?? [])
                let months = Dictionary(grouping: checks) { cal.dateInterval(of: .month, for: $0.date)?.start }
                for (start, entries) in months {
                    // Require a check in every rolling seven-day span of a closed calendar month.
                    guard let start, let month = cal.dateInterval(of: .month, for: start), month.end <= now,
                          entries.allSatisfy({ $0.value.map { $0.isFinite && GoalKindRules.inBand($0, goal: goal) } == true }),
                          let last = cal.date(byAdding: .day, value: -1, to: month.end) else { continue }
                    let days = entries.compactMap { cal.dateComponents([.day], from: start, to: cal.startOfDay(for: $0.date)).day }
                    guard let first = days.first, let final = days.last,
                          let length = cal.range(of: .day, in: .month, for: start)?.count,
                          first < 7, length - final <= 7,
                          zip(days, days.dropFirst()).allSatisfy({ $1 - $0 <= 7 }) else { continue }
                    offer(.range, last, "\(goal.title) · \(entries.count) check-ins in range")
                }
            default: break
            }
        }
        var weeks = Set<Date>()
        for entry in data.reflections.filter({ !$0.isDeleted && !$0.writtenByCoach && $0.kind == .weekly && $0.date <= now }).sorted(by: { $0.date < $1.date }) {
            if let week = cal.dateInterval(of: .weekOfYear, for: entry.date)?.start,
               weeks.insert(week).inserted, weeks.count == 4 {
                offer(.reviews, entry.date, "Weekly reviews saved in 4 distinct weeks")
                break
            }
        }
        let days = focusDays(data.sessions, through: now, calendar: cal)
        if days.count >= focusDaysNeeded { offer(.focus, days[focusDaysNeeded - 1], "25 min of focus on 10 days") }
        return marks.values.sorted { $0.date == $1.date ? $0.id.rawValue < $1.id.rawValue : $0.date < $1.date }
    }
}
