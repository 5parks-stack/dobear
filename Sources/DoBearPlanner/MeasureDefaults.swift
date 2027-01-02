import Foundation
import DoBearCore

/// Q15: setup asks each goal for one Measure, preselected by goal type, so its progress bar measures what the user chose.
/// Sessions are stored as the existing `count` measure with the unit "sessions".
public enum MeasureChoice: String, Codable, Sendable, CaseIterable {
    case hours, milestones, sessions, count
    public var label: String {
        switch self {
        case .hours: "Hours"
        case .milestones: "Milestones"
        case .sessions: "Sessions"
        case .count: "Count"
        }
    }

    /// The sensible default: a number the user gave → count; weekly sessions (habit-style) → sessions; projects and
    /// exams → milestones; standard goals → hours; stretch and keep-up goals → count.
    public static func suggested(kind: GoalKind, target: Double?, weeklySessions: Int) -> MeasureChoice {
        if let target, target > 0 { return .count }
        if weeklySessions > 0 { return .sessions }
        switch kind {
        case .standard: return .hours
        case .project, .outcome: return .milestones
        case .stretch, .keepUp: return .count
        }
    }

    /// The stored measure.
    public var measure: GoalMeasure {
        switch self {
        case .hours: .hours
        case .milestones: .milestones
        case .sessions, .count: .count
        }
    }

    /// Writes the choice onto a goal: measure, target and unit. Missing targets come from the setup answers
    /// (weekly hours or sessions over the season's weeks).
    public func apply(to goal: inout Goal, target: Double?, unit: String, weeklyHours: Double?, weeklySessions: Int, weeks: Int) {
        goal.progressMeasure = measure
        switch self {
        case .hours:
            goal.targetHours = target ?? weeklyHours.map { $0 * Double(max(1, weeks)) }
            goal.targetValue = nil; goal.unit = nil
        case .milestones:
            goal.targetHours = nil; goal.targetValue = nil; goal.unit = nil
        case .sessions:
            goal.targetValue = target ?? (weeklySessions > 0 ? Double(weeklySessions * max(1, weeks)) : nil)
            goal.unit = "sessions"; goal.targetHours = nil
        case .count:
            goal.targetValue = target
            goal.unit = unit.trimmingCharacters(in: .whitespaces).isEmpty ? nil : unit
            goal.targetHours = nil
        }
    }
}
