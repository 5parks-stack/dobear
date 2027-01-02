import Foundation
import DoBearCore

/// The focus session a block starts with no questions asked ("Start next", start automatically): the task's own
/// block list, then the block's, then the last one used, with the owner's default blocking and sound.
public enum BlockSession {
    /// Until the block's end while it runs, its whole length when it starts later, and what is left of the task
    /// (else the block's length) when it is already over.
    public static func minutes(_ block: Block, task: TaskItem?, now: Date) -> Int {
        let wanted: Int
        if now >= block.end {
            let left = task.map(TaskRules.remainingMinutes) ?? 0
            wanted = left > 0 ? left : block.minutes
        } else {
            wanted = now > block.start ? Int(block.end.timeIntervalSince(now) / 60) : block.minutes
        }
        return min(480, max(5, wanted))
    }

    public static func make(_ block: Block, task: TaskItem?, preferences p: FocusPreferences, now: Date,
                            lastPresetID: UUID? = nil, ownBundleID: String? = nil, sitesEnabled: Bool = true) -> FocusSession {
        let own = task?.blockingRule?.presetID ?? block.blockingPresetID
        let preset = p.presets.first { $0.id == own } ?? p.presets.first { $0.id == lastPresetID } ?? p.presets.first
        let blocks = preset?.hasTargets(excluding: ownBundleID, sitesEnabled: sitesEnabled) == true
        var s = FocusSession(title: block.title, blockId: block.id, taskId: block.taskId, goalId: block.goalId,
                             plannedMinutes: minutes(block, task: task, now: now),
                             blocking: blocks ? p.defaultBlocking : .off, locked: false,
                             blockedApps: preset?.apps ?? [], blockedDomains: sitesEnabled ? preset?.domains ?? [] : [],
                             sound: p.defaultSound)
        s.subtaskId = block.subtaskId ?? task.flatMap(TaskParts.focusPart)?.id
        return s
    }
}
