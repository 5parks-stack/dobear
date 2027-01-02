import Foundation
import DoBearCore

/// The input interval is tomorrow's work day. Scheduled tasks contribute their
/// actual allocations. Due tasks and the selected Top Thing add unscheduled work.
public struct DailyCommitment {
    public let available: Int
    public let booked: Int
    public let unplaced: Int
    public let free: Int
    public var shortfall: Int { max(0, booked + unplaced - available, unplaced - free) }
    public let repeated: [Block]
    private let input: PlanningInput

    public init(input: PlanningInput, top: UUID?) {
        self.input = input
        let day = input.interval
        let rules = input.eligibility
        let allocations = input.blocks.filter {
            !$0.isDeleted && $0.completedAt == nil && $0.kind == .task &&
            $0.start < day.end && $0.end > day.start && $0.end > $0.start
        }
        let ids = Set(allocations.map(\.id))
        let scheduled = allocations.reduce(into: [UUID: Int]()) { totals, block in
            if let id = block.taskId {
                totals[id, default: 0] += Int(min(day.end, block.end).timeIntervalSince(max(day.start, block.start)) / 60)
            }
        }
        var base = input
        base.blocks.removeAll { ids.contains($0.id) }
        func minutes(_ snapshot: PlanningInput) -> Int {
            // Free time as every screen counts it (DayLoad): the gap kept around meetings is for placing work, not a loss.
            var snapshot = snapshot
            snapshot.preferences.bufferMinutes = 0
            return Int(FreeTime.intervals(input: snapshot).reduce(0) { $0 + $1.duration } / 60)
        }
        available = minutes(base)
        free = minutes(input)
        booked = Int(ceil(allocations.reduce(0.0) {
            $0 + min(day.end, $1.end).timeIntervalSince(max(day.start, $1.start))
        } / 60))
        let anchor = input.preferences.anchorDay(containing: day.start, calendar: input.calendar)
        unplaced = input.tasks.filter { task in
            rules.suggestable(task, allowScheduled: true) &&
            (task.id == top || task.dueDate.map { input.calendar.isDate($0, inSameDayAs: anchor) } == true)
        }.reduce(0) { $0 + max(0, TaskRules.remainingMinutes($1) - scheduled[$1.id, default: 0]) }

        // Older stores have no carry history. Use only recorded forward work-day moves.
        repeated = allocations.filter { block in
            guard (block.carryCount ?? 0) >= 3, !block.isPinned, block.start >= day.start,
                  block.end <= day.end, block.start >= input.cutoff,
                  let id = block.taskId, let task = rules.byId[id],
                  task.habitId == nil, task.routine == nil, rules.suggestable(task, allowScheduled: true),
                  !input.sessions.contains(where: { !$0.isDeleted && $0.blockId == block.id && $0.end == nil })
            else { return false }
            return !input.blocks.contains {
                !$0.isDeleted && $0.kind == .protected && $0.start < block.end && block.start < $0.end
            }
        }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }

    public enum Action { case split, drop, later }

    public func proposal(_ action: Action, block: Block) -> ChangeSet? {
        guard repeated.contains(block),
              let task = input.tasks.first(where: { $0.id == block.taskId }) else { return nil }
        switch action {
        case .drop:
            let op = ChangeOp(kind: .remove, before: block, after: nil, reason: "Removes the block, keeps the task")
            return ChangeSet(source: .rule, title: "Drop from tomorrow", summary: op.reason, ops: [op])
        case .split:
            guard block.subtaskId == nil, task.subtasks.isEmpty, task.progress == nil,
                  SplitPolicy.canSplitTask(task, blocks: input.blocks, milestones: input.milestones, now: input.now)
            else { return nil }
            let minutes = TaskParts.schedulingMinutes(task)
            guard minutes >= 10 else { return nil }
            let first = minutes / 2
            var edit = EditOp(kind: .split, subject: task.title, before: "One task",
                              after: "Two steps: \(TimeFormat.duration(minutes: first)) and \(TimeFormat.duration(minutes: minutes - first))",
                              reason: "Adds two steps")
            edit.taskId = task.id
            edit.subtasks = [Subtask(title: "Start (\(TimeFormat.duration(minutes: first)))"), Subtask(title: "Finish (\(TimeFormat.duration(minutes: minutes - first)))")]
            var result = ChangeSet(source: .rule, title: "Split into steps", summary: edit.reason, ops: [])
            result.edits = [edit]
            return result
        case .later:
            guard block.subtaskId == nil, Double(TaskParts.schedulingMinutes(task)) * 60 == block.duration,
                  let end = input.calendar.date(byAdding: .day, value: 7, to: input.interval.end) else { return nil }
            var later = input
            later.interval = DateInterval(start: input.interval.end, end: end)
            guard let slot = FindTime.candidates(for: task, input: later, limit: 1).first?.chunks.first,
                  slot.start >= later.interval.start, slot.duration == block.duration,
                  slot.end <= input.deadline(for: task) else { return nil }
            var moved = block
            moved.start = slot.start
            moved.end = slot.end
            moved.updatedAt = input.now
            let op = ChangeOp(kind: .move, before: block, after: moved, reason: "Moves it to \(TimeFormat.weekday(moved.start))")
            return ChangeSet(source: .rule, title: "Defer block", summary: op.reason, ops: [op])
        }
    }
}
