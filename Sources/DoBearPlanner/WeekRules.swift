import Foundation
import DoBearCore

/// Keeps a goal's weekly hours going after setup: whatever a week is short of becomes goal sessions, after counting
/// everything already booked. Pure and deterministic; works with AI off.
public enum WeekTopUp {
    /// Share of the week's work time left free, so a topped-up week is never full.
    static let slack = 0.2

    /// Session blocks to add on top of `input.blocks`. `input.interval` is the week.
    static func sessions(input original: PlanningInput, seasons: [Season]) -> [ChangeOp] {
        var input = WeekLoad.linked(original)
        let week = input.interval
        var room = room(input)
        var ops = [ChangeOp]()
        // Core goals first, so a week that runs out of room is short on Secondary ones.
        let goals = input.goals.filter { plans($0, input: input) }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        // Days are hardest to find for goals tied to certain ones.
        let ordered = goals.filter { $0.weekRhythm?.days != nil } + goals.filter { $0.weekRhythm?.days == nil }
        for priority in [GoalPriority.must, .worth] {
            for goal in ordered where goal.priority == priority {
                guard let window = window(goal, week: week, seasons: seasons, input: input) else { continue }
                let share = min(1, window.duration / week.duration)
                let booked = input.blocks.filter { WeekLoad.counts($0) && $0.goalId == goal.id && week.includes($0.start) }
                let short = Int(Double(goal.weeklyMinutes) * share) - booked.reduce(0) { $0 + $1.minutes }
                var budget = FirstWeekPlanner.GoalBudget(goalId: goal.id, title: goal.title, minutes: 0, tasks: [], timing: timing(goal))
                if let r = goal.weekRhythm, r.sessions > 0, r.minutes > 0 {
                    let wanted = Int((Double(r.sessions) * share).rounded()) - booked.count
                    let count = min(wanted, Int((Double(short) / Double(r.minutes)).rounded(.up)), room / r.minutes)
                    guard count > 0 else { continue }
                    // The planner takes off the sessions it can see, so ask for those too.
                    budget.sessions = count + booked.filter { window.includes($0.start) }.count
                    budget.minutes = budget.sessions * r.minutes
                    budget.days = r.days
                } else {
                    budget.minutes = min(short, room) / 5 * 5
                    guard budget.minutes >= 25 else { continue }
                }
                var probe = input
                probe.interval = window
                let label = label(goal)
                let added = FirstWeekPlanner.planHours(input: probe, budgets: [budget], mealGaps: input.preferences.avoidsMeals).ops.map { op in
                    var op = op
                    if op.reason != "Protected time" { op.reason = label }
                    return op
                }
                ops += added
                input.blocks += added.compactMap(\.after)
                room -= added.reduce(0) { $0 + ($1.after?.minutes ?? 0) }
            }
        }
        return ops
    }

    /// Goals that take planned time. Keep-up goals need a check-in, not hours, unless they were given sessions.
    static func plans(_ g: Goal, input: PlanningInput) -> Bool {
        !g.isDeleted && !g.archived && !g.isCompleted && !g.isSupportArea && g.weeklyMinutes > 0
            && (g.goalKind != .keepUp || (g.weekRhythm?.sessions ?? 0) > 0)
            && !OutcomeTimeline.blocksPlanning(goal: g, milestones: input.milestones.filter { !$0.isDeleted }, now: input.now, calendar: input.calendar)
    }

    /// The part of the week inside the goal's season and own dates, and before its exam day. nil = none of it.
    static func window(_ g: Goal, week: DateInterval, seasons: [Season], input: PlanningInput) -> DateInterval? {
        let cal = input.calendar
        func dayAfter(_ d: Date) -> Date { cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: d))! }
        var start = week.start, end = week.end
        if let season = seasons.first(where: { $0.id == g.seasonId }) {
            guard !season.isDeleted else { return nil }
            start = max(start, cal.startOfDay(for: season.start)); end = min(end, dayAfter(season.end))
        }
        if let s = g.startDate { start = max(start, cal.startOfDay(for: s)) }
        if let e = g.endDate { end = min(end, dayAfter(e)) }
        if let exam = OutcomeTimeline.workDeadline(goal: g, milestones: input.milestones.filter { !$0.isDeleted }, now: input.now, calendar: cal) {
            // Between two exams the later one still needs work, so only the last one closes the week.
            let last = OutcomeTimeline.lastEvent(goal: g, milestones: input.milestones.filter { !$0.isDeleted }) ?? exam
            end = min(end, cal.startOfDay(for: last))
        }
        return end > start ? DateInterval(start: start, end: end) : nil
    }

    static func timing(_ g: Goal) -> FirstWeekPlanner.Timing {
        g.weekRhythm?.time.flatMap(FirstWeekPlanner.Timing.init(rawValue:))
            ?? (FirstWeekPlanner.isWorkout(g.title) ? .late : g.priority == .must ? .focus : .middle)
    }

    /// "3 × 45 min a week", "5h a week".
    static func label(_ g: Goal) -> String {
        if let r = g.weekRhythm, r.sessions > 0 { return "\(r.sessions) × " + TimeFormat.duration(minutes: r.minutes) + " a week" }
        return TimeFormat.duration(minutes: g.weeklyMinutes) + " a week"
    }

    /// Minutes that can still be booked with `slack` of the week's work time left over.
    static func room(_ input: PlanningInput) -> Int {
        let free = FreeTime.intervals(input: input).reduce(0.0) { $0 + $1.duration }
        return max(0, Int((free - WeekLoad.workSeconds(input) * slack) / 60))
    }
}

/// Makes a week lighter, for the weekly review's check-in and the Coach. It only ever takes flexible work off the
/// calendar: the tasks stay on the list, and anything fixed, due soon or already under way is left alone.
public enum WeekLoad {
    /// "Too much work" aims a fifth below the week just gone.
    static let lighter = 0.8
    /// And never above this share of the week's work time.
    static let ceiling = 0.6

    /// Days past its date after which a task no longer has to stay this week.
    static let longOverdue = 3

    static func counts(_ b: Block) -> Bool { !b.isDeleted && !b.kind.isReservation && b.end > b.start }

    /// DoBear work booked in a range.
    public static func minutes(_ blocks: [Block], in range: DateInterval) -> Int {
        blocks.filter { counts($0) && range.includes($0.start) }.reduce(0) { $0 + $1.minutes }
    }

    /// Work time in the whole range with nothing booked, including the part that has passed.
    static func workSeconds(_ input: PlanningInput) -> Double {
        var empty = input
        empty.blocks = []; empty.events = []
        empty.now = min(input.now, input.interval.start.addingTimeInterval(-86_400))
        return FreeTime.intervals(input: empty).reduce(0.0) { $0 + $1.duration }
    }

    /// Blocks with the goal of their task, milestone or habit filled in.
    static func linked(_ input: PlanningInput) -> PlanningInput {
        var out = input
        let tasks = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let marks = Dictionary(input.milestones.map { ($0.id, $0.goalId) }, uniquingKeysWith: { a, _ in a })
        let habits = Dictionary(input.habits.map { ($0.id, $0.goalId) }, uniquingKeysWith: { a, _ in a })
        for i in out.blocks.indices where out.blocks[i].goalId == nil {
            guard let t = out.blocks[i].taskId.flatMap({ tasks[$0] }) else { continue }
            out.blocks[i].goalId = t.goalId ?? t.milestoneId.flatMap { marks[$0] } ?? t.habitId.flatMap { habits[$0] ?? nil }
        }
        return out
    }

    /// Upcoming blocks in the week that may move at all: not pinned, done, started, reserved, a habit or a review.
    static func movable(_ input: PlanningInput) -> [Block] {
        input.blocks.filter { b in
            counts(b) && (b.kind == .task || b.kind == .focus) && input.interval.includes(b.start) && b.start > input.now
                && !RestDay.isFixed(b, input: input)
        }
    }

    /// Blocks that can come off to make the week lighter, the ones to give up first at the front. Leaves out Top
    /// Things, anything due or examined by a week after this one, and each Core goal's last block. Work whose date went
    /// by days ago is not "due soon": it comes first.
    public static func easeable(_ original: PlanningInput) -> [Block] {
        let input = linked(original)
        let cal = input.calendar
        let limit = cal.date(byAdding: .day, value: 7, to: input.interval.end)!
        let tasks = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let goals = Dictionary(input.goals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let marks = Dictionary(input.milestones.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let old = cal.date(byAdding: .day, value: -longOverdue, to: cal.startOfDay(for: input.now))!
        func lapsed(_ b: Block) -> Bool { b.taskId.flatMap { tasks[$0]?.dueDate }.map { $0 < old } ?? false }
        func due(_ b: Block) -> Date {
            var dates = [Date]()
            if let t = b.taskId.flatMap({ tasks[$0] }) {
                if !lapsed(b) { dates.append(input.deadline(for: t)) }
                if let m = t.milestoneId.flatMap({ marks[$0] }), !m.isDone, let d = m.dueDate { dates.append(d) }
            }
            if let g = b.goalId.flatMap({ goals[$0] }) {
                if let d = OutcomeTimeline.workDeadline(goal: g, milestones: input.milestones.filter { !$0.isDeleted }, now: input.now, calendar: cal) { dates.append(d) }
                if let d = g.endDate { dates.append(d) }
            }
            return dates.min() ?? .distantFuture
        }
        func core(_ b: Block) -> Bool { b.goalId.flatMap { goals[$0] }?.priority == .must }
        let open = movable(input).filter { b in
            if let t = b.taskId.flatMap({ tasks[$0] }), t.topThingDay != nil { return false }
            return due(b) > limit
        }
        // Each goal's first block of the week goes last, and a Core goal's not at all, unless a fixed one does that job.
        var started = Set<UUID>()
        let openIDs = Set(open.map(\.id))
        var left = [UUID?: Int]()
        for b in input.blocks where counts(b) && input.interval.includes(b.start) {
            left[b.goalId, default: 0] += b.minutes
            if !openIDs.contains(b.id), let g = b.goalId { started.insert(g) }
        }
        var tiers: [[Block]] = [[], [], [], []]
        for b in open.sorted(by: { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }) {
            if let g = b.goalId, started.insert(g).inserted {
                if !core(b) { tiers[3].append(b) }
            } else { tiers[lapsed(b) ? 0 : core(b) ? 2 : 1].append(b) }
        }
        // Always from the goal with the most still booked, so no goal carries the whole cut.
        return tiers.flatMap { tier -> [Block] in
            var rest = tier, out = [Block]()
            while !rest.isEmpty {
                let i = rest.indices.max { x, y in
                    let a = rest[x], b = rest[y]
                    let ma = left[a.goalId] ?? 0, mb = left[b.goalId] ?? 0
                    if ma != mb { return ma < mb }
                    return (due(a), a.start, a.id.uuidString) < (due(b), b.start, b.id.uuidString)
                }!
                let b = rest.remove(at: i)
                left[b.goalId, default: 0] -= b.minutes
                out.append(b)
            }
            return out
        }
    }

    /// How many minutes a lighter week holds, given the week it follows.
    static func target(after previous: Int, input: PlanningInput) -> Int {
        let most = Int(workSeconds(input) / 60 * ceiling)
        return previous > 0 ? min(most, Int(Double(previous) * lighter)) : most
    }

    /// `plan` (which may be empty) with enough flexible work taken off to reach `target` minutes: additions are left
    /// out, booked blocks come off the calendar. A task's blocks go together.
    static func lighten(_ plan: ChangeSet, input: PlanningInput, target: Int) -> ChangeSet {
        var result = plan
        var probe = input
        probe.blocks = WeekLoad.applying(plan, to: input.blocks)
        let booked = Set(input.blocks.map(\.id))
        var total = minutes(probe.blocks, in: input.interval)
        let order = easeable(probe)
        var gone = Set<UUID>()
        for block in order where total > target && !gone.contains(block.id) {
            let group = block.taskId == nil ? [block] : order.filter { $0.taskId == block.taskId }
            // A block this plan is moving stays the plan's to move.
            guard !group.contains(where: { b in plan.ops.contains { $0.before?.id == b.id } }) else { continue }
            for b in group {
                gone.insert(b.id)
                total -= b.minutes
                if booked.contains(b.id) {
                    let before = input.blocks.first { $0.id == b.id }
                    result.ops.append(ChangeOp(kind: .remove, before: before, after: nil, reason: b.taskId == nil ? "Lighter week" : "Back to Unsorted"))
                } else {
                    result.ops.removeAll { $0.kind == .add && $0.after?.id == b.id }
                }
            }
        }
        return result
    }

    static func applying(_ plan: ChangeSet, to blocks: [Block]) -> [Block] {
        let replaced = Set(plan.ops.compactMap { $0.before?.id })
        return blocks.filter { !replaced.contains($0.id) } + plan.ops.compactMap(\.after)
    }
}

/// "Low energy": one evening of the week kept clear.
public enum EveningOff {
    public static let title = "Evening off"
    static let start = 18, end = 22

    public static func isBooked(_ blocks: [Block], in week: DateInterval) -> Bool {
        blocks.contains { !$0.isDeleted && $0.kind == .hold && $0.title == title && week.includes($0.start) }
    }

    /// Holds the evening with the least on it, nearest the middle of the week. Work there that can wait goes back
    /// to the list; an evening with an event, or anything fixed or due soon, is passed over. nil when no evening is free.
    static func propose(_ input: PlanningInput) -> ChangeSet? {
        let cal = input.calendar, p = input.preferences
        var days = [Date](), day = cal.startOfDay(for: input.interval.start)
        while day < input.interval.end { days.append(day); day = cal.date(byAdding: .day, value: 1, to: day)! }
        let middle = days.count / 2
        let movable = Set(WeekLoad.easeable(input).map(\.id))
        let options = days.enumerated().compactMap { i, d -> (off: Int, clear: Int, distance: Int, span: DateInterval, blocks: [Block])? in
            guard let from = cal.date(bySettingHour: start, minute: 0, second: 0, of: d), let to = cal.date(bySettingHour: end, minute: 0, second: 0, of: d),
                  from > input.now, !p.isRestDay(d, calendar: cal),
                  !input.events.contains(where: { $0.occupiesTime && $0.start < to && $0.end > from }) else { return nil }
            let there = input.blocks.filter { !$0.isDeleted && $0.start < to && $0.end > from }
            guard there.allSatisfy({ movable.contains($0.id) }) else { return nil }
            let works = p.workDays.contains(cal.component(.weekday, from: d))
            return (works ? 0 : 1, there.reduce(0) { $0 + $1.minutes }, abs(i - middle), DateInterval(start: from, end: to), there)
        }
        guard let best = options.min(by: { ($0.off, $0.clear, $0.distance, $0.span.start) < ($1.off, $1.clear, $1.distance, $1.span.start) }) else { return nil }
        var hold = HoldRules.make(best.span, now: input.now)
        hold.title = title
        hold.holdNote = title
        // It's a promise to yourself, so there is nobody to chase about it.
        hold.holdRemindedAt = input.now
        var ops = best.blocks.map { ChangeOp(kind: .remove, before: $0, after: nil, reason: $0.taskId == nil ? title : "Back to Unsorted") }
        ops.append(ChangeOp(kind: .add, before: nil, after: hold, reason: "Low energy"))
        return ChangeSet(source: .rule, title: title, ops: ops, createdAt: input.now)
    }
}

extension PlannerService {
    /// A coming week: `base` (the Coach's plan) or missed and unscheduled work first, then each goal topped up to its weekly hours.
    /// `lighterThan` is the minutes of the week just gone when it was too much; the plan then stays below it.
    public func week(_ range: DateInterval, seasons: [Season], base: ChangeSet? = nil, lighterThan previous: Int? = nil) -> ChangeSet {
        var plan = base ?? self.plan(.range(range), .coming).changeSet
        var snapshot = input(range)
        let live = snapshot.blocks
        snapshot.blocks = WeekLoad.applying(plan, to: live)
        plan.ops += WeekTopUp.sessions(input: snapshot, seasons: seasons)
        if let previous {
            snapshot.blocks = live
            plan = WeekLoad.lighten(plan, input: snapshot, target: WeekLoad.target(after: previous, input: snapshot))
        }
        return plan
    }

    /// Only the cuts for a week that follows one that was too much.
    public func lighten(_ range: DateInterval, after previous: Int) -> ChangeSet {
        let snapshot = input(range)
        return WeekLoad.lighten(ChangeSet(source: .rule, title: "Lighter week", ops: [], createdAt: now), input: snapshot,
                                target: WeekLoad.target(after: previous, input: snapshot))
    }

    public func eveningOff(_ range: DateInterval) -> ChangeSet? { EveningOff.propose(input(range)) }

    /// Takes a goal's flexible blocks off a week, for a goal that was just paused.
    public func clear(goal: Goal, from range: DateInterval) -> ChangeSet {
        let snapshot = WeekLoad.linked(input(range))
        let live = Dictionary(input(range).blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ops = WeekLoad.movable(snapshot).filter { $0.goalId == goal.id }
            .map { ChangeOp(kind: .remove, before: live[$0.id], after: nil, reason: "Goal paused") }
        return ChangeSet(source: .rule, title: "Pause " + goal.title, ops: ops, createdAt: now)
    }
}
