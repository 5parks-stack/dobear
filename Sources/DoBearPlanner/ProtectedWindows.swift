import Foundation
import DoBearCore

/// Protected blocks are containers the planner fills first. A scoped window (goal, milestone or task) only takes
/// matching eligible tasks; an unscoped one takes focus work (Top Thing, must-goal, deep or energizing tasks),
/// never small admin (< 15 min) or draining tasks. Empty space stays reserved. Pure and deterministic.
public enum ProtectedWindows {
    public static let minimumFocusMinutes = 15

    /// A goal session can use a goal window, but never impersonates a named task or milestone.
    public static func gaps(for block: Block, input: PlanningInput) -> [DateInterval] {
        guard block.kind == .task || block.kind == .focus else { return [] }
        if let id = block.taskId {
            guard let task = input.tasks.first(where: { $0.id == id && !$0.isDeleted }) else { return [] }
            return gaps(for: task, input: input)
        }
        guard let goal = block.goalId else { return [] }
        let session = TaskItem(id: block.id, title: block.title, goalId: goal, estimateMinutes: block.minutes, now: input.now)
        return gaps(for: session, input: input)
    }

    /// Explicit "next free" commands keep chronological order across both kinds of time.
    static func openings(for block: Block, input: PlanningInput) -> [DateInterval] {
        (FreeTime.intervals(for: block, input: input) + gaps(for: block, input: input)).sorted { $0.start < $1.start }
    }

    /// Live protected blocks overlapping `interval`, earliest first.
    public static func windows(_ blocks: [Block], in interval: DateInterval) -> [Block] {
        blocks.filter { !$0.isDeleted && $0.kind == .protected && $0.end > interval.start && $0.start < interval.end && $0.end > $0.start }
            .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }

    /// Whether the window's scope admits the task (eligibility is checked separately).
    public static func accepts(_ w: Block, _ t: TaskItem, goals: [Goal], milestones: [Milestone], calendar: Calendar = AppCalendar.current) -> Bool {
        guard w.kind == .protected, t.routine == nil, t.habitId == nil else { return false }
        // Older Coach reservations stored their scope in the ordinary link fields.
        if !w.isScopedProtection {
            if let id = w.taskId { return id == t.id }
            if let goal = w.goalId { return goal == t.goalId }
        }
        if w.isScopedProtection {
            if let id = w.protectedTaskId, id != t.id { return false }
            if let m = w.protectedMilestoneId, m != t.milestoneId { return false }
            if let g = w.protectedGoalId {
                let goal = t.goalId ?? t.milestoneId.flatMap { m in milestones.first { $0.id == m }?.goalId }
                if goal != g { return false }
            }
            return true
        }
        let minutes = TaskRules.remainingMinutes(t)
        guard minutes >= minimumFocusMinutes, t.energy != .draining else { return false }
        let top = t.topThingDay.map { calendar.isDate($0, inSameDayAs: w.start) } ?? false
        let must = goals.contains { $0.id == t.goalId && $0.priority == .must && !$0.isDeleted }
        return top || must || t.energy == .energizing || minutes >= 45
    }

    /// Fill order inside one window. Scoped: Top Thing, overdue, due date, milestone order.
    /// Unscoped: Top Thing, must-goal tasks, then deep/energizing work. Partly done first on ties.
    public static func order(_ tasks: [TaskItem], for w: Block, input: PlanningInput) -> [TaskItem] {
        let cal = input.calendar
        let marks = Dictionary(input.milestones.map { ($0.id, $0.order) }, uniquingKeysWith: { a, _ in a })
        func key(_ t: TaskItem) -> [Double] {
            let top = t.topThingDay.map { cal.isDate($0, inSameDayAs: w.start) } ?? false ? 0.0 : 1
            let due = input.deadline(for: t)
            let overdue = due < input.now ? 0.0 : 1
            let dueKey = due == .distantFuture ? Double.greatestFiniteMagnitude : due.timeIntervalSinceReferenceDate
            let partly = TaskRules.isPartlyDone(t) ? 0.0 : 1
            if w.isScopedProtection {
                return [top, overdue, dueKey, Double(t.milestoneId.flatMap { marks[$0] } ?? Int.max), partly]
            }
            let must = input.goals.contains { $0.id == t.goalId && $0.priority == .must } ? 0.0 : 1
            let deep = t.energy == .energizing || TaskRules.remainingMinutes(t) >= 45 ? 0.0 : 1
            return [top, must, deep, overdue, dueKey, partly]
        }
        return tasks.sorted { a, b in
            let ka = key(a), kb = key(b)
            if ka != kb { return ka.lexicographicallyPrecedes(kb) }
            return (a.createdAt, a.id.uuidString) < (b.createdAt, b.id.uuidString)
        }
    }

    /// Free time inside each protected window: work hours and rest days respected, other busy items (events, task
    /// blocks already placed) and the buffer subtracted. Windows on rest days yield nothing.
    public static func gaps(input: PlanningInput) -> [(window: Block, gap: DateInterval)] {
        let wins = windows(input.blocks, in: input.interval)
        guard !wins.isEmpty else { return [] }
        var open = input
        open.blocks.removeAll { $0.kind == .protected }
        let free = FreeTime.intervals(input: open)
        var out: [(Block, DateInterval)] = []
        for w in wins {
            let wi = DateInterval(start: w.start, end: w.end)
            for f in free { if let x = f.intersection(with: wi), x.duration > 0 { out.append((w, x)) } }
        }
        return out
    }

    /// The same, keeping to the owner's saved rule for `task`. A window set aside for that very goal or task counts anyway.
    static func gaps(following task: TaskItem, input: PlanningInput) -> [(window: Block, gap: DateInterval)] {
        let all = gaps(input: input)
        guard input.preferences.savedRules != nil else { return all }
        let goal = task.goalId ?? task.milestoneId.flatMap { id in input.milestones.first { $0.id == id }?.goalId }
        guard let own = input.preferences.following(goalId: goal, taskId: task.id) else { return all }
        var ruled = input
        ruled.preferences = own
        let kept = gaps(input: ruled)
        let mine = all.filter { $0.window.isScopedProtection }
        return (kept.filter { k in !mine.contains { $0.window.id == k.window.id } } + mine).sorted { $0.gap.start < $1.gap.start }
    }

    /// Gaps of windows that accept `task`, ascending.
    public static func gaps(for task: TaskItem, input: PlanningInput, onlyReleased: Bool = false) -> [DateInterval] {
        guard task.routine == nil, task.habitId == nil else { return [] }
        if onlyReleased && !input.blocks.contains(where: { !$0.isDeleted && $0.kind == .protected && $0.releasesUnusedTime == true }) {
            return []
        }
        let due = input.deadline(for: task)
        let entries = gaps(following: task, input: input)
        var candidates: [TaskItem]?
        return entries.compactMap { entry in
            guard !onlyReleased || entry.window.releasesUnusedTime == true else { return nil }
            if !accepts(entry.window, task, goals: input.goals, milestones: input.milestones, calendar: input.calendar) {
                guard entry.window.releasesUnusedTime == true else { return nil }
                // Test the owner's work against the full gap before clipping to the visitor's deadline.
                if candidates == nil {
                    let rules = input.eligibility
                    candidates = input.tasks.filter { rules.suggestable($0) }
                }
                let reserved = candidates?.contains { candidate in
                    let minutes = TaskParts.schedulingMinutes(candidate)
                    guard minutes > 0, accepts(entry.window, candidate, goals: input.goals, milestones: input.milestones,
                                             calendar: input.calendar) else { return false }
                    let end = entry.gap.start.addingTimeInterval(Double(minutes) * 60)
                    let limit = input.deadline(for: candidate)
                    return end <= entry.gap.end && (limit < input.now || end <= limit)
                }
                if reserved == true { return nil }
            }
            let end = due < input.now ? entry.gap.end : min(entry.gap.end, due)
            guard end > entry.gap.start else { return nil }
            return DateInterval(start: entry.gap.start, end: end)
        }
    }

    /// Recheck each enclosing window when a proposal is applied. Other occupied slots are
    /// supplied by the acceptance loop so moves and partial selections use the live schedule.
    public static func allows(_ block: Block, in window: Block, occupied: [Block], input: PlanningInput) -> Bool {
        var probe = input
        probe.blocks = occupied.filter { $0.kind != .protected } + [window]
        probe.interval = DateInterval(start: window.start, end: window.end)
        // A manual day may explicitly allow a Sunday or evening. Recheck the scope
        // without replacing that decision with the default working week.
        probe.preferences.workDays = Set(1...7)
        probe.preferences.restDays = nil
        probe.preferences.weekdayHours = nil
        probe.preferences.savedRules = nil
        probe.preferences.hours = WorkHours(startMinute: 0, endMinute: 1440)
        probe.preferences.freezeHorizonMinutes = 0
        return gaps(for: block, input: probe).contains { $0.start <= block.start && block.end <= $0.end }
    }

    /// The window (if any) a block sits inside: for drawing "in" a protected window.
    public static func container(of b: Block, in blocks: [Block]) -> Block? {
        guard b.kind != .protected else { return nil }
        return blocks.first { !$0.isDeleted && $0.kind == .protected && $0.start <= b.start && $0.end >= b.end }
    }

    /// Weekly repeat: one protected block per chosen weekday (1 = Sunday … 7 = Saturday) for `weeks` weeks,
    /// starting with the week of `first`, sharing one `seriesId`. Days before `first`'s day are skipped.
    public static func weekly(from first: Block, weekdays: Set<Int>, weeks: Int = 8, calendar cal: Calendar) -> [Block] {
        guard !weekdays.isEmpty, weeks > 0 else { return [first] }
        let series = first.seriesId ?? UUID()
        let startDay = cal.startOfDay(for: first.start)
        let offset = first.start.timeIntervalSince(startDay), length = first.duration
        var out: [Block] = []
        for i in 0..<(weeks * 7) {
            guard let day = cal.date(byAdding: .day, value: i, to: startDay),
                  weekdays.contains(cal.component(.weekday, from: day)) else { continue }
            var b = first
            if !out.isEmpty || day != startDay { b.id = UUID(); b.calendarEventId = nil }
            b.start = day.addingTimeInterval(offset); b.end = b.start.addingTimeInterval(length)
            b.seriesId = series
            out.append(b)
        }
        return out
    }

    /// "Protected · Mindset" / "Protected" label for a tile.
    public static func label(_ w: Block, goals: [Goal], milestones: [Milestone], tasks: [TaskItem]) -> String {
        if let id = w.protectedTaskId, let t = tasks.first(where: { $0.id == id }) { return "Protected · " + t.title }
        if let id = w.protectedMilestoneId, let m = milestones.first(where: { $0.id == id }) { return "Protected · " + m.title }
        if let id = w.protectedGoalId, let g = goals.first(where: { $0.id == id }) { return "Protected · " + g.title }
        return "Protected"
    }
}

extension ProtectedWindows {
    /// Tasks a window can be scoped to: open (not done, not deleted), not routines, matching `query`
    /// (title, case- and diacritic-insensitive). Due first, then title.
    public static func taskTargets(_ tasks: [TaskItem], query: String = "") -> [TaskItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return tasks.filter { t in
            !t.isDeleted && !t.isDone && t.status != .done && t.routine == nil
                && (q.isEmpty || t.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
        }
        .sorted { a, b in
            let da = a.dueDate ?? .distantFuture, db = b.dueDate ?? .distantFuture
            if da != db { return da < db }
            return (a.title.localizedLowercase, a.id.uuidString) < (b.title.localizedLowercase, b.id.uuidString)
        }
    }
}

/// Drag-to-create on the calendar grid: the minutes from the column top that a drag from `fromY` to `toY`
/// selects. Short selections (under an hour) snap to 5 minutes, longer ones to 15; `free` places to the minute.
/// The result is at least one step long and stays inside `0...totalMinutes`.
public enum GridSelectionSnap {
    public static func range(fromY: Double, toY: Double, hourHeight: Double, totalMinutes: Int, free: Bool) -> (start: Int, end: Int) {
        let a = max(0, min(fromY, toY)) / hourHeight * 60
        let b = max(0, max(fromY, toY)) / hourHeight * 60
        let step: Double = free ? 1 : (b - a) < 60 ? 5 : 15
        var s = Int((a / step).rounded(.down) * step)
        var e = Int((b / step).rounded(.up) * step)
        if e - s < Int(step) { e = s + Int(step) }
        let total = max(Int(step), totalMinutes)
        e = min(e, total)
        s = min(s, e - Int(step))
        return (max(0, s), e)
    }
}

public extension GridSelectionSnap {
    enum Edge: Sendable { case top, bottom, move }

    /// A selection being adjusted before it's made into anything, snapped exactly like task blocks: an edge moves by
    /// a change snapped to 5 minutes (1 with `precise`), never shorter than 5 minutes; a move puts the start on the
    /// block grid (5 minutes under an hour long, 15 from an hour, 1 with `free`). Minutes are from the top of the
    /// grid and never leave it.
    static func adjust(start: Int, end: Int, edge: Edge, by delta: Double, totalMinutes: Int, free: Bool, precise: Bool) -> (start: Int, end: Int) {
        let total = max(5, totalMinutes)
        switch edge {
        case .top:
            let change = DayLayout.snap(minutes: delta, step: precise ? 1 : 5)
            return (min(max(0, start + change), end - 5), end)
        case .bottom:
            let change = DayLayout.snap(minutes: delta, step: precise ? 1 : 5)
            return (start, max(min(total, end + change), start + 5))
        case .move:
            let length = end - start
            let step: Double = free ? 1 : length < 60 ? 5 : 15
            let s = min(max(0, DayLayout.snap(minutes: Double(start) + delta, step: step)), total - length)
            return (s, s + length)
        }
    }
}
