import Foundation
import DoBearCore

public enum EstimateHistory {
    public static func suggestion(for task: TaskItem, tasks: [TaskItem], blocks: [Block], sessions: [FocusSession]) -> Int? {
        guard !task.isDone, task.subtasks.isEmpty, task.progress == nil, task.estimateMinutes > 0 else { return nil }
        let key = TitleKey.make(task.title)
        guard !key.isEmpty else { return nil }
        let matches = Set(tasks.filter {
            !$0.isDeleted && $0.isDone && $0.goalId == task.goalId && TitleKey.make($0.title) == key
        }.map(\.id))
        guard matches.count >= 2 else { return nil }

        var observed: [UUID: Double] = [:]
        for session in sessions where !session.isDeleted && session.end != nil {
            guard let id = session.taskId, matches.contains(id) else { continue }
            observed[id, default: 0] += InsightStats.focusedHours(session) * 60
        }
        var planned: [UUID: Int] = [:]
        for block in blocks where !block.isDeleted && block.completedAt != nil {
            guard let id = block.taskId, matches.contains(id) else { continue }
            planned[id, default: 0] += block.minutes
        }
        let ratios = observed.compactMap { id, actual -> Double? in
            guard let baseline = planned[id], baseline >= 5, actual >= 5 else { return nil }
            return actual / Double(baseline)
        }.sorted()
        guard ratios.count >= 2 else { return nil }
        let middle = ratios.count / 2
        let ratio = (ratios[middle] + ratios[(ratios.count - 1) / 2]) / 2
        guard ratio >= 1.2 else { return nil }
        let minutes = min(720, Int((Double(task.estimateMinutes) * min(ratio, 3) / 5).rounded(.up)) * 5)
        return minutes > task.estimateMinutes ? minutes : nil
    }
}
