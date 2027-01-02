import Foundation
import DoBearCore

/// Finished tasks for the Completed view.
public enum CompletedTasks {
    /// The finished, undeleted tasks of `tasks`, newest first, grouped by the day they were finished.
    public static func byDay(_ tasks: [TaskItem], calendar: Calendar) -> [(day: Date, tasks: [TaskItem])] {
        let finished: [(at: Date, task: TaskItem)] = tasks.compactMap { t in
            guard !t.isDeleted, let at = t.completedAt else { return nil }
            return (at, t)
        }
        let done = finished.sorted { a, b in
            a.at != b.at ? a.at > b.at : a.task.id.uuidString < b.task.id.uuidString
        }
        var out: [(day: Date, tasks: [TaskItem])] = []
        for item in done {
            let day = calendar.startOfDay(for: item.at)
            if out.last?.day == day { out[out.count - 1].tasks.append(item.task) } else { out.append((day, [item.task])) }
        }
        return out
    }
}
