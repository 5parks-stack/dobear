import Foundation

public enum TaskParts {
    /// The one allocation rule for a task with timed parts (nil = no timed parts). Parts the owner wrote never shrink
    /// the task: allocated = max(the task's own estimate, the timed parts' total). A split (Done so far + Remaining) is
    /// exactly its parts: allocated = their total (they already add up to the estimate).
    public static func allocatedMinutes(_ task: TaskItem) -> Int? {
        guard task.subtasks.contains(where: { $0.estimateMinutes != nil }) else { return nil }
        let total = timedMinutes(task)
        return isSplit(task) ? total : max(max(0, task.estimateMinutes), total)
    }

    /// Allocated minutes, or the plain estimate when the task has no timed parts (what lists and chips show).
    public static func plannedMinutes(_ task: TaskItem) -> Int {
        allocatedMinutes(task) ?? max(0, task.estimateMinutes)
    }

    /// A system split: the task carries a Done so far part.
    public static func isSplit(_ task: TaskItem) -> Bool {
        task.subtasks.contains { $0.progressRole == .doneSoFar }
    }

    static func timedMinutes(_ task: TaskItem) -> Int {
        task.subtasks.reduce(0) { $0 + max(0, $1.estimateMinutes ?? 0) }
    }

    public static func doneMinutes(_ task: TaskItem) -> Int {
        task.subtasks.filter(\.isDone).reduce(0) { $0 + max(0, $1.estimateMinutes ?? 0) }
    }

    public static func remaining(_ task: TaskItem) -> Subtask? {
        task.subtasks.first { $0.progressRole == .remaining && !$0.isDone }
    }

    public static func focusPart(_ task: TaskItem) -> Subtask? {
        remaining(task) ?? task.subtasks.first { !$0.isDone && ($0.estimateMinutes ?? 0) > 0 }
    }

    public static func schedulingMinutes(_ task: TaskItem) -> Int {
        guard allocatedMinutes(task) != nil else { return TaskRules.remainingMinutes(task) }
        return remaining(task)?.estimateMinutes ?? 0
    }

    public static func link(_ block: inout Block, to part: Subtask, of task: TaskItem) {
        block.subtaskId = part.id
        block.title = title(task, part: part)
    }

    public static func title(_ task: TaskItem, part: Subtask) -> String {
        "\(task.title) › \(part.title)"
    }

    /// Sets completion on a part; the store reconciles its parent and linked blocks in the same undo step.
    public static func setDone(_ part: inout Subtask, _ done: Bool, now: Date) {
        part.isDone = done
        part.completedAt = done ? part.completedAt ?? now : nil
        part.reminderEditedAt = now
        if done { part.unbankedFocusSeconds = nil }
    }

    /// Reconciles completion before cascades that read the parent in the same store mutation.
    public static func updateParent(_ task: inout TaskItem, now: Date) {
        guard !task.subtasks.isEmpty, task.skippedFor == nil else { return }
        if task.subtasks.allSatisfy(\.isDone) {
            task.completedAt = task.completedAt ?? task.subtasks.compactMap(\.completedAt).max() ?? now
            if task.status == .waiting { task.status = .done }
        } else {
            task.completedAt = nil
            if task.status == .done { task.status = .open }
        }
    }

    static func reconcile(_ task: inout TaskItem, before: TaskItem?, now: Date) {
        guard !task.isDeleted else { return }
        if let before, before.subtasks != task.subtasks {
            let retained = Set(task.subtasks.map(\.id))
            let removed = before.subtasks.filter { $0.reminderId != nil && !retained.contains($0.id) }.map { part in
                var part = part
                part.reminderDeletedAt = now
                return part
            }
            if !removed.isEmpty { task.removedReminderParts = (task.removedReminderParts ?? []) + removed }
        }
        guard task.skippedFor == nil, !task.subtasks.isEmpty else { return }
        // Skipping an alternative never ticked its parts, so restoring it must not untick one.
        if let before, before.skippedFor == nil, before.isDone != task.isDone, before.subtasks == task.subtasks {
            if task.isDone {
                for i in task.subtasks.indices where !task.subtasks[i].isDone {
                    setDone(&task.subtasks[i], true, now: task.completedAt ?? now)
                }
            } else if let last = task.subtasks.lastIndex(where: \.isDone) {
                setDone(&task.subtasks[last], false, now: now)
            }
        } else if before?.subtasks != task.subtasks {
            // A rename, an estimate or a Reminders link alone never re-derives the parent (a done task with open
            // legacy checklist items stays done); adding, removing, ticking or unticking a part does.
            var stateChanged = before.map { Set($0.subtasks.map(\.id)) != Set(task.subtasks.map(\.id)) } ?? true
            for i in task.subtasks.indices {
                if let old = before?.subtasks.first(where: { $0.id == task.subtasks[i].id }),
                   old.isDone != task.subtasks[i].isDone {
                    stateChanged = true
                    let done = task.subtasks[i].isDone
                    if (task.subtasks[i].completedAt != nil) != done || task.subtasks[i].reminderEditedAt == nil {
                        setDone(&task.subtasks[i], done, now: now)
                    }
                }
            }
            if stateChanged && (before != nil || !task.isDone) { updateParent(&task, now: now) }
        }
        if allocatedMinutes(task) != nil { task.progress = nil }
    }

    /// The generated pair retains its IDs when successive sessions add to the completed time.
    static func partition(_ task: TaskItem, done: Int, allocation: Int, now: Date) -> TaskItem {
        guard allocation > 1, done > 0, done < allocation else { return task }
        // Time the owner allocated beyond the timed parts moves into Remaining, so the split never shrinks the task.
        let unassigned = isSplit(task) ? 0 : max(0, (allocatedMinutes(task) ?? 0) - timedMinutes(task))
        var updated = task
        for (role, name, minutes) in [
            (Subtask.ProgressRole.doneSoFar, "Done so far", done),
            (.remaining, "Remaining", allocation - done + unassigned)
        ] {
            let index = updated.subtasks.firstIndex { $0.progressRole == role }
            var part = index.map { updated.subtasks[$0] } ?? Subtask(title: name)
            part.progressRole = role
            part.estimateMinutes = minutes
            setDone(&part, role == .doneSoFar, now: now)
            if let index { updated.subtasks[index] = part } else { updated.subtasks.append(part) }
        }
        updated.estimateMinutes = allocatedMinutes(updated) ?? allocation
        updated.progress = nil
        return updated
    }

    /// v2 → v3: partly-done tasks become Done so far + Remaining. "Partly done" is a stored percentage, or (final
    /// review) focus time below the allocation that was never ticked, which Round 2 already credits. Sessions keep their
    /// links; untagged sessions belong to Done so far, so credit is unchanged. A task focused to its full time but not
    /// ticked is left alone (only reaching the time live ticks it).
    static func migrate(_ data: inout AppData) {
        let index = TimeCredit.Index(blocks: data.blocks, sessions: data.sessions)
        for i in data.tasks.indices {
            let task = data.tasks[i]
            guard !task.isDeleted, !task.isDone, task.habitId == nil, task.skippedFor == nil, allocatedMinutes(task) == nil,
                  SplitPolicy.canSplitTask(task, blocks: data.blocks, milestones: data.milestones, now: task.createdAt)
            else { continue }
            let allocation = TimeCredit.allocatedMinutes(task, blocks: data.blocks)
            guard allocation > 1 else { continue }
            let share = TimeCredit.storedShare(task)
            let focused = TimeCredit.focusedSeconds(task.id, index: index)
            if share == 0 && (focused < 60 || focused >= Double(allocation) * 60 - TimeCredit.toleranceSeconds) { continue }
            let minutes = max(Double(allocation) * share, focused / 60)
            let done = max(1, min(allocation - 1, Int(minutes.rounded(.down))))
            data.tasks[i] = partition(task, done: done, allocation: allocation, now: task.updatedAt)
        }
    }
}
