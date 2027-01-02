import Foundation
import DoBearCore

/// One small question a goal kind asks today ("Got your result?", "Check in", "Log an attempt"). Shown in Today's
/// For today card only, at most `GoalAsks.dailyCap` a day, never as a notification. Pure and AI-free.
public struct GoalAsk: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        /// Outcome: the result is due (`GoalKindRules.resultAskDue`).
        case result
        /// Outcome: an exam today, tomorrow or in two days.
        case examSoon
        /// Keep-up: no check-in for a week.
        case checkIn
        /// Stretch: fewer attempts than the weekly aim, past midweek.
        case attempt
        /// Project: no work for three weeks (`GoalKindRules.projectStalled`).
        case stalled
    }
    /// Stable per kind, goal and day, so a dismissal lasts the day.
    public let id: String
    public let kind: Kind
    public let goalId: UUID
    public let title: String
    public let detail: String
    /// The one button: "Log result", "Check in", "Log attempt", "Open goal".
    public let action: String
    public let weight: Int
}

public enum GoalAsks {
    public static let dailyCap = 2

    /// Today's asks for the goals of `seasonID` (nil = every goal), highest weight first, without `dismissed` ids,
    /// capped at `cap`.
    public static func today(data: AppData, seasonID: UUID?, now: Date, calendar: Calendar = AppCalendar.current,
                             dismissed: Set<String> = [], cap: Int = dailyCap) -> [GoalAsk] {
        today(goals: data.goals, milestones: data.milestones, tasks: data.tasks, blocks: data.blocks,
              sessions: data.sessions, log: data.goalLogList, seasonID: seasonID, now: now, calendar: calendar,
              dismissed: dismissed, cap: cap)
    }

    public static func today(goals: [Goal], milestones: [Milestone], tasks: [TaskItem], blocks: [Block],
                             sessions: [FocusSession], log: [GoalLogEntry], seasonID: UUID?, now: Date,
                             calendar cal: Calendar = AppCalendar.current, dismissed: Set<String> = [],
                             cap: Int = dailyCap) -> [GoalAsk] {
        let today = cal.startOfDay(for: now)
        let dayKey = String(Int(today.timeIntervalSince1970))
        let liveLog = log.filter { !$0.isDeleted }
        var out: [GoalAsk] = []
        func add(_ kind: GoalAsk.Kind, _ g: Goal, _ title: String, _ detail: String, _ action: String, _ weight: Int) {
            out.append(GoalAsk(id: "ask.\(kind.rawValue).\(g.id).\(dayKey)", kind: kind, goalId: g.id, title: title,
                               detail: detail, action: action, weight: weight))
        }
        for g in goals where !g.isDeleted && !g.archived && (seasonID == nil || g.seasonId == seasonID) {
            switch g.goalKind {
            case .standard:
                continue
            case .outcome:
                if GoalKindRules.resultAskDue(goal: g, milestones: milestones, now: now, calendar: cal) {
                    add(.result, g, "Got your result?", g.title, "Log result", 90)
                } else if !g.isCompleted, !g.isPaused,
                          OutcomeTimeline.phase(goal: g, milestones: milestones, now: now, calendar: cal) == .preparing,
                          let exam = OutcomeTimeline.nextExam(goal: g, milestones: milestones, now: now, calendar: cal),
                          let due = exam.dueDate {
                    let days = cal.dateComponents([.day], from: today, to: cal.startOfDay(for: due)).day ?? 99
                    guard (0...2).contains(days) else { continue }
                    let when = days == 0 ? "today" : days == 1 ? "tomorrow" : "in 2 days"
                    add(.examSoon, g, "\(exam.title) \(when)", g.title, "Open goal", 80)
                }
            case .keepUp:
                guard !g.isCompleted, !g.isPaused else { continue }
                let last = GoalKindRules.checkIns(goal: g.id, log: liveLog).last?.date
                let since = last ?? (g.startDate ?? g.createdAt)
                let days = cal.dateComponents([.day], from: cal.startOfDay(for: since), to: today).day ?? 0
                guard days >= 7 else { continue }
                add(.checkIn, g, "Check in: \(g.title)", last == nil ? "No check-ins yet." : "Last check-in \(days) days ago.",
                    "Check in", 60)
            case .stretch:
                guard !g.isCompleted, !g.isPaused, let target = g.targetValue, target > 0,
                      let week = cal.dateInterval(of: .weekOfYear, for: now) else { continue }
                let elapsed = now.timeIntervalSince(week.start) / week.duration
                guard elapsed >= 0.5 else { continue }
                let done = liveLog.filter { $0.goalId == g.id && $0.kind == .attempt && week.includes($0.date) }.count
                guard Double(done) < target else { continue }
                add(.attempt, g, "Log an attempt: \(g.title)", "\(done) of \(Int(target)) this week.", "Log attempt", 50)
            case .project:
                guard !g.isCompleted,
                      GoalKindRules.projectStalled(goal: g, blocks: blocks, sessions: sessions, tasks: tasks, now: now)
                else { continue }
                add(.stalled, g, "No work on \(g.title) for 3 weeks", "", "Open goal", 40)
            }
        }
        return Array(out.filter { !dismissed.contains($0.id) }
            .sorted { ($0.weight, $1.title) > ($1.weight, $0.title) }
            .prefix(max(0, cap)))
    }
}
