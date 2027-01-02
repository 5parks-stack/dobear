import Foundation

/// "Make into task" for the owner's own parts, and the wording that tells those parts apart from the system split.
///
/// Two kinds of part live in `TaskItem.subtasks`:
/// - **Parts** (`progressRole == nil`): the owner's breakdown. Can be made into a task.
/// - **System split** (`progressRole != nil`): "Progress so far" + "Remaining", bookkeeping written by Needs more time
///   and partly done blocks. Never made into a task.
public enum SubtaskPromotion {
    /// Why a part can't be made into a task (nil = it can).
    public enum Refusal: Equatable, Sendable {
        case missing, systemSplit, partDone, taskClosed, habit, lastOpenPart
    }

    public static func refusal(partId: UUID, of task: TaskItem) -> Refusal? {
        guard !task.isDeleted, let part = task.subtasks.first(where: { $0.id == partId }) else { return .missing }
        if part.progressRole != nil { return .systemSplit }
        if part.isDone { return .partDone }
        if task.isDone || task.skippedFor != nil { return .taskClosed }
        if task.habitId != nil { return .habit }
        // Moving the only open part out would leave a parent whose parts are all ticked, which completes it.
        let others = task.subtasks.filter { $0.id != partId }
        if !others.isEmpty && others.allSatisfy(\.isDone) { return .lastOpenPart }
        return nil
    }

    public static func canPromote(partId: UUID, of task: TaskItem) -> Bool { refusal(partId: partId, of: task) == nil }

    /// Makes an open owner part a real task in one edit of `data`, so a single `DataStore.mutate` (one undo step) covers it:
    /// - the new task keeps the parent's goal, milestone, list, area, tags, energy, privacy and due date;
    /// - it carries the part's minutes, and the parent's allocation shrinks by exactly those minutes;
    /// - blocks and focus sessions linked to the part move to the new task, so its schedule and credit follow it.
    /// Returns the new task's id, or nil when the part can't be promoted (data unchanged).
    @discardableResult
    public static func promote(partId: UUID, taskId: UUID, in data: inout AppData, now: Date = Date(),
                               newId: UUID = UUID()) -> UUID? {
        guard let ti = data.tasks.firstIndex(where: { $0.id == taskId && !$0.isDeleted }),
              canPromote(partId: partId, of: data.tasks[ti]),
              let pi = data.tasks[ti].subtasks.firstIndex(where: { $0.id == partId }) else { return nil }
        var parent = data.tasks[ti]
        let part = parent.subtasks[pi]
        let allocatedBefore = TaskParts.allocatedMinutes(parent)
        let linked = data.blocks.indices.filter { data.blocks[$0].taskId == taskId && data.blocks[$0].subtaskId == partId }

        // Minutes: the part's own; an untimed part takes its open scheduled block's length, else a default task.
        let blockMinutes = linked.map { data.blocks[$0] }
            .filter { !$0.isDeleted && $0.completedAt == nil }.map(\.minutes).max()
        let minutes = max(5, part.estimateMinutes ?? blockMinutes ?? 30)

        parent.subtasks.remove(at: pi)
        if let partMinutes = part.estimateMinutes, partMinutes > 0, let before = allocatedBefore {
            // Conserve the total: parent allocation after + new task = parent allocation before.
            let timedAfter = TaskParts.timedMinutes(parent)
            if TaskParts.isSplit(parent) {
                parent.estimateMinutes = timedAfter
            } else if parent.subtasks.contains(where: { $0.estimateMinutes != nil }) {
                // allocated = max(estimate, timed parts), so max(timed − p, estimate − p) = before − p.
                parent.estimateMinutes = max(timedAfter, parent.estimateMinutes - partMinutes)
            } else {
                parent.estimateMinutes = max(5, before - partMinutes)
            }
        }
        parent.updatedAt = now

        var task = TaskItem(id: newId, title: part.title, goalId: parent.goalId, milestoneId: parent.milestoneId,
                            estimateMinutes: minutes, dueDate: parent.dueDate, energy: parent.energy, tags: parent.tags,
                            isPrivate: parent.isPrivate, now: now)
        task.listId = parent.listId
        task.areaId = parent.areaId

        data.tasks[ti] = parent
        data.tasks.insert(task, at: ti + 1)

        for i in linked {
            data.blocks[i].taskId = newId
            data.blocks[i].subtaskId = nil
            if !data.blocks[i].isDeleted { data.blocks[i].title = task.title }
            data.blocks[i].updatedAt = now
        }
        for i in data.sessions.indices where data.sessions[i].taskId == taskId && data.sessions[i].subtaskId == partId {
            data.sessions[i].taskId = newId
            data.sessions[i].subtaskId = nil
            data.sessions[i].updatedAt = now
        }
        return newId
    }

    // MARK: Wording

    /// What a part is called in the UI. The stored "Done so far" reads "Progress so far".
    public static func displayTitle(_ part: Subtask) -> String {
        switch part.progressRole {
        case .doneSoFar: return "Progress so far"
        case .remaining: return "Remaining"
        case nil: return part.title
        }
    }

    /// The owner's breakdown, without the system split.
    public static func userParts(_ task: TaskItem) -> [Subtask] { task.subtasks.filter { $0.progressRole == nil } }

    /// The system split pair, in order (empty when the task was never split).
    public static func systemParts(_ task: TaskItem) -> [Subtask] {
        let parts = task.subtasks.filter { $0.progressRole != nil }
        return parts.filter { $0.progressRole == .doneSoFar } + parts.filter { $0.progressRole == .remaining }
    }
}

/// One progress line for every task: "40 of 90 min · 2 of 4 parts".
public struct TaskProgressLine: Equatable, Sendable {
    public var doneMinutes: Int
    public var totalMinutes: Int
    /// Owner parts only; the system split counts in minutes, never as parts.
    public var doneParts: Int
    public var totalParts: Int

    /// `creditedMinutes`: focus credit from `TimeCredit` when the caller has it; it can only raise the minutes shown.
    /// nil when there is nothing to report yet (no parts and no time done).
    public static func make(_ task: TaskItem, creditedMinutes: Double? = nil) -> TaskProgressLine? {
        let total = TaskParts.plannedMinutes(task)
        let recorded = Int((Double(total) * TaskRules.progressFraction(task)).rounded(.down))
        let credited = creditedMinutes.map { Int($0.rounded(.down)) } ?? 0
        let done = task.isDone ? total : min(total, max(recorded, credited))
        let parts = SubtaskPromotion.userParts(task)
        guard !parts.isEmpty || done > 0 else { return nil }
        return TaskProgressLine(doneMinutes: done, totalMinutes: total,
                                doneParts: parts.filter(\.isDone).count, totalParts: parts.count)
    }

    /// Same line with focus credit read from a prebuilt index (build it once per store revision, not per row).
    public static func make(_ task: TaskItem, index: TimeCredit.Index) -> TaskProgressLine? {
        make(task, creditedMinutes: TimeCredit.creditedSeconds(task, index: index) / 60)
    }

    /// Owner parts only: "2 of 4 parts", nil when the task has no parts of its own.
    public static func partsCount(_ task: TaskItem) -> (done: Int, total: Int)? {
        let parts = SubtaskPromotion.userParts(task)
        return parts.isEmpty ? nil : (parts.filter(\.isDone).count, parts.count)
    }

    public var minutesText: String? { totalMinutes > 0 ? "\(doneMinutes) of \(totalMinutes) min" : nil }
    public var partsText: String? { totalParts > 0 ? "\(doneParts) of \(totalParts) parts" : nil }
    public var text: String { [minutesText, partsText].compactMap { $0 }.joined(separator: " · ") }
}
