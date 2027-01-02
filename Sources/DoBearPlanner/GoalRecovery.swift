import Foundation
import DoBearCore

/// Q19: when a goal is Behind or At risk, show the full shortfall ("3 h short before Friday") and offer four ways to
/// close it, each one reviewable `ChangeSet`: add hours from this week's free time, trim optional tasks, move a
/// flexible date (never a fixed one such as an exam), or borrow time from a lower-priority goal (showing what that does
/// to the lender, "Spanish: On track → Behind"). Pure and deterministic; works with AI off.
public enum GoalRecovery {
    public struct Shortfall: Equatable, Sendable {
        /// Minutes of work needed to get back to the expected pace, after the goal's work already booked this week.
        public let minutes: Int
        /// The last working day of this week the shortfall is measured against.
        public let by: Date
        /// "3 h short before Friday".
        public let text: String
        public init(minutes: Int, by: Date, text: String) { self.minutes = minutes; self.by = by; self.text = text }
    }

    public enum Option: String, CaseIterable, Sendable {
        case addHours, trim, moveDate, borrow
        public var label: String {
            switch self {
            case .addHours: "Add hours"
            case .trim: "Do less"
            case .moveDate: "Move a flexible date"
            case .borrow: "Take time from another goal"
            }
        }
    }

    public struct Proposal: Sendable {
        public let option: Option
        public let changeSet: ChangeSet
        /// One line under the option: "Adds 3 h this week", "Saves 2 h", "Launch: 9 Jan → 16 Jan", "Spanish: On track → Behind".
        public let summary: String
        public init(option: Option, changeSet: ChangeSet, summary: String) { self.option = option; self.changeSet = changeSet; self.summary = summary }
    }

    /// Everything the options need. `input` covers now until the end of this week.
    public struct Context {
        public var goal: Goal
        public var goals: [Goal]
        public var trajectories: [UUID: Trajectory]
        public var milestones: [Milestone]
        public var input: PlanningInput
        public init(goal: Goal, goals: [Goal], trajectories: [UUID: Trajectory], milestones: [Milestone], input: PlanningInput) {
            self.goal = goal; self.goals = goals; self.trajectories = trajectories; self.milestones = milestones; self.input = input
        }
        var tasks: [TaskItem] { input.tasks }
        var now: Date { input.now }
        var calendar: Calendar { input.calendar }
    }

    /// Total minutes a goal stands for: its hours target, else the planned minutes of all its tasks, else its weekly
    /// hours over ten weeks. nil when nothing says how big it is.
    static func totalMinutes(_ goal: Goal, tasks: [TaskItem]) -> Double? {
        if goal.measure == .hours, let h = goal.targetHours, h > 0 { return h * 60 }
        let planned = tasks.filter { !$0.isDeleted && $0.goalId == goal.id && $0.skippedFor == nil }
            .reduce(0) { $0 + TaskParts.plannedMinutes($1) }
        if planned > 0 { return Double(planned) }
        if let w = goal.weeklyHours, w > 0 { return w * 600 }
        return nil
    }

    static func bookedMinutes(_ goal: UUID, blocks: [Block], from: Date, to: Date) -> Int {
        blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.goalId == goal && $0.completedAt == nil
            && $0.start >= from && $0.start < to }
            .reduce(0) { $0 + $1.minutes }
    }

    /// The full shortfall for a Behind or At risk goal; nil when it isn't behind or nothing is missing.
    public static func shortfall(_ c: Context) -> Shortfall? {
        guard let t = c.trajectories[c.goal.id], !t.isDone, t.status == .behind || t.status == .offTrack,
              let total = totalMinutes(c.goal, tasks: c.tasks) else { return nil }
        let gap = max(0, t.expectedFraction - t.progressFraction)
        let booked = bookedMinutes(c.goal.id, blocks: c.input.blocks, from: c.now, to: c.input.interval.end)
        let raw = Int((gap * total).rounded()) - booked
        let minutes = Int((Double(raw) / 5).rounded(.up)) * 5
        guard minutes >= 5 else { return nil }
        let by = lastWorkingDay(c.input)
        let day = TimeFormat.weekday(by, wide: true, calendar: c.calendar)
        return Shortfall(minutes: minutes, by: by, text: TimeFormat.duration(minutes: minutes) + " short before " + day)
    }

    static func lastWorkingDay(_ input: PlanningInput) -> Date {
        let cal = input.calendar
        var day = cal.startOfDay(for: input.interval.end.addingTimeInterval(-1))
        while day > input.now {
            if input.preferences.isWorking(day, calendar: cal) { return day }
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        return cal.startOfDay(for: input.now)
    }

    /// The options that apply, in a fixed order. An option with nothing to offer is left out.
    public static func options(_ c: Context) -> [Proposal] {
        guard let short = shortfall(c) else { return [] }
        return [addHours(c, short), trim(c, short), moveDate(c, short), borrow(c, short)].compactMap { $0 }
    }

    // MARK: Add hours

    /// Kept clear on both sides of an added session.
    static let breakMinutes = 10

    /// Books the goal's unscheduled tasks, then goal sessions (25–60 min), into this week's free time up to the shortfall.
    /// Sessions are shared across the days left, with breaks and mealtimes kept, and no day goes over the planner's own
    /// limit. What doesn't fit is said, not squeezed in.
    public static func addHours(_ c: Context, _ short: Shortfall) -> Proposal? {
        var probe = WeekLoad.linked(c.input), left = short.minutes, ops = [ChangeOp]()
        if probe.preferences.meals == nil { probe.preferences.meals = Defaults.meals }
        let limits = WorkPick.limits(probe, free: FreeTime.intervals(input: probe))
        var total = WorkPick.booked(probe), own = [Date: Int]()
        for b in probe.blocks where b.goalId == c.goal.id && !b.isDeleted && !b.kind.isReservation && c.input.interval.includes(b.start) {
            own[WorkPick.day(b.start, probe), default: 0] += b.minutes
        }
        func room(_ day: Date) -> Int { (limits[day] ?? 0) - (total[day] ?? 0) }
        func add(_ block: Block) {
            ops.append(.init(kind: .add, before: nil, after: block, reason: "More time for " + c.goal.title))
            probe.blocks.append(block)
            let day = WorkPick.day(block.start, probe)
            total[day, default: 0] += block.minutes
            own[day, default: 0] += block.minutes
        }
        let rules = probe.eligibility
        let open = c.tasks.filter { $0.goalId == c.goal.id && $0.habitId == nil && $0.routine == nil
            && rules.suggestable($0) && !rules.isScheduled($0) }
            .sorted { ($0.dueDate ?? .distantFuture, $0.createdAt, $0.id.uuidString) < ($1.dueDate ?? .distantFuture, $1.createdAt, $1.id.uuidString) }
        // Finding a time only needs this week's bookings and these tasks' own history, not years of other work.
        let ids = Set(open.map(\.id)), since = min(c.now, c.input.interval.start).addingTimeInterval(-2 * 86_400)
        probe.blocks.removeAll { $0.end < since && !($0.taskId.map(ids.contains) ?? false) }
        for task in open where left > 0 {
            let need = TaskParts.schedulingMinutes(task)
            guard need > 0, need <= left + 15, let slot = FindTime.candidates(for: task, input: probe, limit: 12).first(where: { slot in
                Dictionary(grouping: slot.chunks) { WorkPick.day($0.start, probe) }.allSatisfy { day, parts in
                    parts.reduce(0) { $0 + Int($1.duration / 60) } <= room(day)
                }
            }) else { continue }
            for chunk in slot.chunks {
                var block = Block(title: task.title, taskId: task.id, goalId: c.goal.id, start: chunk.start, end: chunk.end, now: c.now)
                if let part = TaskParts.remaining(task) { TaskParts.link(&block, to: part, of: task) }
                add(block)
            }
            left -= need
        }
        while left >= 25 {
            let length = min(60, left) / 5 * 5, seconds = Double(length) * 60, pad = Double(breakMinutes) * 60
            let busy = probe.blocks.filter { !$0.isDeleted && !$0.kind.isReservation }
            let starts = FreeTime.intervals(goalId: c.goal.id, input: probe).compactMap { gap -> Date? in
                // Free time is rounded up to five minutes, so a block can end just before it.
                let last = busy.filter { $0.end <= gap.start }.map(\.end).max(), next = busy.filter { $0.start >= gap.end }.map(\.start).min()
                let start = max(gap.start, last?.addingTimeInterval(pad) ?? gap.start), end = min(gap.end, next?.addingTimeInterval(-pad) ?? gap.end)
                return start.addingTimeInterval(seconds) <= end && room(WorkPick.day(start, probe)) >= length ? start : nil
            }
            // The day with the least on this goal, then the least booked, then the soonest.
            guard let start = starts.min(by: { a, b in
                let x = WorkPick.day(a, probe), y = WorkPick.day(b, probe)
                return (own[x] ?? 0, total[x] ?? 0, a) < (own[y] ?? 0, total[y] ?? 0, b)
            }) else { break }
            add(Block(title: c.goal.title, goalId: c.goal.id, start: start, end: start.addingTimeInterval(seconds), now: c.now))
            left -= length
        }
        guard !ops.isEmpty else { return nil }
        ops.sort { ($0.after!.start, $0.id.uuidString) < ($1.after!.start, $1.id.uuidString) }
        let added = TimeFormat.duration(minutes: ops.compactMap(\.after).reduce(0) { $0 + $1.minutes })
        let fits = left < 25
        let set = ChangeSet(source: .rule, title: "Add hours: " + c.goal.title, summary: fits ? short.text : "Fits " + added + " of the " + short.text,
                            ops: ops, createdAt: c.now)
        return Proposal(option: .addHours, changeSet: set, summary: fits ? "Adds " + added + " this week" : "Fits " + added + " this week, not all of it")
    }

    // MARK: Trim

    /// Optional tasks: open, no due date, not under a pinned milestone, not today's Top Thing, not waiting or locked.
    static func optionalTasks(_ c: Context) -> [TaskItem] {
        let pinned = Set(c.milestones.filter { !$0.isDeleted && $0.isPinned }.map(\.id))
        let rules = c.input.eligibility
        return c.tasks.filter { t in
            t.goalId == c.goal.id && !t.isDone && !t.isDeleted && t.dueDate == nil && t.habitId == nil && t.routine == nil
                && t.topThingDay == nil && !(t.milestoneId.map(pinned.contains) ?? false) && rules.suggestable(t, allowScheduled: true)
        }.sorted { (TaskRules.remainingMinutes($0), $1.createdAt) > (TaskRules.remainingMinutes($1), $0.createdAt) }
    }

    /// Halves long optional tasks (50 min or more, down to 25) and drops short ones, largest first, until the shortfall is saved.
    public static func trim(_ c: Context, _ short: Shortfall) -> Proposal? {
        var saved = 0, edits = [EditOp]()
        for t in optionalTasks(c) where saved < short.minutes {
            let left = TaskRules.remainingMinutes(t)
            guard left > 0 else { continue }
            if left >= 50 {
                let shorter = max(25, left / 2 / 5 * 5)
                var e = EditOp(kind: .estimate, subject: t.title, before: TimeFormat.duration(minutes: left),
                               after: TimeFormat.duration(minutes: shorter), reason: "Shorten an optional task")
                e.taskId = t.id
                e.minutes = t.estimateMinutes - (left - shorter)
                edits.append(e)
                saved += left - shorter
            } else {
                var e = EditOp(kind: .drop, subject: t.title, before: TimeFormat.duration(minutes: left), after: "Dropped",
                               reason: "Drop an optional task")
                e.taskId = t.id
                edits.append(e)
                saved += left
            }
        }
        guard !edits.isEmpty else { return nil }
        var set = ChangeSet(source: .rule, title: "Do less: " + c.goal.title, summary: short.text, ops: [], createdAt: c.now)
        set.edits = edits
        return Proposal(option: .trim, changeSet: set, summary: "Saves " + TimeFormat.duration(minutes: saved))
    }

    // MARK: Move a flexible date

    /// Moves the next flexible date a week later: the goal's earliest open, unpinned milestone that has a due date, else
    /// the goal's own end date. Fixed dates never move: pinned milestones, and exams and other result dates.
    public static func moveDate(_ c: Context, _ short: Shortfall) -> Proposal? {
        let cal = c.calendar
        let weeks = max(1, Int((Double(short.minutes) / 600).rounded(.up)))
        func later(_ d: Date) -> Date { cal.date(byAdding: .day, value: 7 * weeks, to: d)! }
        var set = ChangeSet(source: .rule, title: "Move a date: " + c.goal.title, summary: short.text, ops: [], createdAt: c.now)
        if let m = c.milestones.filter({ $0.goalId == c.goal.id && !$0.isDeleted && !$0.isDone && !$0.isPinned
                && ($0.dueDate ?? .distantPast) >= cal.startOfDay(for: c.now) })
            .min(by: { ($0.dueDate!, $0.order) < ($1.dueDate!, $1.order) }), let due = m.dueDate {
            let new = later(due)
            var e = EditOp(kind: .milestoneDue, subject: m.title, before: TimeFormat.date(due, now: c.now, calendar: c.calendar), after: TimeFormat.date(new, now: c.now, calendar: c.calendar),
                           reason: "Flexible date")
            e.milestoneId = m.id
            e.originalEnd = due
            e.date = new
            set.edits = [e]
            return Proposal(option: .moveDate, changeSet: set, summary: m.title + ": " + e.before + " → " + e.after)
        }
        guard c.goal.goalKind != .outcome, let end = c.goal.endDate, end >= c.now else { return nil }
        let new = later(end)
        var e = EditOp(kind: .goalEnd, subject: c.goal.title, before: TimeFormat.date(end, now: c.now, calendar: c.calendar), after: TimeFormat.date(new, now: c.now, calendar: c.calendar), reason: "Flexible date")
        e.goalId = c.goal.id
        e.originalEnd = end
        e.date = new
        set.edits = [e]
        return Proposal(option: .moveDate, changeSet: set, summary: c.goal.title + ": " + e.before + " → " + e.after)
    }

    // MARK: Borrow

    static func statusWord(_ s: GoalStatus) -> String {
        switch s {
        case .ahead: "Ahead"
        case .onPace: "On track"
        case .behind: "Behind"
        case .offTrack: "At risk"
        case .notStarted: "Not started"
        }
    }

    /// Takes this week's upcoming blocks of one lower-priority goal that isn't behind (lower priority first, then the
    /// most ahead) and gives them to this goal, up to the shortfall. The summary shows the lender's status after.
    public static func borrow(_ c: Context, _ short: Shortfall) -> Proposal? {
        func rank(_ p: GoalPriority) -> Int { p == .must ? 0 : 1 }
        let lenders = c.goals.filter { g in
            guard g.id != c.goal.id, !g.isDeleted, !g.archived, !g.isCompleted, !g.isPaused, rank(g.priority) >= rank(c.goal.priority),
                  let t = c.trajectories[g.id], !t.isDone, t.status != .behind && t.status != .offTrack else { return false }
            return true
        }.sorted { a, b in
            let ga = c.trajectories[a.id].map { $0.progressFraction - $0.expectedFraction } ?? 0
            let gb = c.trajectories[b.id].map { $0.progressFraction - $0.expectedFraction } ?? 0
            return (rank(a.priority), ga, b.title) > (rank(b.priority), gb, a.title)
        }
        let cutoff = c.now.addingTimeInterval(Double(max(0, c.input.preferences.freezeHorizonMinutes)) * 60)
        for lender in lenders {
            let blocks = c.input.blocks.filter { !$0.isDeleted && !$0.kind.isReservation && !$0.isPinned && $0.completedAt == nil
                && $0.goalId == lender.id && $0.start >= cutoff && $0.start < c.input.interval.end }
                .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
            guard !blocks.isEmpty else { continue }
            var taken = 0, ops = [ChangeOp]()
            for b in blocks where taken < short.minutes {
                var after = b
                after.goalId = c.goal.id
                after.taskId = nil
                after.subtaskId = nil
                after.title = c.goal.title
                after.updatedAt = c.now
                ops.append(.init(kind: .edit, before: b, after: after, reason: "Borrowed from " + lender.title))
                taken += b.minutes
            }
            let t = c.trajectories[lender.id]!
            let total = totalMinutes(lender, tasks: c.tasks) ?? Double(max(taken * 4, 600))
            let after = Analytics.status(progress: max(0, t.progressFraction - Double(taken) / total),
                                         expected: t.expectedFraction, pace: nil, weekElapsed: 0).status
            let set = ChangeSet(source: .rule, title: "Take time: " + c.goal.title, summary: short.text, ops: ops, createdAt: c.now)
            return Proposal(option: .borrow, changeSet: set,
                            summary: lender.title + ": " + statusWord(t.status) + " → " + statusWord(after))
        }
        return nil
    }
}
