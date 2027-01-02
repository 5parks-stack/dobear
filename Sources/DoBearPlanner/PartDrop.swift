import Foundation
import DoBearCore

/// The drag payload for tasks and their parts: "task:<taskId>" for a whole task, "task:<taskId>:<partId>" for a part
/// (subtask). Drop targets that only understand whole tasks fail to read a part payload and ignore it.
public enum TaskDragPayload {
    public static func task(_ taskId: UUID) -> String { "task:" + taskId.uuidString }
    public static func part(_ taskId: UUID, _ partId: UUID) -> String { "task:" + taskId.uuidString + ":" + partId.uuidString }

    /// A priority drop changes only the task flag. Events and completed blocks are not tasks.
    public static func priorityTask(_ payload: String, blocks: [Block]) -> UUID? {
        if let drag = parse(payload) { return drag.taskId }
        guard payload.hasPrefix("block:"), let id = UUID(uuidString: String(payload.dropFirst(6))) else { return nil }
        return blocks.first { $0.id == id && !$0.isDeleted && $0.completedAt == nil }?.taskId
    }

    /// The task id and, for a part, its subtask id. Nil for anything that isn't a task payload.
    public static func parse(_ payload: String) -> (taskId: UUID, partId: UUID?)? {
        let fields = payload.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.first == "task", fields.count == 2 || fields.count == 3,
              let taskId = UUID(uuidString: String(fields[1])) else { return nil }
        guard fields.count == 3 else { return (taskId, nil) }
        guard let partId = UUID(uuidString: String(fields[2])) else { return nil }
        return (taskId, partId)
    }
}

/// Round 3 (pulled forward): dropping one OPEN part of a task on the calendar. Scheduling an existing part never
/// splits anything, so `SplitPolicy` (Keep whole, habits, pinned) doesn't apply here.
public enum PartDrop {
    /// Length (and new estimate) for a part that has no time yet.
    public static let defaultMinutes = 30

    public struct Plan: Equatable {
        /// The task, with the part's estimate set when it had none. Equal to the input when nothing changed.
        public let task: TaskItem
        public let taskChanged: Bool
        /// `.add` for a new block, or `.move` when the part already has an upcoming open block.
        public let op: ChangeOp

        public static func == (a: Plan, b: Plan) -> Bool {
            a.task == b.task && a.taskChanged == b.taskChanged && a.op.kind == b.op.kind && a.op.before == b.op.before
                && a.op.after == b.op.after
        }
    }

    /// Whether a part can be dragged: the task is live and open and the part is open.
    public static func draggable(_ part: Subtask, of task: TaskItem) -> Bool {
        !task.isDeleted && !task.isDone && !part.isDone
    }

    /// Minutes the drag ghost and the new block use.
    public static func minutes(_ part: Subtask) -> Int {
        if let m = part.estimateMinutes, m > 0 { return m }
        return defaultMinutes
    }

    /// The block for part `partId` of `task` dropped at `start`: titled "Task › Part", linked to the part, as long as
    /// the part's estimate (30m, written to the part, when it has none). A part that already has an upcoming open block
    /// moves that block instead of booking a second one. Nil for a done/deleted task or a done/missing part.
    public static func plan(task: TaskItem, partId: UUID, start: Date, blocks: [Block], now: Date) -> Plan? {
        guard let i = task.subtasks.firstIndex(where: { $0.id == partId }),
              draggable(task.subtasks[i], of: task) else { return nil }
        var updated = task
        var taskChanged = false
        if (updated.subtasks[i].estimateMinutes ?? 0) <= 0 {
            updated.subtasks[i].estimateMinutes = defaultMinutes
            taskChanged = true
        }
        let part = updated.subtasks[i]
        let length = Double(minutes(part)) * 60
        if let old = blocks.first(where: {
            $0.taskId == task.id && $0.subtaskId == partId && !$0.isDeleted && $0.completedAt == nil && $0.end > now
        }) {
            var moved = old
            moved.start = start
            moved.end = start.addingTimeInterval(old.duration)
            return Plan(task: updated, taskChanged: taskChanged,
                        op: ChangeOp(kind: .move, before: old, after: moved, reason: "Move part"))
        }
        var block = Block(title: task.title, taskId: task.id, goalId: task.goalId, kind: .task,
                          start: start, end: start.addingTimeInterval(length))
        TaskParts.link(&block, to: part, of: updated)
        return Plan(task: updated, taskChanged: taskChanged,
                    op: ChangeOp(kind: .add, before: nil, after: block, reason: "Schedule part"))
    }

    /// A part dropped on "Anytime today": the task becomes due today and only this part's open blocks are unscheduled
    /// (the task's other blocks stay). Nil when nothing would change or the part can't be dragged.
    public static func anytime(task: TaskItem, partId: UUID, blocks: [Block], day: Date,
                               calendar: Calendar = AppCalendar.current, now: Date) -> (task: TaskItem?, unscheduled: [Block])? {
        guard task.habitId == nil, let part = task.subtasks.first(where: { $0.id == partId }),
              draggable(part, of: task) else { return nil }
        let due = TaskRules.dueToday(task, day: day, calendar: calendar)
        let open = blocks.filter { $0.taskId == task.id && $0.subtaskId == partId && !$0.isDeleted && $0.completedAt == nil }
            .map { b -> Block in var b = b; b.deletedAt = now; b.updatedAt = now; return b }
        if due == nil && open.isEmpty { return nil }
        return (due, open)
    }
}
