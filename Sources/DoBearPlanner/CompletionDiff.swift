import Foundation
import DoBearCore

/// What the user just finished, read from the data before and after one change. Feedback (chime, haptic, burst)
/// comes from this diff, so every path that completes something celebrates it the same way, and none can forget to.
public enum CompletionDiff {
    public enum Kind: Int, Comparable, Sendable {
        case part, habit, task, milestone, goal
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Event: Equatable, Sendable {
        public let kind: Kind
        /// The goal to tint the burst with, when there is one.
        public let goalId: UUID?
        /// The habit's own colour, for habit check-ins.
        public let colorIndex: Int?
    }

    /// Completions that happened between `before` and `after`, biggest first. Untouched collections cost nothing.
    public static func events(before: AppData, after: AppData) -> [Event] {
        var out: [Event] = []
        if before.tasks != after.tasks {
            let old = Dictionary(before.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // A habit's generated task follows its check-in; the habit event below speaks for both.
            for t in after.tasks where !t.isDeleted && t.habitId == nil {
                guard let o = old[t.id] else { continue }
                if t.isDone && !o.isDone {
                    out.append(Event(kind: .task, goalId: t.goalId, colorIndex: nil))
                } else if !t.isDone, t.subtasks.filter(\.isDone).count > o.subtasks.filter(\.isDone).count {
                    out.append(Event(kind: .part, goalId: t.goalId, colorIndex: nil))
                }
            }
        }
        if before.blocks != after.blocks {
            // Blocks with no task (focus or routine time) complete on their own.
            let old = Dictionary(before.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for b in after.blocks where b.taskId == nil && b.completedAt != nil && !b.isDeleted {
                if let o = old[b.id], o.completedAt == nil { out.append(Event(kind: .task, goalId: b.goalId, colorIndex: nil)) }
            }
        }
        if before.milestones != after.milestones {
            let old = Dictionary(before.milestones.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for m in after.milestones where m.isDone && !m.isDeleted {
                if let o = old[m.id], !o.isDone { out.append(Event(kind: .milestone, goalId: m.goalId, colorIndex: nil)) }
            }
        }
        if before.goals != after.goals {
            let old = Dictionary(before.goals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for g in after.goals where g.isCompleted && !g.isDeleted {
                if let o = old[g.id], !o.isCompleted { out.append(Event(kind: .goal, goalId: g.id, colorIndex: nil)) }
            }
        }
        if before.habits != after.habits {
            let old = Dictionary((before.habits ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for h in after.habits ?? [] where !h.isDeleted {
                guard let o = old[h.id], o.completions != h.completions else { continue }
                let newlyMet = h.completions.contains { day, value in
                    HabitStats.isMet(h, value: value) && !HabitStats.isMet(h, value: o.completions[day] ?? 0)
                }
                if newlyMet { out.append(Event(kind: .habit, goalId: nil, colorIndex: h.colorIndex)) }
            }
        }
        return out.sorted { $0.kind > $1.kind }
    }
}
