import Foundation

/// A store undo can restore the entire pre-delete snapshot, including stale EventKit IDs.
/// Remember only links actually removed by this service, scoped to the selected list.
public struct ReminderDeletionHistory {
    private struct Link: Hashable {
        let list: String
        let owner: UUID
        let id: String
    }

    private var removed = Set<Link>()

    public init() {}

    public mutating func committed(_ deletes: Set<String>, outbound: [TaskItem],
                                   remote: [ReminderMerge.Remote], list: String) {
        guard !deletes.isEmpty else { return }
        let owners = Set(remote.compactMap { row in
            row.task.reminderId.map(deletes.contains) == true ? row.owner : nil
        })
        for task in outbound where task.isDeleted && !task.isPrivate {
            if let id = task.reminderId, deletes.contains(id) || owners.contains(task.id) {
                removed.insert(Link(list: list, owner: task.id, id: id))
            }
        }
    }

    public func unlinkDeleted(_ tasks: [TaskItem], list: String) -> [TaskItem] {
        guard !removed.isEmpty else { return tasks }
        func matches(_ owner: UUID, _ id: String?) -> Bool {
            guard let id else { return false }
            return removed.contains(Link(list: list, owner: owner, id: id))
        }
        return tasks.map { original in
            guard !original.isPrivate else { return original }
            var task = original
            if matches(task.id, task.reminderId) {
                task.reminderId = nil
                task.reminderSyncBase = nil
            }
            for i in task.subtasks.indices where matches(task.subtasks[i].id, task.subtasks[i].reminderId) {
                task.subtasks[i].reminderId = nil
                task.subtasks[i].reminderSyncBase = nil
            }
            task.removedReminderParts?.removeAll { matches($0.id, $0.reminderId) }
            return task
        }
    }
}
