import Foundation

/// Round 2: time-based completion. The single source of truth for how much time a task credits to its goal (owner rule):
/// - focused ≥ allocated, not ticked → still open; the time counts up to the allocation;
/// - ticked by hand (any focus) → the full allocated time counts;
/// - focused < allocated, not ticked → still open; the focused minutes count and Replan moves only what is left;
/// - no focus, not ticked → nothing counts; Replan moves the whole block.
/// Pure functions over plain values, so the planner, the goal maths, the coach and the UI all agree.
public enum TimeCredit {

    // MARK: Index

    /// Blocks and focus sessions grouped by task, built once per snapshot.
    public struct Index {
        public let blocksByTask: [UUID: [Block]]
        public let sessionsByTask: [UUID: [FocusSession]]
        public let sessionsByBlock: [UUID: [FocusSession]]

        /// Tombstoned blocks are ignored. Sessions link to a task by `taskId`, else through their block's task.
        /// Deleted (cancelled) and `credited` (not run live) sessions are not focus and are left out.
        public init(blocks: [Block], sessions: [FocusSession]) {
            var byTask: [UUID: [Block]] = [:]
            var blockTask: [UUID: UUID] = [:]
            for b in blocks where !b.isDeleted {
                guard let id = b.taskId else { continue }
                byTask[id, default: []].append(b)
                blockTask[b.id] = id
            }
            var sByTask: [UUID: [FocusSession]] = [:], sByBlock: [UUID: [FocusSession]] = [:]
            var seen = Set<UUID>()
            for s in sessions where !s.isDeleted && s.credited != true && seen.insert(s.id).inserted {
                if let b = s.blockId { sByBlock[b, default: []].append(s) }
                if let t = s.taskId ?? s.blockId.flatMap({ blockTask[$0] }) { sByTask[t, default: []].append(s) }
            }
            blocksByTask = byTask
            sessionsByTask = sByTask
            sessionsByBlock = sByBlock
        }

        public func blocks(_ task: UUID) -> [Block] { blocksByTask[task] ?? [] }
        public func sessions(task: UUID) -> [FocusSession] { sessionsByTask[task] ?? [] }
        public func sessions(block: UUID) -> [FocusSession] { sessionsByBlock[block] ?? [] }
    }

    // MARK: Basics

    /// Allocated minutes: the task's estimate, or its longest live block when that is longer (a block stretched on the
    /// calendar). Several blocks never add up here, so a moved or re-booked block can't inflate the allocation.
    public static func allocatedMinutes(_ t: TaskItem, blocks: [Block]) -> Int {
        if let minutes = TaskParts.allocatedMinutes(t) { return minutes }
        let longest = blocks.lazy.filter { $0.taskId == t.id && !$0.isDeleted && !$0.kind.isReservation && $0.end > $0.start }
            .map(\.minutes).max() ?? 0
        return max(max(0, t.estimateMinutes), longest)
    }

    /// Focused work seconds of one session: wall time minus pauses (Pomodoro: work phases only). A session still running
    /// counts up to `now` when given; without `now` only finished sessions count. Cancelled and credited sessions are 0.
    public static func workSeconds(_ s: FocusSession, now: Date? = nil) -> Double {
        guard !s.isDeleted, s.credited != true, let end = s.end ?? now, end > s.start else { return 0 }
        let active = max(0, end.timeIntervalSince(s.start) - max(0, s.pausedSeconds))
        return s.pomodoro.map { $0.workSeconds(elapsed: active) } ?? active
    }

    /// Finished focus seconds on the task, each session once (sessions linked by task or by one of its blocks).
    public static func focusedSeconds(_ task: UUID, index: Index, excluding: UUID? = nil) -> Double {
        index.sessions(task: task).filter { $0.id != excluding }.reduce(0) { $0 + workSeconds($1) }
    }

    /// Share stored in `progress` (0…1, unrounded). The display rounds it with `TaskRules.clampProgress`.
    static func storedShare(_ t: TaskItem) -> Double {
        guard let p = t.progress, p.isFinite, p > 0 else { return 0 }
        return min(1, p)
    }

    // MARK: Credit

    /// Seconds the task credits to its goal: done (ticked or auto-done) = the full allocation; open = the time done so far
    /// (focused time, or the recorded share when larger, never more than the allocation); either/or members skipped by a
    /// sibling = only their focused time; deleted = 0.
    public static func creditedSeconds(_ t: TaskItem, index: Index) -> Double {
        guard !t.isDeleted else { return 0 }
        let alloc = Double(allocatedMinutes(t, blocks: index.blocks(t.id))) * 60
        let focused = focusedSeconds(t.id, index: index)
        if t.skippedFor != nil { return min(alloc, focused) }
        if t.isDone { return alloc }
        if TaskParts.allocatedMinutes(t) != nil {
            let openPartFocus = t.subtasks.filter { !$0.isDone }.reduce(0.0) { total, part in
                let work = index.sessions(task: t.id).filter { belongs($0, to: part) }.reduce(0.0) { $0 + workSeconds($1) }
                return total + min(work, Double(max(0, part.estimateMinutes ?? 0)) * 60)
            }
            // Focus from before the parts were added, or past a part's own time, still counts.
            return min(alloc, max(focused, Double(TaskParts.doneMinutes(t)) * 60 + openPartFocus))
        }
        return min(alloc, max(focused, storedShare(t) * alloc))
    }

    public static func creditedMinutes(_ t: TaskItem, blocks: [Block], sessions: [FocusSession]) -> Double {
        creditedSeconds(t, index: Index(blocks: blocks, sessions: sessions)) / 60
    }

    /// A dated piece of credited time (for weekly ranges): `seconds` spread evenly over `interval`.
    public struct Entry: Equatable {
        public let taskId: UUID
        public let goalId: UUID?
        public let interval: DateInterval
        public let seconds: Double

        /// The part of `seconds` that falls inside `range`.
        public func seconds(in range: DateInterval?) -> Double {
            guard let range else { return seconds }
            if interval.duration <= 0 { return range.contains(interval.start) && interval.start < range.end ? seconds : 0 }
            guard let i = range.intersection(with: interval) else { return 0 }
            return seconds * i.duration / interval.duration
        }
    }

    /// The task's credit as dated entries. Focus counts when it happened; the rest of a done task's allocation (or of a
    /// recorded share) sits on its ticked blocks, else just before it was completed (or last changed).
    public static func entries(_ t: TaskItem, index: Index) -> [Entry] {
        let credit = creditedSeconds(t, index: index)
        guard credit > 0 else { return [] }
        if TaskParts.allocatedMinutes(t) != nil, t.skippedFor == nil {
            // Parts credit on their own; time the owner allocated beyond the timed parts (a done task) sits on its
            // ticked blocks, as below, so the entries always add up to the credit.
            let out = partEntries(t, index: index), rest = credit - out.reduce(0) { $0 + $1.seconds }
            if !t.isDone, rest > 0.5 {
                // On an open task the rest is focus that no part claimed: it sits where it was focused.
                let ran = index.sessions(task: t.id).filter { $0.end != nil && workSeconds($0) > 0 }
                let claimed = Dictionary(grouping: out, by: \.interval).mapValues { $0.reduce(0) { $0 + $1.seconds } }
                let spare = ran.map { max(0, workSeconds($0) - (claimed[DateInterval(start: $0.start, end: $0.end!)] ?? 0)) }
                let all = spare.reduce(0, +)
                if all > 0 {
                    return out + zip(ran, spare).filter { $0.1 > 0 }.map {
                        Entry(taskId: t.id, goalId: t.goalId, interval: .init(start: $0.start, end: $0.end!), seconds: rest * $1 / all)
                    }
                }
            }
            return out + restEntries(t, rest: rest, index: index)
        }
        var out: [Entry] = []
        let sessions = index.sessions(task: t.id).filter { $0.end != nil }
        let focused = sessions.reduce(0) { $0 + workSeconds($1) }
        let scale = focused > credit ? credit / focused : 1
        for s in sessions {
            let work = workSeconds(s) * scale
            guard work > 0, let end = s.end else { continue }
            out.append(.init(taskId: t.id, goalId: t.goalId, interval: .init(start: s.start, end: end), seconds: work))
        }
        return out + restEntries(t, rest: credit - min(focused, credit), index: index)
    }

    private static func restEntries(_ t: TaskItem, rest: Double, index: Index) -> [Entry] {
        guard rest > 0.5 else { return [] }
        var out: [Entry] = []
        let ticked = index.blocks(t.id).filter { $0.completedAt != nil && $0.end > $0.start && !$0.kind.isReservation }
        let total = ticked.reduce(0) { $0 + $1.duration }
        if total > 0 {
            for b in ticked {
                out.append(.init(taskId: t.id, goalId: t.goalId, interval: .init(start: b.start, end: b.end), seconds: rest * b.duration / total))
            }
        } else {
            let at = t.completedAt ?? t.updatedAt
            out.append(.init(taskId: t.id, goalId: t.goalId, interval: .init(start: at.addingTimeInterval(-rest), end: at), seconds: rest))
        }
        return out
    }

    /// Focus with no part belongs to Done so far.
    private static func belongs(_ s: FocusSession, to part: Subtask) -> Bool {
        s.subtaskId == part.id || (s.subtaskId == nil && part.progressRole == .doneSoFar)
    }

    private static func partEntries(_ task: TaskItem, index: Index) -> [Entry] {
        let blocks = index.blocks(task.id)
        let sessions = index.sessions(task: task.id).filter { $0.end != nil }
        return task.subtasks.flatMap { part -> [Entry] in
            guard let minutes = part.estimateMinutes, minutes > 0 else { return [] }
            let partSessions = sessions.filter { belongs($0, to: part) }
            let actual = partSessions.reduce(0.0) { $0 + workSeconds($1) }
            let allocation = Double(minutes) * 60
            let credit = task.isDone || part.isDone ? allocation : min(actual, allocation)
            guard credit > 0 else { return [] }
            let scale = actual > credit ? credit / actual : 1
            var entries = partSessions.compactMap { session -> Entry? in
                let seconds = workSeconds(session) * scale
                guard seconds > 0, let end = session.end else { return nil }
                return Entry(taskId: task.id, goalId: task.goalId, interval: .init(start: session.start, end: end), seconds: seconds)
            }
            let outstanding = credit - min(actual, credit)
            // Booked time counts on the day it was booked, however late it is ticked, as it does for a whole task.
            let ticked = blocks.filter { $0.subtaskId == part.id && $0.completedAt != nil && $0.end > $0.start && !$0.kind.isReservation }
            let booked = ticked.reduce(0) { $0 + $1.duration }
            if outstanding > 0, booked > 0 {
                for b in ticked {
                    entries.append(Entry(taskId: task.id, goalId: task.goalId, interval: .init(start: b.start, end: b.end),
                                         seconds: outstanding * b.duration / booked))
                }
            } else if outstanding > 0 {
                let end = part.completedAt ?? task.completedAt ?? task.updatedAt
                entries.append(Entry(taskId: task.id, goalId: task.goalId,
                                     interval: .init(start: end.addingTimeInterval(-outstanding), end: end), seconds: outstanding))
            }
            return entries
        }
    }

    public static let toleranceSeconds = 5.0
    /// Open tasks eligible for partial progress.
    public static func autoTickable(_ t: TaskItem) -> Bool {
        !t.isDeleted && !t.isDone && t.habitId == nil && t.skippedFor == nil
    }

    // MARK: Partial progress

    /// After a focus session on the task finished below its allocation: records the time done so far as the task's share
    /// (`progress` = done ÷ allocated), and pins the estimate to the allocation so the remaining time is right everywhere
    /// (`TaskRules.remainingMinutes`). Call once per finished session. Nil when nothing changes (done, habit, cancelled,
    /// not linked, or the allocation is reached).
    public static func recordingFocus(_ session: FocusSession, task t: TaskItem, blocks: [Block], sessions: [FocusSession]) -> TaskItem? {
        guard autoTickable(t), !session.isDeleted, session.credited != true, session.end != nil else { return nil }
        let index = Index(blocks: blocks, sessions: sessions)
        let allocMinutes = allocatedMinutes(t, blocks: index.blocks(t.id))
        let alloc = Double(allocMinutes) * 60
        let work = workSeconds(session)
        guard alloc > 0, work >= 30 else { return nil }
        let before = focusedSeconds(t.id, index: index, excluding: session.id)
        let banked = max(0, storedShare(t) * alloc - before)
        let done = before + work + banked
        guard done < alloc - toleranceSeconds else { return nil }
        var out = t
        out.estimateMinutes = allocMinutes
        out.progress = min(0.99, max(0.01, done / alloc))
        return out == t ? nil : out
    }

    /// Turns a finished partial session into one timed pair, or updates the existing pair.
    public static func recordingParts(_ session: FocusSession, task: TaskItem, data: AppData) -> TaskItem? {
        guard autoTickable(task), let end = session.end, workSeconds(session) > 0 else { return nil }
        let block = data.blocks.first { $0.id == session.blockId && !$0.isDeleted }
        if let block {
            guard SplitPolicy.canSplit(task: task, block: block, data: data) else { return nil }
        } else {
            guard SplitPolicy.canSplitTask(task, blocks: data.blocks, milestones: data.milestones, now: session.start)
            else { return nil }
        }
        let index = Index(blocks: data.blocks, sessions: data.sessions)
        let work = workSeconds(session)
        if let remaining = TaskParts.remaining(task), let minutes = remaining.estimateMinutes {
            guard (session.subtaskId ?? block?.subtaskId ?? remaining.id) == remaining.id else { return nil }
            let pending = index.sessions(task: task.id).lazy.filter { $0.id != session.id && $0.subtaskId == remaining.id }
                .reduce(remaining.unbankedFocusSeconds ?? 0) { $0 + workSeconds($1) }
            let seconds = pending + work
            guard seconds < Double(minutes) * 60 - toleranceSeconds else { return nil }
            let added = Int((seconds / 60).rounded(.down))
            let alreadyDone = task.subtasks.first(where: { $0.progressRole == .doneSoFar })?.estimateMinutes ?? 0
            var updated = added > 0
                ? TaskParts.partition(task, done: alreadyDone + added, allocation: alreadyDone + minutes, now: end)
                : task
            if let i = updated.subtasks.firstIndex(where: { $0.id == remaining.id }) {
                updated.subtasks[i].unbankedFocusSeconds = seconds.truncatingRemainder(dividingBy: 60)
            }
            return updated == task ? nil : updated
        }
        guard TaskParts.allocatedMinutes(task) == nil else { return nil }
        let allocation = allocatedMinutes(task, blocks: index.blocks(task.id))
        guard allocation > 1 else { return nil }
        let before = focusedSeconds(task.id, index: index, excluding: session.id)
        let banked = max(0, storedShare(task) * Double(allocation) * 60 - before)
        let seconds = before + work + banked
        guard seconds < Double(allocation) * 60 - toleranceSeconds else { return nil }
        let done = Int((seconds / 60).rounded(.down))
        guard done > 0 else { return nil }
        var updated = TaskParts.partition(task, done: done, allocation: allocation, now: end)
        if let i = updated.subtasks.firstIndex(where: { $0.progressRole == .remaining }) {
            updated.subtasks[i].unbankedFocusSeconds = seconds.truncatingRemainder(dividingBy: 60)
        }
        return updated
    }

    /// Banks a finished partial session inside one store mutation: the task gets its Done so far / Remaining pair, the
    /// session's open block is linked to Remaining, and the banked sessions are re-tagged to Done so far so they never
    /// count twice. Used when a session ends and for sessions closed as orphans after a crash. False = nothing to bank.
    @discardableResult
    public static func bankingParts(_ s: FocusSession, in d: inout AppData, now: Date) -> Bool {
        let taskId = s.taskId ?? s.blockId.flatMap { id in d.blocks.first { $0.id == id }?.taskId }
        guard let taskId, let t = d.tasks.firstIndex(where: { $0.id == taskId }), !d.tasks[t].isDone,
              let updated = recordingParts(s, task: d.tasks[t], data: d),
              let remaining = TaskParts.remaining(updated) else { return false }
        d.tasks[t] = updated
        d.tasks[t].updatedAt = now
        if let b = d.blocks.firstIndex(where: { $0.id == s.blockId && !$0.isDeleted && $0.completedAt == nil }) {
            TaskParts.link(&d.blocks[b], to: remaining, of: updated)
            d.blocks[b].updatedAt = now
        }
        if let part = updated.subtasks.first(where: { $0.progressRole == .doneSoFar }) {
            for i in d.sessions.indices where !d.sessions[i].isDeleted && d.sessions[i].end != nil &&
                (d.sessions[i].id == s.id || d.sessions[i].subtaskId == remaining.id) {
                d.sessions[i].subtaskId = part.id
                d.sessions[i].updatedAt = now
            }
        }
        return true
    }

    /// The calendar popover's "Partly done" on a block that isn't linked to a part, inside one store mutation: the block
    /// is ticked and its time counts as done (focus already in the block is not counted twice). A task that may split
    /// gets Done so far + Remaining, like a partial session (a later one merges into the same pair); a never-split task
    /// (Keep whole, pinned milestone, pinned or protected block) keeps the Round 2 share. Owner-written timed parts
    /// without a Remaining part are left as they are (the parts are the progress). False = no live block.
    @discardableResult
    public static func markingPartlyDone(block id: UUID, in d: inout AppData, now: Date) -> Bool {
        guard let b = d.blocks.firstIndex(where: { $0.id == id && !$0.isDeleted }) else { return false }
        let block = d.blocks[b]
        d.blocks[b].completedAt = now   // lint:ok "Partly done" is its own completion flow
        d.blocks[b].updatedAt = now
        guard let taskId = block.taskId, let t = d.tasks.firstIndex(where: { $0.id == taskId }),
              autoTickable(d.tasks[t]) else { return true }
        let task = d.tasks[t]
        let index = Index(blocks: d.blocks, sessions: d.sessions)
        let allocation = allocatedMinutes(task, blocks: index.blocks(task.id))
        guard allocation > 0 else { return true }
        let inBlock = index.sessions(block: block.id).reduce(0) { $0 + workSeconds($1) }
        let blockWork = max(0, block.duration - inBlock)
        var updated: TaskItem?
        if SplitPolicy.canSplit(task: task, block: block, blocks: d.blocks, milestones: d.milestones) {
            if let remaining = TaskParts.remaining(task), let minutes = remaining.estimateMinutes, minutes > 1 {
                let pending = index.sessions(task: task.id).lazy.filter { $0.subtaskId == remaining.id }
                    .reduce(remaining.unbankedFocusSeconds ?? 0) { $0 + workSeconds($1) }
                let added = max(1, min(minutes - 1, Int(((pending + blockWork) / 60).rounded(.down))))
                let alreadyDone = task.subtasks.first(where: { $0.progressRole == .doneSoFar })?.estimateMinutes ?? 0
                updated = TaskParts.partition(task, done: alreadyDone + added, allocation: alreadyDone + minutes, now: now)
            } else if TaskParts.allocatedMinutes(task) == nil, allocation > 1 {
                let total = creditedSeconds(task, index: index) + blockWork
                let done = max(1, min(allocation - 1, Int((total / 60).rounded(.down))))
                updated = TaskParts.partition(task, done: done, allocation: allocation, now: now)
            }
            if var split = updated, let remaining = TaskParts.remaining(split),
               let doneSoFar = split.subtasks.first(where: { $0.progressRole == .doneSoFar }) {
                if let i = split.subtasks.firstIndex(where: { $0.id == remaining.id }) { split.subtasks[i].unbankedFocusSeconds = nil }
                updated = split
                // Banked focus moves to Done so far so it never counts twice.
                for i in d.sessions.indices where !d.sessions[i].isDeleted && d.sessions[i].end != nil &&
                    d.sessions[i].subtaskId == remaining.id {
                    d.sessions[i].subtaskId = doneSoFar.id
                    d.sessions[i].updatedAt = now
                }
            }
        } else if TaskParts.allocatedMinutes(task) == nil {
            // Round 2: the time done becomes the task's share.
            let total = creditedSeconds(task, index: index) + blockWork
            var share = task
            share.estimateMinutes = allocation
            share.progress = min(0.99, max(0.01, total / (Double(allocation) * 60)))
            updated = share
        }
        if var updated, updated != task {
            updated.updatedAt = now
            d.tasks[t] = updated
        }
        return true
    }

    /// Time still to do for a missed block, for Replan: the block minus the focus already done in it, and never more than
    /// the task's own remaining time. Nil = move the whole block (no task, a habit, "Keep whole", pinned, or nothing done).
    public static func remainingSeconds(block b: Block, task t: TaskItem?, index: Index,
                                        blocks: [Block] = [], milestones: [Milestone] = []) -> Double? {
        guard let t, !t.isDone, b.end > b.start,
              SplitPolicy.canSplit(task: t, block: b, blocks: blocks, milestones: milestones) else { return nil }
        if let remaining = TaskParts.remaining(t), b.subtaskId == nil || b.subtaskId == remaining.id {
            return remaining.estimateMinutes.map { Double($0) * 60 }
        }
        if b.subtaskId != nil { return nil }
        let alloc = Double(allocatedMinutes(t, blocks: index.blocks(t.id))) * 60
        let doneTask = creditedSeconds(t, index: index)
        let inBlock = index.sessions(block: b.id).reduce(0) { $0 + workSeconds($1) }
        let left = min(b.duration - inBlock, alloc - doneTask)
        guard left < b.duration - 1 else { return nil }
        return max(0, left)
    }

    // MARK: Needs more time

    /// "Needs more time": the task gets `extraMinutes` more allocated time. A done task reopens; the time already done
    /// stays credited (it becomes the task's share), so only the extra time is left to do.
    public static func extending(_ t: TaskItem, by extraMinutes: Int, blocks: [Block], sessions: [FocusSession]) -> TaskItem {
        let index = Index(blocks: blocks, sessions: sessions)
        let alloc = allocatedMinutes(t, blocks: index.blocks(t.id))
        let done = creditedSeconds(t, index: index) / 60
        var out = t
        let total = alloc + max(0, extraMinutes)
        out.estimateMinutes = total
        if TaskParts.allocatedMinutes(t) != nil, extraMinutes > 0 {
            // The new part also takes any time the owner allocated beyond the timed parts, so the parts add up to `total`.
            let minutes = max(extraMinutes, total - TaskParts.timedMinutes(t))
            var part = Subtask(title: t.isDone || minutes > extraMinutes ? "Remaining" : "Extra time", estimateMinutes: minutes)
            if TaskParts.remaining(t) == nil {
                if let previous = out.subtasks.firstIndex(where: { $0.progressRole == .remaining }) {
                    out.subtasks[previous].progressRole = nil
                }
                // Existing timed work keeps its own allocation and completion when more time is booked.
                part.progressRole = .remaining
            }
            out.subtasks.append(part)
        }
        if out.isDone {
            out.completedAt = nil
            out.skippedFor = nil
            if out.status == .done { out.status = .open }
        }
        out.progress = TaskParts.allocatedMinutes(out) == nil && done > 0 && total > 0 ? min(0.99, max(0.01, done / Double(total))) : nil
        return out
    }
}
