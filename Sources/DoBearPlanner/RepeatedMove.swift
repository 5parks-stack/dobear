import Foundation
import DoBearCore

/// Alternatives for a pending move of a block that has already moved at least twice.
public struct RepeatedMove {
    public let count: Int
    public let betterTime: [ChangeOp]
    public let split: [ChangeOp]

    private static func eligible(_ op: ChangeOp, _ plan: ChangeSet, _ input: PlanningInput) -> (Block, TaskItem, Int)? {
        guard plan.source == .rule, op.kind == .move, op.resizeAllowed != true,
              let before = op.before, let after = op.after, before.id == after.id,
              before.start != after.start, before.duration == after.duration, !after.isPinned,
              !after.isDeleted, after.completedAt == nil, after.kind == .task, after.subtaskId == nil,
              let block = input.blocks.first(where: { $0.id == before.id }),
              let count = block.moveCount, count >= 2, ChangeSetAcceptance.sameSlot(block, before),
              block.kind == .task, !block.isPinned, block.completedAt == nil, block.subtaskId == nil,
              block.duration > 0, block.duration == Double(block.minutes) * 60,
              let id = block.taskId, after.taskId == id,
              let task = input.tasks.first(where: { $0.id == id }),
              task.habitId == nil, task.routine == nil, TaskParts.allocatedMinutes(task) == nil,
              input.eligibility.suggestable(task, allowScheduled: true),
              !input.milestones.contains(where: { $0.id == task.milestoneId && $0.isPinned && !$0.isDeleted }),
              !input.blocks.contains(where: { !$0.isDeleted && $0.kind == .protected &&
                  $0.start < block.end && block.start < $0.end }) else { return nil }

        return (block, task, count)
    }

    public static func applies(to op: ChangeOp, in plan: ChangeSet, input: PlanningInput) -> Bool {
        eligible(op, plan, input) != nil
    }

    public static func options(for op: ChangeOp, in plan: ChangeSet, input: PlanningInput) -> RepeatedMove? {
        guard let (block, original, count) = eligible(op, plan, input), let after = op.after else { return nil }
        var task = original
        // Reserve both live and proposed slots so partial selection cannot create a dependency.
        var search = input
        search.blocks += plan.ops.compactMap(\.after)
        if let day = plan.restDay {
            search.preferences.restDays = (search.preferences.restDays ?? []).union([input.calendar.startOfDay(for: day)])
        }
        let cal = input.calendar
        let end = cal.date(byAdding: .day, value: 7, to: input.now)!
        let due = input.deadline(for: task)
        search.interval = DateInterval(start: input.now, end: due > input.now ? min(end, due) : end)
        // Rank the existing block's exact length, independent of the parent task's estimate.
        task.progress = nil
        task.estimateMinutes = block.minutes
        func move(to slot: DateInterval, reason: String) -> ChangeOp {
            var moved = block
            moved.start = slot.start
            moved.end = slot.end
            var change = ChangeOp(id: op.id, kind: .move, before: block, after: moved, reason: reason)
            if moved.duration != block.duration { change.resizeAllowed = true }
            return change
        }
        var better = [ChangeOp]()
        if let candidate = FindTime.candidates(for: task, input: search).first, let slot = candidate.chunks.first,
           slot.duration == block.duration, slot.start != after.start, slot.start != block.start {
            better = [move(to: slot, reason: candidate.reason)]
        }
        var split = [ChangeOp]()
        let firstMinutes = block.minutes / 2
        if firstMinutes >= max(1, input.preferences.minChunkMinutes),
           SplitPolicy.canSplit(task: task, block: block, blocks: input.blocks, milestones: input.milestones) {
            let firstLength = Double(firstMinutes * 60)
            let secondLength = block.duration - firstLength
            let gaps = ProtectedWindows.openings(for: block, input: search)
            if let start = gaps.first(where: { $0.duration >= firstLength })?.start {
                let first = DateInterval(start: start, duration: firstLength)
                let earliest = first.end.addingTimeInterval(Double(max(5, input.preferences.bufferMinutes)) * 60)
                if let gap = gaps.first(where: { $0.end.timeIntervalSince(max($0.start, earliest)) >= secondLength }) {
                    let secondStart = max(gap.start, earliest)
                    var second = Block(title: block.title, taskId: task.id, goalId: block.goalId,
                                       start: secondStart, end: secondStart.addingTimeInterval(secondLength))
                    second.areaId = block.areaId
                    var add = ChangeOp(kind: .add, before: nil, after: second, reason: "Second half")
                    add.resizeAllowed = true
                    split = [move(to: first, reason: "First half"), add]
                }
            }
        }
        return RepeatedMove(count: count, betterTime: better, split: split)
    }
}
