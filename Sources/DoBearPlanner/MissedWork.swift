import Foundation
import DoBearCore

/// Q7: one daily review of work that didn't happen, at the end of work hours or at the next opening if the app was
/// closed. Each missed block offers Move to (a suggested slot), Tomorrow, Not placed or Done already. With
/// "Replan missed work automatically" on, the quiet background pass moves missed work instead and this review is skipped.
public enum MissedWork {
    public struct Item: Identifiable, Sendable {
        public var id: UUID { block.id }
        public let block: Block
        /// The earliest free slot from now that holds the block whole (nil when nothing fits in the next two weeks).
        public let suggested: DateInterval?
        /// The first free slot on the next working day (nil when none).
        public let tomorrow: DateInterval?
        public init(block: Block, suggested: DateInterval?, tomorrow: DateInterval?) {
            self.block = block; self.suggested = suggested; self.tomorrow = tomorrow
        }
    }

    /// When the review is due: `true` once today's work hours have ended (on a working day) and today isn't reviewed,
    /// or at any time when an earlier day still has unreviewed missed work. Never while automatic replanning is on.
    public static func isDue(now: Date, preferences p: PlannerPreferences, reviewedThrough: Date?, auto: Bool,
                             hasMissed: Bool, missedEarlier: Bool, calendar cal: Calendar) -> Bool {
        guard !auto, hasMissed else { return false }
        let today = p.anchorDay(containing: now, calendar: cal)
        if let done = reviewedThrough, done >= today { return false }
        let workEnd = p.hours(on: today, calendar: cal).window(on: today, calendar: cal).end
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        // Today's own missed work waits for the end of the day, however long ago the last review was.
        let earlierOpen = missedEarlier && (reviewedThrough.map { $0 < yesterday } ?? true)
        return now >= workEnd || earlierOpen
    }

    /// The first day the review covers: the day after the last reviewed day, at most `lookBackDays` back.
    public static func since(reviewedThrough: Date?, now: Date, calendar cal: Calendar, lookBackDays: Int = 7) -> Date {
        let floor = cal.date(byAdding: .day, value: -lookBackDays, to: cal.startOfDay(for: now))!
        guard let done = reviewedThrough else { return floor }
        return max(floor, cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: done))!)
    }

    /// Blocks that ended before `now` since `since`, not ticked off, with no session running on them, whose task (if
    /// any) is live and open. Habit occurrences whose day has passed and reservations are left out.
    public static func blocks(input: PlanningInput, since: Date) -> [Block] {
        let rules = input.eligibility
        let running = Set(input.sessions.filter { !$0.isDeleted && $0.end == nil }.compactMap(\.blockId))
        let habits = HabitPlacement(input, blocks: input.blocks)
        return input.blocks.filter { b in
            guard !b.isDeleted, !b.kind.isReservation, b.kind != .review, b.completedAt == nil, b.end > b.start,
                  b.end <= input.now, b.start >= since, !running.contains(b.id) else { return false }
            guard let id = b.taskId else { return true }
            guard let t = rules.byId[id], !t.isDeleted, !t.isDone else { return false }
            return t.habitId == nil || !habits.isStale(id, now: input.now)
        }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }

    /// The review rows. `input` should span from `since` to two weeks after now.
    public static func items(input: PlanningInput, since: Date) -> [Item] {
        let missed = blocks(input: input, since: since)
        guard !missed.isEmpty else { return [] }
        let cal = input.calendar, p = input.preferences
        var probe = input
        probe.interval = DateInterval(start: input.now, end: max(input.now, input.interval.end))
        let free = FreeTime.intervals(input: probe)
        let tomorrowDay = p.nextWorkingDay(after: p.anchorDay(containing: input.now, calendar: cal), calendar: cal)
        let tomorrow = tomorrowDay.map { p.workDay(for: $0, calendar: cal) }
        var taken = [DateInterval]()
        func first(_ gaps: [DateInterval], _ duration: TimeInterval) -> DateInterval? {
            for g in gaps {
                var start = g.start
                for t in taken.sorted(by: { $0.start < $1.start }) where t.start < start.addingTimeInterval(duration) && t.end > start {
                    start = max(start, t.end)
                }
                if start.addingTimeInterval(duration) <= g.end { return DateInterval(start: start, duration: duration) }
            }
            return nil
        }
        let rules = input.eligibility
        // A step that follows another missed step is offered time after it, whatever order they were missed in.
        var ends = [UUID: Date]()
        for b in input.blocks where !b.isDeleted && b.completedAt == nil && b.end > input.now {
            if let id = b.taskId { ends[id] = max(ends[id] ?? b.end, b.end) }
        }
        var order = [Block](), seen = Set<UUID>()
        func visit(_ b: Block) {
            guard seen.insert(b.id).inserted else { return }
            for step in b.taskId.flatMap({ rules.byId[$0] }).map({ TaskRules.blockers($0, byId: rules.byId) }) ?? [] {
                missed.filter { $0.taskId == step.id }.forEach(visit)
            }
            order.append(b)
        }
        missed.forEach(visit)
        var failed = Set<UUID>()
        let items = order.map { b -> Item in
            // An exam or appointment that has been and gone is ticked off, not moved.
            if let t = b.taskId.flatMap({ rules.byId[$0] }), TaskRules.hasHappened(t, now: input.now, calendar: cal, leavePastEventsAlone: input.preferences.leavePastEventsAlone) { return Item(block: b, suggested: nil, tomorrow: nil) }
            let free = p.savedRules == nil ? free : FreeTime.intervals(for: b, input: probe)
            let task = b.taskId.flatMap { rules.byId[$0] }
            let duration = input.timeLeft(in: b, task: task) ?? b.duration
            let limit = task.map { t -> Date in
                let due = input.deadline(for: t)
                return min(input.hardStop(for: t), due > input.now ? due : .distantFuture)
            } ?? .distantFuture
            let steps = task.map { TaskRules.blockers($0, byId: rules.byId) } ?? []
            guard !steps.contains(where: { failed.contains($0.id) || ends[$0.id] == nil }) else {
                if let id = b.taskId { failed.insert(id) }
                return Item(block: b, suggested: nil, tomorrow: nil)
            }
            let ready = steps.compactMap { ends[$0.id] }.max() ?? .distantPast
            let freeBeforeLimit = free.compactMap { g -> DateInterval? in
                let start = max(g.start, ready), end = min(limit, g.end)
                return start < end ? DateInterval(start: start, end: end) : nil
            }
            let suggested = first(freeBeforeLimit, duration)
            if let suggested {
                taken.append(suggested)
                if let id = b.taskId { ends[id] = max(ends[id] ?? suggested.end, suggested.end) }
            }
            else if let id = b.taskId { failed.insert(id) }
            let next = tomorrow.flatMap { day in first(freeBeforeLimit.filter { $0.start >= day.start && $0.start < day.end }, duration) }
            return Item(block: b, suggested: suggested, tomorrow: next)
        }
        return items.sorted { ($0.block.start, $0.id.uuidString) < ($1.block.start, $1.id.uuidString) }
    }

    /// Moves one missed block to `slot` using the length offered by the review.
    public static func move(_ block: Block, to slot: DateInterval, reason: String, now: Date) -> ChangeSet {
        var after = block
        after.start = slot.start
        after.end = slot.end
        after.updatedAt = now
        var op = ChangeOp(kind: .move, before: block, after: after, reason: reason)
        if after.duration != block.duration { op.resizeAllowed = true }
        return ChangeSet(source: .rule, title: "Missed work", ops: [op], createdAt: now)
    }

    /// Takes a missed block off the calendar. A task waits in Not placed; time for a goal with no task just goes.
    public static func park(_ block: Block, now: Date) -> ChangeSet {
        ChangeSet(source: .rule, title: "Take off calendar", ops: [ChangeOp(kind: .remove, before: block, after: nil, reason: "Taken off the calendar")],
                  createdAt: now)
    }
}

/// Q2: a goal block without a task asks once, when it starts or is opened: pick an existing task of that goal, create
/// one (title only), or Skip. Skipped or unanswered, the block stays a goal session that counts its hours.
public enum GoalBlockPrompt {
    /// True for a live goal block with no task that hasn't been answered yet.
    public static func needsTask(_ b: Block) -> Bool {
        !b.isDeleted && b.kind == .task && b.goalId != nil && b.taskId == nil && b.taskPromptAnswered != true && b.completedAt == nil
    }

    /// The block that should ask now: started (and not ended) goal blocks, earliest first.
    public static func due(blocks: [Block], now: Date) -> Block? {
        blocks.filter { needsTask($0) && $0.start <= now && now < $0.end }.min { $0.start < $1.start }
    }

    /// Open tasks of the block's goal to pick from (not done, not waiting), next steps first. Tasks already booked for
    /// later come last, so picking one doesn't leave it booked twice when another is free.
    public static func choices(for block: Block, tasks: [TaskItem], milestones: [Milestone] = [], blocks: [Block] = [], now: Date) -> [TaskItem] {
        let booked = Set(blocks.filter { !$0.isDeleted && $0.completedAt == nil && $0.end > now && $0.id != block.id }.compactMap(\.taskId))
        let steps = Dictionary(milestones.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func rank(_ t: TaskItem) -> (Int, Date, Int, Date) {
            let step = t.milestoneId.flatMap { steps[$0] }
            return (booked.contains(t.id) ? 1 : 0, t.dueDate ?? step?.dueDate ?? .distantFuture, step?.order ?? .max, t.createdAt)
        }
        return tasks.enumerated().filter { $0.element.goalId == block.goalId && !$0.element.isDeleted && !$0.element.isDone && $0.element.habitId == nil
            && TaskRules.status($0.element, now: now) != .waiting }
            .sorted { a, b in
                let x = rank(a.element), y = rank(b.element)
                return x == y ? a.offset < b.offset : x < y
            }.map(\.element)
    }

    /// Links the block to `task` (title follows the task); marks the prompt answered.
    public static func link(_ block: Block, to task: TaskItem, now: Date) -> Block {
        var b = block
        b.taskId = task.id
        b.title = task.title
        b.taskPromptAnswered = true
        b.updatedAt = now
        return b
    }

    /// Skip: the block stays a goal session; it won't ask again.
    public static func skip(_ block: Block, now: Date) -> Block {
        var b = block
        b.taskPromptAnswered = true
        b.updatedAt = now
        return b
    }
}

/// Q14: the planner settles an either/or group with the member that fits before its deadline (list order breaks ties)
/// and the review offers the unused alternative with Swap.
public enum ChoiceSwap {
    /// Replaces the chosen task's blocks in `plan` with blocks for `alternative`, placed in the same week's free time
    /// (its first slot at the chosen block's start when it fits, else the best slot). nil when it can't be placed.
    public static func swap(_ plan: ChangeSet, chosen: UUID, to alternative: TaskItem, input: PlanningInput) -> ChangeSet? {
        let removed = plan.ops.filter { $0.kind == .add && $0.after?.taskId == chosen }
        guard !removed.isEmpty else { return nil }
        var probe = input
        probe.blocks += plan.ops.filter { op in !removed.contains { $0.id == op.id } }.compactMap(\.after)
        let need = Double(max(5, TaskParts.schedulingMinutes(alternative))) * 60
        let start = removed.compactMap(\.after?.start).min()!
        let free = FreeTime.intervals(for: alternative, input: probe)
        let chunks: [DateInterval]
        if free.contains(where: { $0.start <= start && start.addingTimeInterval(need) <= $0.end }) {
            chunks = [DateInterval(start: start, duration: need)]
        } else if let slot = FindTime.candidates(for: alternative, input: probe, limit: 1).first {
            chunks = slot.chunks
        } else { return nil }
        var result = plan
        let at = plan.ops.firstIndex { $0.id == removed[0].id } ?? plan.ops.count
        result.ops.removeAll { op in removed.contains { $0.id == op.id } }
        let adds = chunks.map { chunk -> ChangeOp in
            var block = Block(title: alternative.title, taskId: alternative.id, goalId: alternative.goalId,
                              start: chunk.start, end: chunk.end, now: input.now)
            if let part = TaskParts.remaining(alternative) { TaskParts.link(&block, to: part, of: alternative) }
            return ChangeOp(kind: .add, before: nil, after: block, reason: "Either/or · swapped")
        }
        result.ops.insert(contentsOf: adds, at: min(at, result.ops.count))
        result.alternatives = (plan.alternatives ?? []).map { alt in
            guard alt.chosen == chosen else { return alt }
            return ChoiceAlternative(chosen: alternative.id, others: [chosen] + alt.others.filter { $0 != alternative.id })
        }
        return result
    }
}
