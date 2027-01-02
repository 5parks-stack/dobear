import Foundation
import DoBearCore

/// Pure rules for weighted milestones and milestone auto-complete (round 7a).
public enum MilestoneRules {
    /// Live milestones of one goal, in display order.
    public static func ordered(_ milestones: [Milestone], goal: UUID) -> [Milestone] {
        milestones.filter { !$0.isDeleted && $0.goalId == goal }
            .sorted { ($0.order, $0.createdAt) < ($1.order, $1.createdAt) }
    }

    /// Effective weight of each milestone in percent. Set weights are kept (negative → 0); unset ones share
    /// whatever remains of 100 equally (never below 0). 20, 30, nil, nil → 20, 30, 25, 25.
    public static func effectiveWeights(_ milestones: [Milestone]) -> [UUID: Double] {
        let live = milestones.filter { !$0.isDeleted }
        let set = live.compactMap(\.weight).map { max(0, $0) }.reduce(0, +)
        let unset = live.filter { $0.weight == nil }.count
        let share = unset > 0 ? max(0, 100 - set) / Double(unset) : 0
        var out = [UUID: Double]()
        for m in live { out[m.id] = m.weight.map { max(0, $0) } ?? share }
        return out
    }

    /// Sum of the set weights plus the equal shares; over 100 means the user over-allocated.
    public static func total(_ milestones: [Milestone]) -> Double {
        effectiveWeights(milestones).values.reduce(0, +)
    }

    /// Progress 0...1 = sum of the weights of done milestones. If the total exceeds 100 it is normalised to it.
    public static func progress(_ milestones: [Milestone]) -> Double {
        let live = milestones.filter { !$0.isDeleted }
        guard !live.isEmpty else { return 0 }
        let weights = effectiveWeights(live)
        let total = weights.values.reduce(0, +)
        guard total > 0 else { return Double(live.filter(\.isDone).count) / Double(live.count) }
        let done = live.filter(\.isDone).reduce(0) { $0 + (weights[$1.id] ?? 0) }
        return min(1, max(0, done / max(100, total)))
    }

    /// Expected progress on `day`, in the same weights as `progress`, so a goal that has done everything due so far is never
    /// behind: a dated milestone counts in full once its due day is over, and an undated one by the share of the goal's
    /// time gone (`elapsed`). A milestone due today is not late yet.
    public static func expected(_ milestones: [Milestone], on day: Date, elapsed: Double, calendar: Calendar) -> Double {
        let live = milestones.filter { !$0.isDeleted }
        guard !live.isEmpty else { return elapsed }
        let weights = effectiveWeights(live)
        let total = weights.values.reduce(0, +), today = calendar.startOfDay(for: day)
        func share(_ m: Milestone) -> Double { total > 0 ? (weights[m.id] ?? 0) / max(100, total) : 1 / Double(live.count) }
        return min(1, max(0, live.reduce(0) { sum, m in
            sum + share(m) * (m.dueDate.map { calendar.startOfDay(for: $0) < today ? 1 : 0 } ?? elapsed)
        }))
    }

    /// "Balance": clears every weight so all milestones share 100 equally.
    public static func balanced(_ milestones: [Milestone]) -> [Milestone] {
        milestones.map { var m = $0; m.weight = nil; return m }
    }

    /// Rounds proposed weights to whole percents summing to exactly 100 (largest remainder).
    public static func normalisedPercents(_ raw: [UUID: Double]) -> [UUID: Double] {
        let positive = raw.mapValues { max(0, $0) }
        let sum = positive.values.reduce(0, +)
        guard sum > 0 else { return raw.mapValues { _ in 100 / Double(max(1, raw.count)) } }
        let exact = positive.mapValues { $0 / sum * 100 }
        var floors = exact.mapValues { $0.rounded(.down) }
        var left = Int(100 - floors.values.reduce(0, +))
        for (id, _) in exact.sorted(by: { ($0.value - $0.value.rounded(.down), $1.key.uuidString) > ($1.value - $1.value.rounded(.down), $0.key.uuidString) }) where left > 0 {
            floors[id, default: 0] += 1; left -= 1
        }
        return floors
    }

    /// Offline weight proposal: proportional to the estimated minutes of each milestone's tasks
    /// (a milestone without tasks counts as the median). Always reviewed before it is applied.
    public static func proposeFromEstimates(_ milestones: [Milestone], tasks: [TaskItem]) -> [UUID: Double] {
        let live = milestones.filter { !$0.isDeleted }
        var minutes = [UUID: Double]()
        for m in live {
            minutes[m.id] = Double(tasks.filter { !$0.isDeleted && $0.milestoneId == m.id }.reduce(0) { $0 + TaskParts.plannedMinutes($1) })
        }
        let known = minutes.values.filter { $0 > 0 }.sorted()
        let fill = known.isEmpty ? 1 : known[known.count / 2]
        return normalisedPercents(minutes.mapValues { $0 > 0 ? $0 : fill })
    }

    public enum Change: Equatable, Sendable {
        case completed(UUID)
        case reopened(UUID)
        case goalCompleted(UUID)
        case goalReopened(UUID)
    }

    /// The live tasks that decide a milestone. Tasks linked by `milestoneId` win. A milestone with no linked tasks
    /// uses its goal's tasks that belong to no live milestone of that goal (the "Other" group on the goal page), so
    /// checking off every task of a goal whose tasks were never assigned to a milestone still completes it.
    public static func deciding(milestones: [Milestone], tasks: [TaskItem]) -> [UUID: [TaskItem]] {
        let live = milestones.filter { !$0.isDeleted }
        let liveIds = Set(live.map(\.id))
        var linked = [UUID: [TaskItem]](), unassigned = [UUID: [TaskItem]]()
        for t in tasks where !t.isDeleted && t.skippedFor == nil {
            if let m = t.milestoneId, liveIds.contains(m) { linked[m, default: []].append(t) }
            else if let g = t.goalId { unassigned[g, default: []].append(t) }
        }
        // The "Other" fallback applies only to goals that link no task to any milestone; otherwise a goal with
        // milestone-linked open work would auto-complete its empty milestones from a few unrelated done tasks.
        let goalsWithLinks = Set(live.filter { linked[$0.id] != nil }.map(\.goalId))
        var out = [UUID: [TaskItem]]()
        for m in live {
            if let l = linked[m.id], !l.isEmpty { out[m.id] = l }
            else if !goalsWithLinks.contains(m.goalId), let u = unassigned[m.goalId], !u.isEmpty { out[m.id] = u }
        }
        return out
    }

    /// Auto-complete: a milestone whose deciding tasks (see `deciding`) are all done (at least one) is marked done
    /// with `autoCompleted = true`. Partly done tasks are not done. An auto-completed milestone with an open task is
    /// reopened. Milestones the user completed by hand are never reopened, and ones the user un-did
    /// (`autoCompleted == false`) are left alone.
    /// `skipGoals`: goals whose kind doesn't use the cascade (outcome topics are rated, not ticked by tasks).
    public static func autoComplete(milestones: [Milestone], tasks: [TaskItem], now: Date = Date(),
                                    skipGoals: Set<UUID> = []) -> (milestones: [Milestone], changes: [Change]) {
        let deciding = deciding(milestones: milestones, tasks: tasks)
        var out = milestones, changes = [Change]()
        for i in out.indices where !out[i].isDeleted && !skipGoals.contains(out[i].goalId) {
            let m = out[i]
            guard let list = deciding[m.id], !list.isEmpty else { continue }
            let allDone = list.allSatisfy(\.isDone)
            if allDone && !m.isDone && m.autoCompleted != false {
                out[i].isDone = true; out[i].autoCompleted = true; out[i].updatedAt = now
                changes.append(.completed(m.id))
            } else if !allDone && m.isDone && m.autoCompleted == true {
                out[i].isDone = false; out[i].autoCompleted = nil; out[i].updatedAt = now
                changes.append(.reopened(m.id))
            }
        }
        return (out, changes)
    }

    /// Goal completion: a goal whose live milestones are all done (at least one) gets `completedAt = now` and
    /// `autoCompleted = true`. An auto-completed goal with an open milestone is reopened. Goals completed by hand
    /// are never reopened; ones the user un-did (`autoCompleted == false`) are left alone. Archived goals are skipped.
    public static func autoCompleteGoals(goals: [Goal], milestones: [Milestone], now: Date = Date()) -> (goals: [Goal], changes: [Change]) {
        var byGoal = [UUID: (total: Int, done: Int)]()
        for m in milestones where !m.isDeleted {
            byGoal[m.goalId, default: (0, 0)].total += 1
            if m.isDone { byGoal[m.goalId, default: (0, 0)].done += 1 }
        }
        var out = goals, changes = [Change]()
        // Only standard goals finish from their milestones; outcomes finish on their result, projects on wrap-up,
        // stretch and keep-up goals by hand.
        for i in out.indices where !out[i].isDeleted && !out[i].archived && out[i].goalKind.usesCascade {
            let g = out[i]
            let c = byGoal[g.id] ?? (0, 0)
            let allDone = c.total > 0 && c.done == c.total
            if allDone && !g.isCompleted && g.autoCompleted != false {
                out[i].completedAt = now; out[i].autoCompleted = true; out[i].updatedAt = now
                changes.append(.goalCompleted(g.id))
            } else if !allDone && g.isCompleted && g.autoCompleted == true {
                out[i].completedAt = nil; out[i].autoCompleted = nil; out[i].updatedAt = now
                changes.append(.goalReopened(g.id))
            }
        }
        return (out, changes)
    }

    /// Task → milestone → goal cascade, applied in place (call it inside the same `mutate` as the task change so a
    /// single undo reverses all three). Returns what changed; leaves `data` untouched when nothing did.
    @discardableResult
    public static func cascade(_ data: inout AppData, now: Date = Date()) -> [Change] {
        let skip = Set(data.goals.filter { !$0.goalKind.usesCascade }.map(\.id))
        let m = autoComplete(milestones: data.milestones, tasks: data.tasks, now: now, skipGoals: skip)
        let g = autoCompleteGoals(goals: data.goals, milestones: m.milestones, now: now)
        if !m.changes.isEmpty { data.milestones = m.milestones }
        if !g.changes.isEmpty { data.goals = g.goals }
        return m.changes + g.changes
    }
}
