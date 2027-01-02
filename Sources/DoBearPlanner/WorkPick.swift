import Foundation
import DoBearCore

/// What "Plan today" and "Plan week" may book by themselves. A library of imported reminders is not a plan: these buttons
/// take work that belongs in the period and leave the rest in Tasks. Explicit choices (dragging, Book, a named task) never
/// pass through here.
public enum WorkPick {
    /// Loose work this far overdue was abandoned, not planned.
    static let staleDays = 14
    /// Loose dated work is taken this many days before its deadline.
    static let aheadDays = 7
    /// Up to this many loose undated tasks is a to-do list; more is a library.
    static let shortList = 8
    /// Planning one day, goal work due within this many days is taken even when the goal has had its hours this week.
    static let goalAheadDays = 3
    /// Tasks per goal and week when the goal has no weekly hours.
    static let perGoal = 3
    /// A planned day is never fuller than this, nor than `share` of its open work hours.
    static let longestDay = 480
    static let share = 0.8

    /// The first moment planned work for each goal may start: its season's start, or its own later one.
    static func starts(_ input: PlanningInput) -> [UUID: Date] {
        let seasons = Dictionary(input.seasons.filter { !$0.isDeleted }.map { ($0.id, $0.start) }, uniquingKeysWith: { a, _ in a })
        var starts = [UUID: Date]()
        for g in input.goals {
            if let start = [g.seasonId.flatMap { seasons[$0] }, g.startDate].compactMap({ $0 }).max() { starts[g.id] = start }
        }
        return starts
    }

    /// Open tasks the buttons leave alone in `input.interval`.
    public static func excluded(_ input: PlanningInput) -> Set<UUID> {
        let cal = input.calendar, now = input.now, range = input.interval
        let rules = input.eligibility
        let starts = starts(input)
        let ended = Set(input.seasons.filter { !$0.isDeleted && $0.end <= now }.map(\.id))
        let goals = Dictionary(input.goals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stale = cal.date(byAdding: .day, value: -staleDays, to: cal.startOfDay(for: now))!
        let ahead = cal.date(byAdding: .day, value: aheadDays, to: range.end)!
        func name(_ t: TaskItem) -> String { t.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        func same(_ t: TaskItem) -> String {
            name(t) + "|" + t.notes.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() + "|" + (t.listId?.uuidString ?? "")
        }
        func dayOf(_ t: TaskItem) -> String { same(t) + "|" + (t.dueDate.map { String($0.timeIntervalSince1970) } ?? "") }
        var bookedCopies = [UUID: Set<String>]()
        for t in input.tasks where !t.isDeleted && t.dueDate != nil && rules.isScheduled(t) {
            if let g = t.goalId { bookedCopies[g, default: []].insert(dayOf(t)) }
        }
        var out = Set<UUID>()
        var byGoal = [UUID: [(task: TaskItem, due: Date)]]()
        var dated = [(task: TaskItem, due: Date)](), undated = [TaskItem]()
        // Weekly practice stops with its goal.
        for t in input.tasks where t.routine != nil && t.habitId == nil {
            guard let goal = t.goalId.flatMap({ goals[$0] }) else { continue }
            if input.practiceEnd(goal) <= max(now, range.start) { out.insert(t.id) }
        }
        for t in input.tasks where t.routine == nil && t.habitId == nil {
            // Already booked tasks are never booked again, so they need no decision.
            guard rules.suggestable(t) else { continue }
            guard let g = t.goalId, let goal = goals[g] else {
                if let due = t.dueDate { dated.append((t, due)) } else { undated.append(t) }
                continue
            }
            let due = input.deadline(for: t)
            if let start = starts[g], start >= range.end { out.insert(t.id) }
            else if let s = goal.seasonId, ended.contains(s), due == .distantFuture || due < now { out.insert(t.id) }
            else { byGoal[g, default: []].append((t, due)) }
        }

        // Goals: everything due in the period, then the next steps in order until the goal's weekly hours are used.
        let weeks = max(1, range.duration / (7 * 86_400))
        // A day gets the whole week's allowance, so Plan today is not starved; the week's bookings count against it.
        let week = DateInterval(start: min(range.start, cal.dateInterval(of: .weekOfYear, for: range.start)?.start ?? range.start),
                                end: max(range.end, cal.dateInterval(of: .weekOfYear, for: range.start)?.end ?? range.end))
        var booked = [UUID: (minutes: Int, count: Int)]()
        for b in input.blocks where !b.isDeleted && !b.kind.isReservation && b.start >= week.start && b.start < week.end {
            guard let g = b.goalId else { continue }
            booked[g, default: (0, 0)].minutes += b.minutes
            booked[g]!.count += 1
        }
        let near = range.duration < 2 * 86_400 ? cal.date(byAdding: .day, value: goalAheadDays, to: range.end)! : range.end
        var overHours = Set<UUID>()
        let listed = Dictionary(input.tasks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
        for (g, items) in byGoal {
            var copies = bookedCopies[g] ?? []
            let hours = Int(Double(goals[g]!.weeklyMinutes) * weeks)
            var used = booked[g] ?? (0, 0)
            let ordered = items.sorted {
                if $0.due != $1.due { return $0.due < $1.due }
                if $0.task.createdAt != $1.task.createdAt { return $0.task.createdAt < $1.task.createdAt }
                if let a = listed[$0.task.id], let b = listed[$1.task.id], a != b { return a < b }
                return $0.task.id.uuidString < $1.task.id.uuidString
            }
            for (t, due) in ordered {
                // The same title and date twice under one goal is a copy. Undated steps may repeat on purpose.
                if t.dueDate != nil, !copies.insert(dayOf(t)).inserted { out.insert(t.id); continue }
                let room = hours > 0 ? used.minutes < hours : used.count < Int((Double(perGoal) * weeks).rounded(.up))
                guard due <= near || room else { out.insert(t.id); overHours.insert(t.id); continue }
                used.minutes += TaskParts.schedulingMinutes(t)
                used.count += 1
            }
        }

        // A step that waits for another brings that one along, or it could never start.
        let byId = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var queue = byGoal.values.flatMap { $0.map(\.task) }.filter { !out.contains($0.id) }
        while let t = queue.popLast() {
            for id in t.dependsOn ?? [] where overHours.remove(id) != nil {
                out.remove(id)
                if let first = byId[id] { queue.append(first) }
            }
        }

        // Loose dated work: due soon and not long abandoned. Errands may share a name ("Call" the school, "Call" a client):
        // with a date ahead each is its own, soonest first, and one due after this period waits for the one before it. A
        // reminder that repeats leaves a copy for each missed day: only the newest counts, and none when a later one is there.
        let scheduled = input.tasks.filter { $0.goalId == nil && rules.isScheduled($0) }
        var seen = Set(scheduled.map(same)), exact = Set(scheduled.filter { $0.dueDate != nil }.map(dayOf))
        var picked = byGoal.values.contains { items in items.contains { !out.contains($0.task.id) } }
        for t in dated.map(\.task).sorted(by: { ($0.dueDate!, $0.id.uuidString) < ($1.dueDate!, $1.id.uuidString) }) where input.deadline(for: t) > now {
            let first = seen.insert(same(t)).inserted
            if t.dueDate! > ahead || !exact.insert(dayOf(t)).inserted || !first && input.deadline(for: t) > range.end { out.insert(t.id) } else { picked = true }
        }
        for t in dated.map(\.task).sorted(by: { ($0.dueDate!, $0.id.uuidString) > ($1.dueDate!, $1.id.uuidString) }) where input.deadline(for: t) <= now {
            if t.dueDate! < stale || !seen.insert(same(t)).inserted { out.insert(t.id) } else { picked = true }
        }

        // Loose undated work: a short list is planned, a library only when there is nothing else, newest first.
        var loose = [TaskItem]()
        for t in undated.sorted(by: { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }) {
            if seen.insert(same(t)).inserted { loose.append(t) } else { out.insert(t.id) }
        }
        if loose.count > shortList { out.formUnion((picked ? loose[...] : loose.dropFirst(shortList)).map(\.id)) }
        return out
    }

    /// Minutes of booked work each work day may reach.
    static func limits(_ input: PlanningInput, free: [DateInterval]) -> [Date: Int] {
        var open = booked(input)
        for f in free { open[day(f.start, input), default: 0] += Int(f.duration / 60) }
        return open.mapValues { min(longestDay, Int(Double($0) * share)) }
    }
    static func booked(_ input: PlanningInput) -> [Date: Int] {
        var minutes = [Date: Int]()
        for b in input.blocks where !b.isDeleted && !b.kind.isReservation && b.end > input.interval.start && b.start < input.interval.end {
            minutes[day(b.start, input), default: 0] += b.minutes
        }
        return minutes
    }
    static func day(_ date: Date, _ input: PlanningInput) -> Date { input.preferences.anchorDay(containing: date, calendar: input.calendar) }

    /// Work left over that needs a decision now: due by the end of the period.
    static func pressing(_ ids: [UUID], _ input: PlanningInput) -> [UUID] {
        let byId = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.filter { id in byId[id].map { min(input.deadline(for: $0), input.hardStop(for: $0)) <= input.interval.end } ?? false }
    }

    /// Parked tasks worth showing as "not placed" in `input.interval`. The person's own "Not placed" answer always stays.
    public static func waiting(_ items: [NotPlaced.Item], input: PlanningInput) -> [NotPlaced.Item] {
        guard !items.isEmpty else { return [] }
        let excluded = excluded(input)
        let nextDay = input.calendar.date(byAdding: .day, value: 1, to: input.interval.end) ?? input.interval.end
        return items.filter { item in
            guard !TaskRules.hasHappened(item.task, now: input.now, calendar: input.calendar, leavePastEventsAlone: input.preferences.leavePastEventsAlone) else { return false }
            return item.task.splitChoice == .notPlaced
                || (!excluded.contains(item.id) && (input.hardStop(for: item.task) <= input.interval.end
                    || input.deadline(for: item.task) <= nextDay))
        }
    }
}
