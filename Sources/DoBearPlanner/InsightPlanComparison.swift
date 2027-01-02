import Foundation
import DoBearCore

/// The chart and the lead use the same goal-credit rule. The final week is the selected week.
public struct InsightPlanComparison {
    public struct Gap {
        public let goal: Goal
        public let plannedMinutes: Int
        public let creditedMinutes: Int
        public var difference: Int { creditedMinutes - plannedMinutes }
    }

    public let rows: [InsightStats.GoalWeek]
    public let largest: Gap?

    public init(goals: [Goal], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession],
                weeks: [DateInterval], now: Date) {
        let visible = goals.filter { !$0.isDeleted && !$0.archived && !$0.isSupportArea }
        let begun = weeks.filter { $0.start < now }
        // A protected window is a container. Its contents already count toward the plan.
        let work = blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.end > $0.start }
        // The plan counts up to now, plus blocks ticked before their time: their hours are done, as on Goals.
        let due = work.compactMap { block -> Block? in
            guard block.completedAt == nil, block.end > now else { return block }
            var part = block
            part.end = max(block.start, now)
            return part
        }
        let values = InsightStats.plannedVsActual(goals: visible, tasks: tasks, blocks: work, planned: due,
                                                  sessions: sessions, weeks: begun)
        rows = values
        guard let selected = weeks.last, selected.start < now else { largest = nil; return }

        // Don't call out an unfinished block while its work can still be recorded.
        let underway = Set(work.compactMap { block -> UUID? in
            guard now < selected.end, block.start <= now, now < block.end, block.completedAt == nil else { return nil }
            return block.goalId
        })
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var best: Gap?
        for row in values where row.weekStart == selected.start && !underway.contains(row.goalId) {
            guard let goal = byID[row.goalId], row.plannedHours > 0,
                  abs(row.actualHours - row.plannedHours) * 3600 >= 1800 else { continue }
            let gap = Gap(goal: goal, plannedMinutes: Int((row.plannedHours * 60).rounded()),
                          creditedMinutes: Int((row.actualHours * 60).rounded()))
            // Keep display order on ties. Never compare percentages against an absent plan.
            if gap.plannedMinutes > 0, abs(gap.difference) > abs(best?.difference ?? 0) { best = gap }
        }
        largest = best
    }
}
