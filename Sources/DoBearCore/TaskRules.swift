import Foundation

/// Pure rules for round-7 task flexibility: waiting, either/or groups and if/then dependencies.
/// Everything takes plain values so it is testable and usable from the planner and the UI alike.
public enum TaskRules {

    // MARK: Status

    /// The status a task shows right now. A waiting task whose `waitingUntil` has passed resurfaces as open.
    public static func status(_ t: TaskItem, now: Date) -> TaskStatus {
        if t.isDone { return .done }
        if t.status == .waiting {
            if let until = t.waitingUntil, until <= now { return .open }
            return .waiting
        }
        return .open
    }

    public static func isWaiting(_ t: TaskItem, now: Date) -> Bool { status(t, now: now) == .waiting }

    /// Waiting = blocked on someone or something. Older stores used this for "Done for now"; those tasks keep
    /// working as waiting (blocked) tasks with no progress. Existing `progress` is kept.
    public static func markWaiting(_ t: TaskItem, on: String?, until: Date?) -> TaskItem {
        var t = t
        t.status = .waiting
        let on = on?.trimmingCharacters(in: .whitespacesAndNewlines)
        t.waitingOn = (on?.isEmpty ?? true) ? nil : on
        t.waitingUntil = until
        t.completedAt = nil
        return t
    }

    public static func unblock(_ t: TaskItem) -> TaskItem {
        var t = t
        t.status = t.isDone ? .done : .open
        t.waitingOn = nil; t.waitingUntil = nil
        return t
    }

    /// Subtask progress (done, total); nil when there are no subtasks.
    public static func progress(_ t: TaskItem) -> (done: Int, total: Int)? {
        guard !t.subtasks.isEmpty else { return nil }
        return (t.subtasks.filter(\.isDone).count, t.subtasks.count)
    }

    // MARK: Partly done

    /// Default share when the user marks a task partly done.
    public static let defaultPartialProgress = 0.5

    /// Clamps a progress value to whole percents in 1…99 %. nil, NaN and ≤ 0 mean "not started" (nil).
    /// 100 % is not a partial state: it is capped at 99 % (completing is a separate, explicit action).
    public static func clampProgress(_ p: Double?) -> Double? {
        guard let p, p.isFinite, p > 0 else { return nil }
        let percent = min(99, max(1, (p * 100).rounded()))
        return percent / 100
    }

    /// Partly done = open (or waiting) with some progress. Done tasks are never partly done.
    public static func isPartlyDone(_ t: TaskItem) -> Bool { !t.isDone && progressFraction(t) > 0 }

    public static func progressFraction(_ t: TaskItem) -> Double {
        if let total = TaskParts.allocatedMinutes(t) { return total > 0 ? Double(TaskParts.doneMinutes(t)) / Double(total) : 0 }
        return clampProgress(t.progress) ?? 0
    }

    /// Share still to do, 0…1 (0 for done tasks).
    public static func remainingFraction(_ t: TaskItem) -> Double {
        t.isDone ? 0 : 1 - progressFraction(t)
    }

    /// Remaining estimate: `estimateMinutes × (1 − progress)`, rounded up; 0 for done tasks.
    public static func remainingMinutes(_ t: TaskItem) -> Int {
        guard !t.isDone else { return 0 }
        if let total = TaskParts.allocatedMinutes(t) { return max(0, total - TaskParts.doneMinutes(t)) }
        let est = max(0, t.estimateMinutes)
        return Int((Double(est) * remainingFraction(t)).rounded(.up))
    }

    /// Sets partial progress (clamped; nil clears it). A done task is reopened, because partly done is not done;
    /// a waiting task stays waiting (blocked work can carry progress).
    public static func setProgress(_ t: TaskItem, _ progress: Double?) -> TaskItem {
        var t = t
        t.progress = clampProgress(progress)
        if t.isDone {
            t.completedAt = nil
            t.skippedFor = nil
            if t.status == .done { t.status = .open }
        }
        return t
    }

    /// "Partly done" with the default 50 %, or the given share.
    public static func markPartlyDone(_ t: TaskItem, progress: Double = defaultPartialProgress) -> TaskItem {
        setProgress(t, progress)
    }

    // MARK: Dependencies

    /// Live, not-yet-done tasks this task is waiting for.
    public static func blockers(_ t: TaskItem, byId: [UUID: TaskItem]) -> [TaskItem] {
        (t.dependsOn ?? []).compactMap { byId[$0] }.filter { !$0.isDone && !$0.isDeleted }
    }

    public static func isLocked(_ t: TaskItem, byId: [UUID: TaskItem]) -> Bool { !blockers(t, byId: byId).isEmpty }

    /// True when the task had dependencies, all are done, and the last one finished within `window`.
    public static func justUnlocked(_ t: TaskItem, byId: [UUID: TaskItem], now: Date, window: TimeInterval = 86_400) -> Bool {
        let deps = (t.dependsOn ?? []).compactMap { byId[$0] }.filter { !$0.isDeleted }
        guard !t.isDone, !deps.isEmpty, deps.allSatisfy(\.isDone) else { return false }
        let last = deps.compactMap(\.completedAt).max() ?? .distantPast
        return now.timeIntervalSince(last) < window
    }

    /// Whether `task` may depend on `prerequisite` without forming a cycle.
    public static func canDepend(_ task: UUID, on prerequisite: UUID, byId: [UUID: TaskItem]) -> Bool {
        guard task != prerequisite else { return false }
        // A cycle forms if `prerequisite` already (transitively) depends on `task`.
        var stack = [prerequisite], seen = Set<UUID>()
        while let id = stack.popLast() {
            if id == task { return false }
            guard seen.insert(id).inserted else { continue }
            stack.append(contentsOf: byId[id]?.dependsOn ?? [])
        }
        return true
    }

    /// Adds the dependency, or returns nil when it would form a cycle.
    public static func addingDependency(_ t: TaskItem, on prerequisite: UUID, byId: [UUID: TaskItem]) -> TaskItem? {
        guard canDepend(t.id, on: prerequisite, byId: byId) else { return nil }
        var t = t
        var deps = t.dependsOn ?? []
        if !deps.contains(prerequisite) { deps.append(prerequisite) }
        t.dependsOn = deps
        return t
    }

    /// Tags as typed: lower case, split at spaces, commas and #, without repeats.
    public static func tags(in text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "#" })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: Scheduling

    /// Whether a task belongs in scheduling suggestions: open, not waiting, not locked.
    public static func schedulable(_ t: TaskItem, byId: [UUID: TaskItem], now: Date) -> Bool {
        !t.isDeleted && t.skippedFor == nil && status(t, now: now) == .open && !isLocked(t, byId: byId)
    }

    // MARK: Suggestions (single source of truth)

    /// Why a task may not be suggested or scheduled by a rule. Every deterministic suggestion and planning path
    /// asks `Eligibility`, so a new task state plugs in here once.
    public enum Ineligible: String, Sendable, Equatable {
        case deleted, done, skipped, waiting, locked, goalRemoved, milestoneRemoved, scheduled, choiceTaken
        /// The task's goal is an outcome whose exams are over, or a paused goal (goal kinds).
        case goalClosed
        /// Something that happens at a set time (an exam, an appointment) whose time has passed.
        case past
    }

    /// Precomputed eligibility over one snapshot. Pure: build it from plain values, ask it questions.
    public struct Eligibility {
        public let byId: [UUID: TaskItem]
        public let now: Date
        let openBlockTasks: Set<UUID>
        let goals: [UUID: Goal]
        let milestones: [UUID: Milestone]
        /// Either/or groups already decided: a member is done (chosen) or has an open block.
        let takenGroups: [UUID: UUID]
        /// Goals that take no new planned work: archived, completed, paused, and outcomes past their exams.
        private let leavePastEventsAlone: Bool
        let closedGoals: Set<UUID>

        public init(tasks: [TaskItem], blocks: [Block] = [], goals: [Goal] = [], milestones: [Milestone] = [], now: Date, leavePastEventsAlone: Bool = false) {
            let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            self.init(byId: byId, blocks: blocks, goals: goals, milestones: milestones, now: now, leavePastEventsAlone: leavePastEventsAlone)
        }

        public init(byId: [UUID: TaskItem], blocks: [Block] = [], goals: [Goal] = [], milestones: [Milestone] = [], now: Date, leavePastEventsAlone: Bool = false) {
            self.leavePastEventsAlone = leavePastEventsAlone
            self.byId = byId
            self.now = now
            let open = Set(blocks.filter { TaskRules.isOpenBlock($0, now: now) }.compactMap(\.taskId))
            openBlockTasks = open
            self.goals = Dictionary(goals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            self.milestones = Dictionary(milestones.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let marks = milestones.filter { !$0.isDeleted }
            // Archived and completed goals take no new planned work either (their tasks stay, unplanned).
            closedGoals = Set(goals.filter { g in
                !g.isDeleted && (g.archived || g.isCompleted
                    || ((g.isPaused || g.goalKind == .outcome)
                        && OutcomeTimeline.blocksPlanning(goal: g, milestones: marks, now: now)))
            }.map(\.id))
            var taken: [UUID: UUID] = [:]
            for t in byId.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) where !t.isDeleted {
                guard let g = t.choiceGroupId, taken[g] == nil else { continue }
                if (t.isDone && t.skippedFor == nil) || open.contains(t.id) { taken[g] = t.id }
            }
            takenGroups = taken
        }

        /// The first reason the task is not eligible, or nil when it may be suggested.
        /// `allowScheduled` keeps tasks that already have an open block (Top Thing, routines).
        public func ineligible(_ t: TaskItem, allowScheduled: Bool = false) -> Ineligible? {
            if t.isDeleted { return .deleted }
            if t.skippedFor != nil { return .skipped }
            if t.isDone { return .done }
            if let g = t.goalId, let goal = goals[g], goal.isDeleted { return .goalRemoved }
            if let m = t.milestoneId, let mark = milestones[m], mark.isDeleted { return .milestoneRemoved }
            if let g = t.goalId, closedGoals.contains(g) { return .goalClosed }
            if let g = t.choiceGroupId, let chosen = takenGroups[g], chosen != t.id { return .choiceTaken }
            if TaskRules.hasHappened(t, now: now, leavePastEventsAlone: leavePastEventsAlone) { return .past }
            if TaskRules.status(t, now: now) == .waiting { return .waiting }
            if TaskRules.isLocked(t, byId: byId) { return .locked }
            if !allowScheduled && t.routine == nil && openBlockTasks.contains(t.id) { return .scheduled }
            return nil
        }

        public func suggestable(_ t: TaskItem, allowScheduled: Bool = false) -> Bool {
            ineligible(t, allowScheduled: allowScheduled) == nil
        }

        /// Eligible, or a later step whose earlier steps are all in `booked`: it may move, but never before they end.
        public func movable(_ t: TaskItem, booked: Set<UUID>) -> Bool {
            switch ineligible(t, allowScheduled: true) {
            case nil: true
            case .locked: TaskRules.blockers(t, byId: byId).allSatisfy { booked.contains($0.id) }
            default: false
            }
        }

        public func isScheduled(_ t: TaskItem) -> Bool { openBlockTasks.contains(t.id) }

        /// What to actually suggest for `t`: itself when eligible; when it is locked, its first eligible
        /// prerequisite (depth first, in `dependsOn` order) with `unblocks` = `t`. nil when nothing is actionable.
        public func actionable(_ t: TaskItem, allowScheduled: Bool = false) -> (task: TaskItem, unblocks: TaskItem?)? {
            if suggestable(t, allowScheduled: allowScheduled) { return (t, nil) }
            guard ineligible(t, allowScheduled: allowScheduled) == .locked else { return nil }
            var seen: Set<UUID> = [t.id]
            func walk(_ x: TaskItem) -> TaskItem? {
                for b in TaskRules.blockers(x, byId: byId) where seen.insert(b.id).inserted {
                    if suggestable(b, allowScheduled: allowScheduled) { return b }
                    if ineligible(b, allowScheduled: allowScheduled) == .locked, let deeper = walk(b) { return deeper }
                }
                return nil
            }
            return walk(t).map { ($0, t) }
        }

        /// Keeps list order but at most one member of each either/or group, and no duplicates.
        public func onePerChoiceGroup(_ tasks: [TaskItem]) -> [TaskItem] {
            var groups = Set<UUID>(), ids = Set<UUID>()
            return tasks.filter { t in
                guard ids.insert(t.id).inserted else { return false }
                guard let g = t.choiceGroupId else { return true }
                return groups.insert(g).inserted
            }
        }

        /// Eligible tasks in the given order, one per either/or group.
        public func suggestions(_ tasks: [TaskItem], allowScheduled: Bool = false) -> [TaskItem] {
            onePerChoiceGroup(tasks.filter { suggestable($0, allowScheduled: allowScheduled) })
        }
    }

    /// An exam, appointment or flight whose own time has passed. Late work can still be done; these can't, so nothing
    /// offers them new time. The task stays on the list to tick off or give a new date.
    public static func hasHappened(_ t: TaskItem, now: Date, calendar: Calendar = AppCalendar.current, leavePastEventsAlone: Bool) -> Bool {
        guard leavePastEventsAlone else { return false }
        guard let due = t.dueDate, due < now, t.habitId == nil, t.routine == nil, namesAnEvent(t.title) else { return false }
        let dateOnly = due == calendar.startOfDay(for: due)
        let end = dateOnly ? calendar.date(byAdding: .day, value: 1, to: due)! : due.addingTimeInterval(Double(max(0, t.estimateMinutes)) * 60)
        return end <= now
    }

    /// "Economics – Final exam", "Sit the Econ exam", "Dentist appointment"; not "Revise for the exam" or "Book a dentist appointment".
    static func namesAnEvent(_ title: String) -> Bool {
        let plain = title.lowercased().replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
        let words = plain.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init)
        guard let first = words.first, !first.hasPrefix("organi"), !eventWork.contains(first), !words.contains(where: practice.contains) else { return false }
        if words.starts(with: ["interview", "with"]) || words.starts(with: ["appointment", "with"]) { return true }
        if first == "flight", words.dropFirst().prefix(2).contains(where: { $0.contains(where: \.isNumber) }) { return true }
        let events = "exam|examination|midterm|viva|interview|appointment|flight|wedding|concert|graduation|funeral"
        // The event closes the title ("Final exam 2"), or opens it before a dash or colon ("Exam: Economics").
        // A place or a person can follow it: "Final exam in Hall B", "Interview with Lina".
        return plain.range(of: #"\b(\#(events))\s*(\d+|paper \d+)?[\s.!?]*$"#, options: .regularExpression) != nil
            || plain.range(of: #"\b(\#(events))\s+(in|at|on|with)\s+\S"#, options: .regularExpression) != nil
            || plain.range(of: #"\bflight\s+(\S+\s+){0,2}to\s+\S"#, options: .regularExpression) != nil
            || plain.range(of: #"^\s*(final |the )?(\#(events))\s*[:–—-]"#, options: .regularExpression) != nil
    }
    private static let practice: Set<String> = ["cancelled", "canceled", "recorded", "recording", "mock", "practice", "practise", "past", "sample", "prep", "preparation", "revision", "for", "about", "after", "before", "from"] // lint:ok Recognise either spelling in imported task titles.
    /// First words that make it work around an event rather than the event.
    private static let eventWork: Set<String> = [
        "add", "analyse", "analyze", "apply", "arrange", "attach", "claim", "collect", "compare", "compile", "complete", "debrief", "discuss", "document", "expense", "film", "follow",
        "invoice", "log", "outline", "photograph", "pick", "post", "proofread", "publish", "refund", "reimburse", "rehearse", "reflect", "return", "rewrite", "share", "sign", "thank", "translate", "watch", "ask", "book", "buy", "call", "cancel", "change", "check", "choose", "confirm", "create", "design", "do",
        "draft", "edit", "email", "find", "finish", "fix", "get", "grade", "learn", "make", "mark", "message", "move", "organise",
        "pack", "pay", "plan", "practise", "practice", "prep", "prepare", "print", "read", "rebook", "record", "register", "reply",
        "request", "reschedule", "research", "resit", "retake", "review", "revise", "ring", "schedule", "send", "set", "sort", "start",
        "study", "submit", "summarise", "summarize", "text", "transcribe", "update", "upload", "write"] // lint:ok Recognise either spelling in imported task titles.

    /// A live, unfinished block that has not ended yet.
    public static func isOpenBlock(_ b: Block, now: Date) -> Bool { !b.isDeleted && !b.kind.isReservation && b.completedAt == nil && b.end > now }

    /// One-shot eligibility check. Prefer building `Eligibility` once when checking many tasks.
    public static func suggestable(_ t: TaskItem, byId: [UUID: TaskItem], blocks: [Block] = [], now: Date,
                                   goals: [Goal] = [], milestones: [Milestone] = [], allowScheduled: Bool = false, leavePastEventsAlone: Bool = false) -> Bool {
        Eligibility(byId: byId, blocks: blocks, goals: goals, milestones: milestones, now: now, leavePastEventsAlone: leavePastEventsAlone)
            .suggestable(t, allowScheduled: allowScheduled)
    }

    /// Sort key that puts partly done tasks first ("finish what you started"), then the larger share done.
    public static func finishFirst(_ a: TaskItem, _ b: TaskItem) -> Bool? {
        let pa = progressFraction(a), pb = progressFraction(b)
        return pa == pb ? nil : pa > pb
    }

    // MARK: Either/or

    /// Live siblings in the same either/or group (excluding the task).
    public static func siblings(_ t: TaskItem, in tasks: [TaskItem]) -> [TaskItem] {
        guard let g = t.choiceGroupId else { return [] }
        return tasks.filter { $0.choiceGroupId == g && $0.id != t.id && !$0.isDeleted }
    }

    /// Puts `a` and `b` in one either/or group (joining an existing group if either has one).
    public static func linkChoice(_ a: TaskItem, _ b: TaskItem) -> (TaskItem, TaskItem) {
        let g = a.choiceGroupId ?? b.choiceGroupId ?? UUID()
        var a = a, b = b
        a.choiceGroupId = g; b.choiceGroupId = g
        return (a, b)
    }

    /// Completes (or reopens) a task, applying either/or rules. Returns every changed task.
    /// Completing closes open siblings as "skipped (chose X)"; reopening restores siblings it skipped.
    public static func toggle(_ id: UUID, in tasks: [TaskItem], now: Date) -> [TaskItem] {
        guard var t = tasks.first(where: { $0.id == id }) else { return [] }
        let before = t
        var out: [TaskItem] = []
        if t.isDone {
            t.completedAt = nil
            t.status = t.status == .done ? .open : t.status
            t.skippedFor = nil
            TaskParts.reconcile(&t, before: before, now: now)
            out.append(t)
            for var s in siblings(t, in: tasks) where s.skippedFor == id {
                s.completedAt = nil; s.skippedFor = nil
                if s.status == .done { s.status = .open }
                out.append(s)
            }
        } else {
            t.completedAt = now
            if t.status == .waiting { t.status = .done }
            t.skippedFor = nil
            TaskParts.reconcile(&t, before: before, now: now)
            out.append(t)
            for var s in siblings(t, in: tasks) where !s.isDone {
                s.completedAt = now; s.skippedFor = id
                out.append(s)
            }
        }
        return out
    }

    // MARK: Block sync

    /// Blocks whose completion must follow the given tasks: each live block linked (`taskId`) to a changed task is
    /// completed when the task is done and reopened when it is not. Returns only the blocks that changed.
    public static func syncedBlocks(for tasks: [TaskItem], blocks: [Block], now: Date) -> [Block] {
        // Either/or members closed as "skipped" leave their blocks alone (no time was spent on them).
        let done = Dictionary(tasks.map { ($0.id, $0.isDone ? ($0.completedAt ?? now) : nil) }, uniquingKeysWith: { a, _ in a })
        let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let skipped = Set(tasks.filter { $0.skippedFor != nil }.map(\.id))
        var out: [Block] = []
        for var b in blocks where !b.isDeleted {
            guard let id = b.taskId, !skipped.contains(id), let parentTarget = done[id] else { continue }
            let target: Date?
            if let partId = b.subtaskId {
                guard let part = byId[id]?.subtasks.first(where: { $0.id == partId }) else { continue }
                target = part.isDone ? part.completedAt ?? now : nil
            } else {
                target = parentTarget
            }
            if let at = target, b.completedAt == nil { b.completedAt = at; b.updatedAt = now; out.append(b) }
            else if target == nil, b.completedAt != nil { b.completedAt = nil; b.updatedAt = now; out.append(b) }
        }
        return out
    }

    /// Sets a task done or not done (via `toggle`, so either/or rules apply) and syncs linked blocks.
    /// Returns the changed tasks and blocks; empty when the task is already in that state.
    public static func setDone(_ id: UUID, done: Bool, tasks: [TaskItem], blocks: [Block], now: Date) -> (tasks: [TaskItem], blocks: [Block]) {
        guard let t = tasks.first(where: { $0.id == id }), t.isDone != done else { return ([], []) }
        let changed = toggle(id, in: tasks, now: now)
        return (changed, syncedBlocks(for: changed, blocks: blocks, now: now))
    }

    /// "skipped (chose A)" for an auto-closed either/or member.
    public static func skippedLabel(_ t: TaskItem, byId: [UUID: TaskItem]) -> String? {
        guard let chosen = t.skippedFor else { return nil }
        return "Skipped (chose " + (byId[chosen]?.title ?? "another") + ")"
    }

    // MARK: Anytime today

    /// "Do today" without a time: the task becomes due on `day` (its start of day) and no block is created.
    /// Nil when it is already due that day (nothing to change).
    public static func dueToday(_ t: TaskItem, day: Date, calendar: Calendar = AppCalendar.current) -> TaskItem? {
        let start = calendar.startOfDay(for: day)
        if let due = t.dueDate, calendar.isDate(due, inSameDayAs: start) { return nil }
        var t = t
        t.dueDate = start
        return t
    }

    /// A drop on "Anytime today": the task becomes due on `day` and its open blocks (not ticked off) are unscheduled,
    /// so it lands in the list instead of silently keeping its slot. `task` is nil when the due date is already `day`;
    /// `unscheduled` are the tombstoned blocks. Ticked-off blocks are history and stay. Nil for a done, deleted or
    /// habit task, or when there is nothing to change.
    public static func doTodayAnytime(_ t: TaskItem, blocks: [Block], day: Date, calendar: Calendar = AppCalendar.current, now: Date)
        -> (task: TaskItem?, unscheduled: [Block])? {
        guard !t.isDeleted, !t.isDone, t.habitId == nil else { return nil }
        let task = dueToday(t, day: day, calendar: calendar)
        let open = blocks.filter { $0.taskId == t.id && !$0.isDeleted && $0.completedAt == nil }.map { b -> Block in
            var b = b; b.deletedAt = now; b.updatedAt = now; return b
        }
        if task == nil && open.isEmpty { return nil }
        return (task, open)
    }

    /// Overdue on the Today page: due before the current work day (overnight hours keep yesterday's date as
    /// "today" until the after-midnight tail ends, so a task dropped at 00:30 isn't shown as overdue).
    public static func isOverdue(_ t: TaskItem, workDay: Date, calendar: Calendar = AppCalendar.current) -> Bool {
        guard let due = t.dueDate else { return false }
        return due < calendar.startOfDay(for: workDay)
    }

    /// The last booking of each task whose booked time has all gone by unticked. A task with time still to come, or being
    /// worked on now, isn't missed.
    public static func missed(blocks: [Block], sessions: [FocusSession], now: Date) -> [UUID: Block] {
        let running = Set(sessions.filter { !$0.isDeleted && $0.end == nil }.flatMap { [$0.taskId, $0.blockId] }.compactMap { $0 })
        var last = [UUID: Block]()
        for b in blocks where !b.isDeleted && !b.kind.isReservation && b.kind != .review && b.completedAt == nil && b.end > b.start {
            guard let t = b.taskId else { continue }
            if last[t].map({ b.end > $0.end }) ?? true { last[t] = b }
        }
        return last.filter { $0.value.end <= now && !running.contains($0.key) && !running.contains($0.value.id) }
    }

    /// Today's unscheduled tasks: open, not a habit occurrence, due on `day`, with no open block anywhere.
    public static func anytimeToday(_ tasks: [TaskItem], blocks: [Block], day: Date, calendar: Calendar = AppCalendar.current) -> [TaskItem] {
        let scheduled = Set(blocks.filter { !$0.isDeleted && $0.completedAt == nil }.compactMap(\.taskId))
        return tasks.filter {
            guard !$0.isDeleted, !$0.isDone, $0.habitId == nil, !scheduled.contains($0.id), let due = $0.dueDate else { return false }
            return calendar.isDate(due, inSameDayAs: day)
        }
    }
}
