import Foundation
import DoBearCore

/// A work day with a lot of free time while something worth doing is waiting: the counterpart of an overbooked day.
/// It exists only when `plan` really books something, so its button never does nothing. No AI.
public struct LightDay: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Minutes the goal still needs this week, after what is done and what is booked ahead.
        case goal(UUID, needs: Int)
        case due(UUID, Date)
    }
    /// Midnight of the work day.
    public let day: Date
    public let free: Int
    public let reason: Reason
    /// Blocks for today, for review. Nothing is booked until it is kept.
    public let plan: ChangeSet

    /// Less free time than this is breathing space, not a light day.
    public static let leastFree = 120
    /// A day with this share of its open hours done or booked is not light.
    static let busyShare = 0.6
    /// Work due within this many days is a reason to use the time.
    static let dueSoonDays = 3
    /// The most new goal time for one goal in one day.
    static let goalDay = 120
    /// Shortest session worth booking.
    static let shortest = 25

    /// The last weekly review said the work was too much or energy was low, so this week is meant to be easy.
    public static func isEasedWeek(_ reflections: [Reflection], now: Date) -> Bool {
        let latest = reflections.filter { !$0.isDeleted && $0.kind == .weekly && $0.createdAt <= now && $0.createdAt > now.addingTimeInterval(-8 * 86_400) }
            .max { $0.createdAt < $1.createdAt }
        guard let text = latest?.text else { return false }
        return easedAnswers.contains { text.contains("Workload · " + $0) }
    }
    /// The weekly review's workload answers that ask for less.
    public static let easedAnswers = ["Too much work", "Low energy"]
}

extension PlannerService {
    /// Today, if it is light. Quiet on days off and rest days, after an easing weekly review, and when nothing useful is waiting.
    public func lightDay(reflections: [Reflection]) -> LightDay? {
        let day = preferences.anchorDay(containing: now, calendar: calendar), today = interval(.today)
        guard preferences.isWorking(day, calendar: calendar), !LightDay.isEasedWeek(reflections, now: now) else { return nil }
        let snapshot = WeekLoad.linked(input(today))
        let load = DayLoad(day: day, now: now, preferences: preferences, blocks: snapshot.blocks, events: snapshot.events, calendar: calendar)
        let used = load.done + load.planned
        guard load.free >= LightDay.leastFree, Double(used) < Double(load.open) * LightDay.busyShare else { return nil }

        // Loose work over a week late waits until due work and goals have their time: it may no longer matter, but a light day is
        // the time for it if it does. (Plan today already leaves out anything over two weeks late.) So the day is planned without
        // it first, unless something else waits for it.
        let stale = calendar.date(byAdding: .day, value: -Planner.replanFreshDays, to: day)!
        let needed = Set(snapshot.tasks.filter { !$0.isDone && !$0.isDeleted }.flatMap { $0.dependsOn ?? [] })
        let excluded = WorkPick.excluded(snapshot)
        let old = snapshot.tasks.filter { t in t.goalId == nil && !needed.contains(t.id) && t.dueDate.map { $0 < stale } ?? false }
        let oldIDs = Set(old.map(\.id))
        // Unbooked work first, exactly as Plan today would, then time for goals that are still short.
        var changes = plan(.today, .pick, taskIDs: Set(snapshot.tasks.map(\.id)).subtracting(oldIDs)).changeSet
        changes.title = "Fill my day"
        func isToday(_ op: ChangeOp) -> Bool { op.after.map { today.includes($0.start) } ?? false }
        func placed() -> [Block] { changes.ops.filter(isToday).compactMap(\.after) }
        let cap = min(WorkPick.longestDay, Int(Double(used + load.free) * WorkPick.share))
        var room = cap - used - placed().reduce(0) { $0 + $1.minutes }
        let goals = snapshot.goals.filter { !$0.isPaused && WeekTopUp.plans($0, input: snapshot) }
            .sorted { ($0.priority == .must ? 0 : 1, $0.createdAt, $0.id.uuidString) < ($1.priority == .must ? 0 : 1, $1.createdAt, $1.id.uuidString) }
        let week = interval(.week(day))
        var needs = [UUID: Int]()
        for goal in goals {
            needs[goal.id] = goalNeeds(goal, week: week, day: day, snapshot: snapshot)
            var probe = snapshot
            probe.blocks = WeekLoad.linked(probe, applying: changes)
            guard let left = goalNeeds(goal, week: week, day: day, snapshot: probe), left >= LightDay.shortest,
                  !probe.blocks.contains(where: { WeekLoad.counts($0) && $0.goalId == goal.id && today.includes($0.start) && ($0.end > now || $0.completedAt != nil) })
            else { continue }
            var budget = FirstWeekPlanner.GoalBudget(goalId: goal.id, title: goal.title, minutes: min(left, room, LightDay.goalDay) / 5 * 5,
                                                     tasks: steps(goal, probe, excluded: excluded),
                                                     timing: WeekTopUp.timing(goal))
            if let r = goal.weekRhythm, r.sessions > 0, r.minutes > 0 {
                // A set routine gets one full session, on its own days.
                guard r.minutes <= room, r.days?.contains(calendar.component(.weekday, from: day)) ?? true else { continue }
                budget.sessions = 1
                budget.minutes = r.minutes
            }
            guard budget.minutes >= LightDay.shortest else { continue }
            let added = FirstWeekPlanner.planHours(input: probe, budgets: [budget], mealGaps: preferences.avoidsMeals).ops.filter(isToday).map { op in
                var op = op
                op.reason = WeekTopUp.label(goal)
                return op
            }
            changes.ops += added
            room -= added.reduce(0) { $0 + ($1.after?.minutes ?? 0) }
        }

        let rules = snapshot.eligibility
        for task in old.sorted(by: { ($0.dueDate!, $0.id.uuidString) > ($1.dueDate!, $1.id.uuidString) })
        where !excluded.contains(task.id) && rules.suggestable(task) && !isDoneCopy(task, snapshot.tasks) {
            let minutes = TaskParts.schedulingMinutes(task)
            var probe = snapshot
            probe.blocks = WeekLoad.linked(probe, applying: changes)
            guard minutes > 0, minutes <= room, let gap = FreeTime.intervals(for: task, input: probe).first(where: { gap in
                let start = roundUp5(gap.start)
                return today.includes(start) && start.addingTimeInterval(Double(minutes) * 60) <= gap.end
            }) else { continue }
            let start = roundUp5(gap.start)
            let block = Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(Double(minutes) * 60), now: now)
            changes.ops.append(ChangeOp(kind: .add, before: nil, after: block, reason: "Late. There’s room today"))
            room -= minutes
        }

        let new = placed()
        guard new.reduce(0, { $0 + $1.minutes }) >= LightDay.shortest else { return nil }
        let served = Set(WeekLoad.linked(snapshot, applying: ChangeSet(source: .rule, title: "", ops: changes.ops)).filter { b in new.contains { $0.id == b.id } }.compactMap(\.goalId))
        if let goal = goals.first(where: { served.contains($0.id) && (needs[$0.id] ?? 0) >= LightDay.shortest }) {
            return LightDay(day: day, free: load.free, reason: .goal(goal.id, needs: needs[goal.id]!), plan: changes)
        }
        let soon = calendar.date(byAdding: .day, value: LightDay.dueSoonDays, to: day)!
        let ids = Set(new.compactMap(\.taskId))
        guard let due = snapshot.tasks.filter({ ids.contains($0.id) }).map({ (task: $0, date: snapshot.deadline(for: $0)) })
            .filter({ $0.date < soon && ($0.task.dueDate ?? $0.date) >= day })
            .min(by: { ($0.date, $0.task.id.uuidString) < ($1.date, $1.task.id.uuidString) }) else { return nil }
        return LightDay(day: day, free: load.free, reason: .due(due.task.id, due.task.dueDate ?? due.date), plan: changes)
    }

    /// The goal's own open steps that can start now, soonest due first, so its time goes to them before a general session.
    private func steps(_ goal: Goal, _ input: PlanningInput, excluded: Set<UUID>) -> [TaskItem] {
        let rules = input.eligibility
        return input.tasks.filter { $0.goalId == goal.id && $0.habitId == nil && $0.routine == nil && rules.suggestable($0) && !TaskRules.isLocked($0, byId: rules.byId) && !isCopy($0, input, excluded) }
            .sorted { ($0.dueDate ?? .distantFuture, $0.createdAt, $0.id.uuidString) < ($1.dueDate ?? .distantFuture, $1.createdAt, $1.id.uuidString) }
    }

    /// The same title and date as a task the day already has.
    private func isCopy(_ t: TaskItem, _ input: PlanningInput, _ excluded: Set<UUID>) -> Bool {
        t.dueDate != nil && excluded.contains(t.id) && input.tasks.contains { $0.id != t.id && $0.goalId == t.goalId && $0.dueDate == t.dueDate && $0.title.caseInsensitiveCompare(t.title) == .orderedSame }
    }

    /// Someone ticked off the same errand after this copy was due.
    private func isDoneCopy(_ t: TaskItem, _ all: [TaskItem]) -> Bool {
        func name(_ t: TaskItem) -> String { t.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return all.contains { other in other.id != t.id && name(other) == name(t) && other.notes == t.notes && other.completedAt.map { $0 >= t.dueDate! } == true }
    }

    /// Minutes `goal` still needs this week: its weekly hours less the time done and the time booked ahead. nil = not planned today.
    private func goalNeeds(_ goal: Goal, week: DateInterval, day: Date, snapshot: PlanningInput) -> Int? {
        guard let window = WeekTopUp.window(goal, week: week, seasons: snapshot.seasons, input: snapshot), window.start <= max(day, now), window.end > now else { return nil }
        let done = SupportHours.hours(goal: goal.id, blocks: snapshot.blocks, sessions: snapshot.sessions, tasks: snapshot.tasks, week: week) * 60
        let ahead = snapshot.blocks.filter { WeekLoad.counts($0) && $0.goalId == goal.id && $0.completedAt == nil && $0.end > now && week.includes($0.start) }
            .reduce(0) { $0 + $1.minutes }
        let wanted = Double(goal.weeklyMinutes) * min(1, window.duration / week.duration)
        return Int(((wanted - done - Double(ahead)) / 5).rounded()) * 5
    }
}

extension WeekLoad {
    /// The blocks once `changes` are kept, each with its goal filled in.
    static func linked(_ input: PlanningInput, applying changes: ChangeSet) -> [Block] {
        var out = input
        out.blocks = applying(changes, to: input.blocks)
        return linked(out).blocks
    }
}
