import Foundation
import DoBearCore

/// The one way the app asks for a plan. A scope names which time to plan, a mode names how, and `input` builds the
/// planner's snapshot for a range (events, blocks, tasks). Work-day boundaries, overnight hours, days off and rest
/// days are resolved here, once, instead of at each button.
public struct PlannerService {
    public enum Scope: Equatable {
        /// The work day in progress (overnight hours belong to the day they started).
        case today
        /// The first working day that isn't a rest day after the work day containing `after`.
        case nextWorkDay(after: Date)
        /// The work day of a calendar date.
        case day(Date)
        /// The calendar week containing a date.
        case week(Date)
        /// An exact range (the coach's planning window).
        case range(DateInterval)
    }

    public enum Mode: Equatable {
        /// Fill free time with unscheduled work; booked blocks stay put.
        case fill
        /// The Plan buttons: work that belongs in the period (`WorkPick`), at a sensible pace. For a week, missed blocks move first.
        case pick
        /// The weekly review's plan for a coming week: `pick`, with work missed in the last days given time in that week.
        case coming
        /// Move missed and unfinished blocks to the earliest free time, from now on. Never adds work.
        case replan
        /// Carry unfinished work forward over the next seven days.
        case rollover
        /// Plan one coming day: carry unfinished work in, then fill what's left (the review's "Plan Monday").
        case dayAhead
        /// The quiet background pass: rollover after work, otherwise today's own blocks into free time. Only what was missed moves.
        case automatic(rollover: Bool)
    }

    public let preferences: PlannerPreferences
    public let calendar: Calendar
    public let now: Date
    public let input: (DateInterval) -> PlanningInput

    public init(preferences: PlannerPreferences, calendar: Calendar, now: Date, input: @escaping (DateInterval) -> PlanningInput) {
        self.preferences = preferences
        self.calendar = calendar
        self.now = now
        self.input = input
    }

    /// The range a scope covers.
    public func interval(_ scope: Scope) -> DateInterval {
        let p = preferences, cal = calendar
        switch scope {
        case .today:
            return p.workDay(for: p.anchorDay(containing: now, calendar: cal), calendar: cal)
        case .nextWorkDay(let after):
            let anchor = p.anchorDay(containing: after, calendar: cal)
            let day = p.nextWorkingDay(after: anchor, calendar: cal) ?? cal.date(byAdding: .day, value: 1, to: anchor)!
            return p.workDay(for: day, calendar: cal)
        case .day(let date):
            return p.workDay(for: cal.startOfDay(for: date), calendar: cal)
        case .week(let date):
            return cal.dateInterval(of: .weekOfYear, for: date) ?? DateInterval(start: cal.startOfDay(for: date), duration: 7 * 86_400)
        case .range(let r):
            return r
        }
    }

    /// The plan for a scope. `taskIDs` limits which tasks may be placed (nil = all).
    public func plan(_ scope: Scope, _ mode: Mode, taskIDs: Set<UUID>? = nil) -> PlanResult {
        let result = rawPlan(scope, mode, taskIDs: taskIDs)
        guard !result.infeasible.isEmpty else { return result }
        // Q5: work that doesn't fit travels with the plan as "Not placed", so the review shows it and nothing is lost.
        let snapshot = input(interval(scope))
        let known = Set(snapshot.tasks.map(\.id))
        // The Plan buttons choose the work, so only what's due in the period needs a decision; the rest waits in Tasks.
        let picked = mode == .pick || mode == .coming || mode == .dayAhead
        let unplaced = picked ? WorkPick.pressing(result.infeasible, snapshot) : result.infeasible.filter(known.contains)
        guard !unplaced.isEmpty else { return result }
        var changes = result.changeSet
        changes.notPlaced = unplaced
        return PlanResult(changeSet: changes, infeasible: result.infeasible)
    }

    private func rawPlan(_ scope: Scope, _ mode: Mode, taskIDs: Set<UUID>?) -> PlanResult {
        let range = interval(scope)
        func snapshot(_ r: DateInterval) -> PlanningInput {
            var s = input(r)
            if let ids = taskIDs { s.tasks = s.tasks.filter { ids.contains($0.id) } }
            return s
        }
        switch mode {
        case .fill:
            if case .today = scope { return Planner.planDay(input: snapshot(range)) }
            return Planner.planWeek(input: snapshot(range))
        case .replan:
            return Planner.replanDay(input: replanSnapshot(snapshot))
        case .pick:
            if case .week = scope { return Planner.replanWeek(day: replanSnapshot(snapshot), week: snapshot(range), picked: true) }
            guard case .today = scope else { return Planner.planPicked(input: snapshot(range)) }
            let picked = Planner.replanWeek(day: replanSnapshot(snapshot), week: snapshot(range), picked: true, todayOnly: true)
            var changes = picked.changeSet
            changes.title = "Plan today"
            return PlanResult(changeSet: changes, infeasible: picked.infeasible)
        case .coming:
            return Planner.planComing(input: snapshot(range))
        case .rollover:
            return Planner.rollover(input: snapshot(weekAhead(from: range)))
        case .dayAhead:
            return dayAhead(snapshot(range))
        case .automatic(let rollover):
            let today = interval(.today)
            var quiet = snapshot(rollover ? DateInterval(start: today.start, end: calendar.date(byAdding: .day, value: 7, to: today.end)!) : today)
            quiet.missedOnly = true
            return rollover ? Planner.rollover(input: quiet) : Planner.replanDay(input: quiet, spillDays: 0, includePastDays: false)
        }
    }

    /// Today's work day plus the replan spill, with the planning interval kept to today.
    private func replanSnapshot(_ snapshot: (DateInterval) -> PlanningInput) -> PlanningInput {
        let today = interval(.today)
        let end = calendar.date(byAdding: .day, value: Planner.replanSpillDays, to: today.end)!
        var s = snapshot(DateInterval(start: today.start, end: end))
        s.interval = today
        return s
    }

    private func weekAhead(from range: DateInterval) -> DateInterval {
        DateInterval(start: range.start, end: calendar.date(byAdding: .day, value: 7, to: range.start)!)
    }

    private func dayAhead(_ base: PlanningInput) -> PlanResult {
        var input = base
        let rollover = Planner.rollover(input: input).changeSet
        for change in rollover.ops {
            if let moved = change.after, let i = input.blocks.firstIndex(where: { $0.id == moved.id }) { input.blocks[i] = moved }
        }
        // A one-day interval holds at most one occurrence of each weekly routine.
        for i in input.tasks.indices where input.tasks[i].routine != nil { input.tasks[i].routine?.timesPerWeek = 1 }
        let additions = Planner.planPicked(input: input)
        return PlanResult(changeSet: ChangeSet(source: .rule, title: "Plan the day", ops: rollover.ops + additions.changeSet.ops),
                          infeasible: additions.infeasible)
    }
}

extension PlannerService {
    public static func snapPassedStarts(_ plan: ChangeSet, now: Date) -> ChangeSet {
        var copy = plan
        for i in copy.ops.indices where (plan.source != .user || copy.ops[i].suggested == true)
            && (copy.ops[i].kind == .add || copy.ops[i].kind == .move) {
            guard var b = copy.ops[i].after, b.start < now, b.start >= plan.createdAt.addingTimeInterval(-300) else { continue }
            let duration = b.duration
            b.start = roundUp5(now)
            b.end = b.start.addingTimeInterval(duration)
            copy.ops[i].after = b
        }
        return copy
    }
}

extension PlannerService {
    public func rest(day: Date, moveFixed: Set<UUID> = [], skipHabits: Bool = false) -> PlanResult {
        let start = calendar.startOfDay(for: day)
        let range = DateInterval(start: start, end: calendar.date(byAdding: .day, value: 8, to: start)!)
        return RestDay.propose(day: day, input: input(range), moveFixed: moveFixed, skipHabits: skipHabits)
    }
}

extension PlannerService {
    public enum KeepGoing {
        case plan(ChangeSet)
        /// Something that can't move is in the way: its title and start.
        case busy(String, Date)
        case notNow
        public var changeSet: ChangeSet? { if case .plan(let set) = self { set } else { nil } }
    }

    /// Continue only now. A gap since the end is not attributed to the task. Tasks booked straight after move back by as
    /// much as they need to; one that can't (an event or a pinned block in the way, the end of the day, its due time) takes
    /// its next free time instead. Events, pinned blocks and running sessions never move.
    public func keepGoing(_ block: Block, minutes: Int) -> KeepGoing {
        guard [10, 15].contains(minutes), block.end <= now, block.completedAt == nil,
              !block.isDeleted, !block.kind.isReservation else { return .notNow }
        let extend = now.timeIntervalSince(block.end) < 60
        let start = extend ? block.end : now
        let end = start.addingTimeInterval(Double(minutes) * 60)
        let snapshot = input(DateInterval(start: start, end: calendar.date(byAdding: .day, value: 8, to: end)!))
        let running = Set(snapshot.sessions.filter { !$0.isDeleted && $0.end == nil }.compactMap(\.blockId))
        let tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        /// A protected window the ended block sat in is its container, not something in its way.
        func inside(_ w: Block) -> Bool { w.kind == .protected && w.start < block.end && w.end > block.start }
        func movable(_ b: Block) -> Bool {
            [.task, .focus].contains(b.kind) && !b.isPinned && b.completedAt == nil && !running.contains(b.id)
                && b.taskId.flatMap { tasks[$0]?.habitId } == nil
        }
        let events = snapshot.events.filter { $0.occupiesTime && $0.end > $0.start }
        let later = snapshot.blocks.filter { !$0.isDeleted && $0.id != block.id && $0.end > start && !inside($0) }
            .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
        if let e = events.filter({ $0.start < end && $0.end > start }).min(by: { $0.start < $1.start }) { return .busy(e.title, e.start) }
        if let b = later.first(where: { $0.start < end && !movable($0) }) { return .busy(b.title, b.start) }

        var after = block
        if !extend {
            after = Block(title: block.title, taskId: block.taskId, goalId: block.goalId, kind: block.kind, start: start, end: end)
            after.subtaskId = block.subtaskId
        }
        after.end = end
        var op = ChangeOp(kind: extend ? .edit : .add, before: extend ? block : nil, after: after, reason: "\(TimeFormat.duration(minutes: minutes)) more")
        op.resizeAllowed = true
        var ops = [op], cursor = end, moved = [UUID: Block]()
        let anchor = preferences.anchorDay(containing: start, calendar: calendar)
        let dayEnd = max(preferences.hours(on: anchor, calendar: calendar).window(on: anchor, calendar: calendar).end, later.filter { preferences.anchorDay(containing: $0.start, calendar: calendar) == anchor }.map(\.end).max() ?? end)
        for b in later where movable(b) && b.start < cursor {
            let to = DateInterval(start: cursor, duration: b.duration)
            let task = b.taskId.flatMap { tasks[$0] }
            let due = task.map { snapshot.deadline(for: $0) } ?? .distantFuture
            var next = b
            let clear = to.end <= dayEnd && (to.end <= due || b.end > due)
                && !events.contains { $0.start < to.end && $0.end > to.start }
                && !later.contains { $0.id != b.id && !movable($0) && $0.start < to.end && $0.end > to.start }
            if clear {
                next.start = to.start; next.end = to.end
                cursor = to.end
            } else {
                var probe = snapshot
                probe.interval = DateInterval(start: cursor, end: snapshot.interval.end)
                probe.now = max(now, cursor)
                probe.blocks = snapshot.blocks.filter { $0.id != block.id && $0.id != b.id }.map { moved[$0.id] ?? $0 } + [after]
                guard let slot = FindTime.next(for: b, input: probe) else { return .busy(b.title, b.start) }
                next.start = slot.start; next.end = slot.end
            }
            // A step booked after this one must not end up before it.
            if let task, let step = later.first(where: { o in
                (moved[o.id] ?? o).start < next.end && o.start >= b.end && o.taskId.flatMap { tasks[$0]?.dependsOn }?.contains(task.id) == true && (!clear || !movable(o))
            }) { return .busy(step.title, step.start) }
            next.updatedAt = now
            moved[b.id] = next
            ops.append(ChangeOp(kind: .move, before: b, after: next, reason: "Makes room for " + TimeFormat.duration(minutes: minutes) + " more"))
        }
        return .plan(ChangeSet(source: .rule, title: "Keep going", ops: ops, createdAt: now))
    }
}
