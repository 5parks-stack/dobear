import Foundation

public enum SplitPolicy {
    public static func canSplit(task: TaskItem?, block: Block? = nil, data: AppData) -> Bool {
        canSplit(task: task, block: block, blocks: data.blocks, milestones: data.milestones)
    }

    /// Pass the block being split. For an unscheduled estimate there is no block yet.
    public static func canSplit(task: TaskItem?, block: Block? = nil, blocks: [Block], milestones: [Milestone]) -> Bool {
        guard task?.habitId == nil, task?.keepWhole != true else { return false }
        if let id = task?.milestoneId,
           milestones.contains(where: { $0.id == id && !$0.isDeleted && $0.isPinned }) {
            return false
        }
        guard let block else { return true }
        guard !block.isPinned, !block.kind.isReservation else { return false }
        return !blocks.contains {
            !$0.isDeleted && $0.kind == .protected && $0.start < block.end && block.start < $0.end
        }
    }

    /// A task-wide split must also respect any unfinished blocks still on the schedule.
    public static func canSplitTask(_ task: TaskItem, blocks: [Block], milestones: [Milestone], now: Date) -> Bool {
        guard canSplit(task: task, blocks: blocks, milestones: milestones) else { return false }
        return blocks.lazy.filter {
            $0.taskId == task.id && !$0.isDeleted && $0.completedAt == nil && $0.end > now
        }.allSatisfy {
            canSplit(task: task, block: $0, blocks: blocks, milestones: milestones)
        }
    }
}
