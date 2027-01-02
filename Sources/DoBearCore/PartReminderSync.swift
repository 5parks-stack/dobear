import Foundation

/// Projects parts into the existing per-list merge, so part removals share the same deletion cap as tasks.
public struct PartReminderSync {
    private let parents: [UUID: TaskItem]
    private let partIDs: Set<UUID>
    private let notesHeader = "\n\nParts\n"
    public let outbound: [TaskItem]

    public init(tasks: [TaskItem], remote: [ReminderMerge.Remote]) {
        parents = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let reservedOwners = Set(remote.compactMap(\.owner))
        var claimed = Set(tasks.compactMap(\.reminderId) + tasks.flatMap {
            ($0.subtasks + ($0.removedReminderParts ?? [])).compactMap(\.reminderId)
        })
        var outbound: [TaskItem] = []
        var ids = Set<UUID>()
        for task in tasks {
            var parent = task
            // A tick changes the generated list, not the user's words. Merge those against
            // the previous list first. Reconcile regenerates it with the final ticks.
            if !task.subtasks.isEmpty, let last = task.reminderSyncBase?.local.notes,
               last == task.notes || last.range(of: notesHeader, options: .backwards).map({ String(last[..<$0.lowerBound]) }) == task.notes {
                parent.notes = last
            } else {
                parent.notes = Self.notes(for: task)
            }
            parent.reminderEditTimes = task.reminderEditTimes
            outbound.append(parent)
            let comesBack = task.deletedAt.map { deleted in
                remote.contains { ($0.owner == task.id || $0.task.reminderId == task.reminderId) && $0.task.updatedAt > deleted }
            } ?? false
            for part in task.subtasks + (task.removedReminderParts ?? []) {
                guard part.progressRole != .doneSoFar, part.reminderSuppressed != true,
                      // A done parent's open checklist items (ticked before parts existed) are not new reminders.
                      part.reminderId != nil || reservedOwners.contains(part.id) || (!part.isDone && !task.isDeleted && !task.isDone && part.reminderDeletedAt == nil),
                      parents[part.id] == nil, ids.insert(part.id).inserted else { continue }
                let title = TaskParts.title(task, part: part)
                let relink = part.reminderId == nil && !task.isPrivate && !reservedOwners.contains(part.id)
                    ? remote.first(where: { candidate in
                        candidate.owner == nil && candidate.task.title == title &&
                            candidate.task.reminderId.map { !claimed.contains($0) } == true
                    })?.task.reminderId
                    : nil
                if let relink { claimed.insert(relink) }
                var shadow = TaskItem(id: part.id, title: title, completedAt: part.isDone ? part.completedAt ?? task.updatedAt : nil,
                                      isPrivate: task.isPrivate, reminderId: part.reminderId ?? relink, now: task.createdAt)
                shadow.updatedAt = part.reminderEditedAt ?? task.updatedAt
                // A part can't come back without its task, so a later edit in Reminders doesn't outlive the delete.
                shadow.deletedAt = part.reminderDeletedAt != nil || (task.isDeleted && !comesBack) ? .distantFuture : nil
                shadow.reminderSyncBase = part.reminderSyncBase
                if let edited = part.reminderEditedAt { shadow.reminderEditTimes[.completedAt] = edited }
                outbound.append(shadow)
            }
        }
        self.outbound = outbound
        partIDs = ids
    }

    public func suspendsSync(remote: [ReminderMerge.Remote]) -> Bool {
        remote.isEmpty && outbound.contains { !$0.isDeleted && $0.reminderId != nil }
    }

    /// Resolves ticking between parent and parts before the same EventKit commit.
    public func reconcile(_ plan: inout ReminderMerge.Plan, remote: [ReminderMerge.Remote], now: Date, writable: Bool) {
        guard writable, !suspendsSync(remote: remote) else { return }
        let byID = Dictionary(plan.tasks.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let originals = Dictionary(outbound.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteByID = Dictionary(remote.compactMap { row in row.task.reminderId.map { ($0, row.task) } },
                                    uniquingKeysWith: { first, _ in first })
        var writes = Set(plan.writes)
        for task in parents.values where !task.isPrivate && !task.isDeleted && !task.subtasks.isEmpty {
            guard let index = byID[task.id], !plan.tasks[index].isDeleted else { continue }
            let result = collapseParent(plan.tasks[index], original: task, byID: { id in byID[id].map { plan.tasks[$0] } }, now: now)
            let notes = Self.notes(for: result)
            if plan.tasks[index].notes != notes {
                plan.tasks[index].notes = notes
            }
            plan.tasks[index].completedAt = result.completedAt
            // Preserve which part reopened the parent for the post-commit collapse.
            plan.tasks[index].subtasks = result.subtasks
            if let reminderId = plan.tasks[index].reminderId, let old = remoteByID[reminderId],
               ReminderMerge.needsWrite(plan.tasks[index], over: old) { writes.insert(index) }
            for part in result.subtasks {
                guard let i = byID[part.id], let original = originals[part.id], !plan.tasks[i].isDeleted else { continue }
                // The merge may be holding a deletion for review, or the part moved lists.
                // A write without a fetched target would create a duplicate.
                if let link = plan.tasks[i].reminderId, remoteByID[link] == nil { continue }
                let title = TaskParts.title(result, part: part)
                if title != plan.tasks[i].title {
                    plan.tasks[i].title = title
                    if plan.tasks[i].reminderId != nil { writes.insert(i) }
                }
                if part.isDone != plan.tasks[i].isDone {
                    plan.tasks[i].completedAt = part.isDone ? part.completedAt ?? now : nil
                    if original.reminderId != nil || plan.tasks[i].reminderId != nil || !part.isDone { writes.insert(i) }
                    else { writes.remove(i) }
                }
            }
        }
        plan.writes = writes.sorted()
    }

    public func collapse(_ merged: [TaskItem], now: Date) -> [TaskItem] {
        let byID = Dictionary(merged.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return merged.compactMap { item in
            guard !partIDs.contains(item.id) else { return nil }
            guard let parent = parents[item.id] else { return item }
            if parent.isPrivate { return parent }
            return collapseParent(item, original: parent, byID: { byID[$0] }, now: now)
        }
    }

    private func collapseParent(_ item: TaskItem, original: TaskItem, byID: (UUID) -> TaskItem?, now: Date) -> TaskItem {
        var parent = item
        // Strip just the generated trailing section, leaving user notes intact.
        if !original.subtasks.isEmpty, let range = parent.notes.range(of: notesHeader, options: .backwards),
           parent.notes[range.upperBound...].split(separator: "\n").allSatisfy({ $0.hasPrefix("✓ ") || $0.hasPrefix("○ ") }) {
            parent.notes = String(parent.notes[..<range.lowerBound])
        }
        parent.reminderEditTimes = item.reminderEditTimes
        guard !parent.isDeleted else { return parent }

        let alreadyReconciled = parent.subtasks != original.subtasks
        let parentChanged = !alreadyReconciled && parent.isDone != original.isDone
        var partChanged = false
        for i in parent.subtasks.indices {
            guard let synced = byID(parent.subtasks[i].id), partIDs.contains(synced.id) else { continue }
            if synced.isDeleted {
                // Keep the local part and its estimate after an approved remote removal.
                parent.subtasks[i].reminderId = nil
                parent.subtasks[i].reminderSuppressed = true
                parent.subtasks[i].reminderSyncBase = nil
                continue
            }
            parent.subtasks[i].reminderId = synced.reminderId
            parent.subtasks[i].reminderSyncBase = synced.reminderSyncBase
            // After reconciliation only the saved link and sync base can have changed.
            if alreadyReconciled { continue }
            let oldPrefix = original.title + " › "
            let newPrefix = parent.title + " › "
            let oldTitle = oldPrefix + parent.subtasks[i].title
            if synced.title != oldTitle {
                let prefix = synced.title.hasPrefix(newPrefix) ? newPrefix : oldPrefix
                let title = synced.title.hasPrefix(prefix) ? String(synced.title.dropFirst(prefix.count)) : synced.title
                if !title.isEmpty { parent.subtasks[i].title = title }
            }
            if !parentChanged && synced.isDone != parent.subtasks[i].isDone {
                TaskParts.setDone(&parent.subtasks[i], synced.isDone, now: synced.completedAt ?? synced.updatedAt)
                partChanged = true
            }
        }
        if parentChanged {
            if parent.isDone {
                for i in parent.subtasks.indices where !parent.subtasks[i].isDone {
                    TaskParts.setDone(&parent.subtasks[i], true, now: parent.completedAt ?? now)
                }
            } else if let i = parent.subtasks.lastIndex(where: \.isDone) {
                TaskParts.setDone(&parent.subtasks[i], false, now: now)
            }
        } else if partChanged {
            // Only a part ticked or unticked in Reminders moves the parent; a done task with open legacy items stays done.
            TaskParts.updateParent(&parent, now: now)
        }
        return parent
    }

    private static func notes(for task: TaskItem) -> String {
        guard !task.subtasks.isEmpty else { return task.notes }
        let lines = task.subtasks.map {
            ($0.isDone ? "✓ " : "○ ") + $0.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        return task.notes + "\n\nParts\n" + lines.joined(separator: "\n")
    }
}
