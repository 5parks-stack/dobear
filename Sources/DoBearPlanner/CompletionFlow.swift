import Foundation
import DoBearCore

/// The data side of every completion, with no UI: what ticking a task, a block or a milestone does to the data.
/// The app's `Actions` wraps each one in a single undoable `mutate` and adds the mirror and toast. Keeping the rules
/// here means every surface gives the same result and the flows can be unit-tested.
public enum CompletionFlow {
    /// Complete or reopen a task: its either/or group and linked blocks follow. Returns the milestone/goal cascade.
    @discardableResult
    public static func setTaskDone(_ taskId: UUID, done: Bool, in d: inout AppData, now: Date, cascade: Bool = true) -> [MilestoneRules.Change] {
        let r = TaskRules.setDone(taskId, done: done, tasks: d.tasks, blocks: d.blocks, now: now)
        for t in r.tasks { if let i = d.tasks.firstIndex(where: { $0.id == t.id }) { var t = t; t.updatedAt = now; d.tasks[i] = t } }
        for b in r.blocks { if let i = d.blocks.firstIndex(where: { $0.id == b.id }) { d.blocks[i] = b } }
        return cascade ? MilestoneRules.cascade(&d, now: now) : []
    }

    /// Complete or reopen a calendar block. Its task (and the task's other blocks) follow. Completing with no focus
    /// recorded credits the planned time (shown as credited, never as focus); reopening removes that credit.
    /// A block already in the requested state is left alone, so old work is never re-dated.
    @discardableResult
    public static func setBlockDone(_ blockId: UUID, done: Bool, in d: inout AppData, now: Date, cascade: Bool = true) -> [MilestoneRules.Change] {
        guard let bi = d.blocks.firstIndex(where: { $0.id == blockId }), d.blocks[bi].kind != .hold,
              (d.blocks[bi].completedAt != nil) != done else { return [] }
        let current = d.blocks[bi]
        d.blocks[bi].completedAt = done ? now : nil
        d.blocks[bi].updatedAt = now
        let owner = current.taskId.flatMap { id in d.tasks.first { $0.id == id } }
        if let owner, !owner.isDeleted {
            let id = owner.id
            let r = TaskRules.setDone(id, done: done, tasks: d.tasks, blocks: d.blocks, now: now)
            for t in r.tasks { if let i = d.tasks.firstIndex(where: { $0.id == t.id }) { var t = t; t.updatedAt = now; d.tasks[i] = t } }
            for b in r.blocks { if let i = d.blocks.firstIndex(where: { $0.id == b.id }) { d.blocks[i] = b } }
        }
        if done {
            if let s = FocusCredit.session(title: current.title, taskId: current.taskId, blockId: current.id, goalId: current.goalId,
                                           minutes: current.minutes, completedAt: min(now, current.end), sessions: d.sessions) {
                d.sessions.append(s)
            }
        } else {
            for i in d.sessions.indices
            where d.sessions[i].blockId == current.id && d.sessions[i].credited == true && d.sessions[i].deletedAt == nil {
                d.sessions[i].deletedAt = now
                d.sessions[i].updatedAt = now
            }
            // Deleted work kept this block as history. Once unticked, apply the same rule as on reopening.
            if let owner, let deletion = owner.deletedAt {
                DataStore.dropOpenBlocks(of: [owner.id], in: &d, now: now, deletion: deletion)
            } else if current.taskId == nil, let id = current.goalId, d.goals.contains(where: { $0.id == id && $0.isDeleted }) {
                DataStore.dropOpenBlocks(of: [], goals: [id], in: &d, now: now)
            }
        }
        return cascade ? MilestoneRules.cascade(&d, now: now) : []
    }

    /// Check or uncheck a milestone by hand. Checking clears the auto flag; unchecking one the rule completed records
    /// that the user declined it, so the rule doesn't re-complete it straight away.
    @discardableResult
    public static func setMilestoneDone(_ id: UUID, done: Bool, in d: inout AppData, now: Date, cascade: Bool = true) -> [MilestoneRules.Change] {
        guard let i = d.milestones.firstIndex(where: { $0.id == id }), d.milestones[i].isDone != done else { return [] }
        let wasAuto = d.milestones[i].autoCompleted == true
        d.milestones[i].isDone = done
        d.milestones[i].autoCompleted = done ? nil : (wasAuto ? false : nil)
        d.milestones[i].updatedAt = now
        return cascade ? MilestoneRules.cascade(&d, now: now) : []
    }

    /// Complete or reopen a goal by hand. Reopening marks it declined so the rule leaves it open.
    public static func setGoalDone(_ id: UUID, done: Bool, in d: inout AppData, now: Date) {
        guard let i = d.goals.firstIndex(where: { $0.id == id }), d.goals[i].isCompleted != done else { return }
        d.goals[i].completedAt = done ? now : nil
        d.goals[i].autoCompleted = done ? nil : false
        d.goals[i].updatedAt = now
    }
}
