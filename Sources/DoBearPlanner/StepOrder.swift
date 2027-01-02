import Foundation
import DoBearCore

/// Keeps a goal's steps in the order they are listed when a plan books several of them: "Prepare for the first session"
/// comes before "Complete the first session", and work for a milestone is done by its date. It only moves new bookings
/// into other free time, and leaves a plan alone where nothing better fits.
public enum StepOrder {
    /// The end of the milestone's day, or never.
    static func stop(_ m: Milestone?, _ cal: Calendar) -> Date {
        guard let due = m?.dueDate else { return .distantFuture }
        return due == cal.startOfDay(for: due) ? clock(1440, day: due, calendar: cal) : due
    }

    private struct Rank: Comparable {
        let due: Date, stage: Int, index: Int
        static func < (a: Rank, b: Rank) -> Bool { (a.due, a.stage, a.index) < (b.due, b.stage, b.index) }
    }

    private struct Late: Comparable {
        let late: Int, disorder: Int
        static func < (a: Late, b: Late) -> Bool { (a.late, a.disorder) < (b.late, b.disorder) }
    }

    /// `ops` with new bookings put in step order. `input` is the calendar before the plan. `fill` lists open steps the plan
    /// may add when it books a later step of the same milestone and skips them.
    public static func arrange(_ ops: [ChangeOp], input: PlanningInput, fill: [TaskItem] = []) -> [ChangeOp] {
        let cal = input.calendar
        let byId = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let position = Dictionary(input.tasks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
        let marks = Dictionary(input.milestones.filter { !$0.isDeleted }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stages = Dictionary(input.milestones.filter { !$0.isDeleted }
            .sorted { (stop($0, cal), $0.order) < (stop($1, cal), $1.order) }.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
        let linked = Set(input.tasks.flatMap { $0.dependsOn ?? [] })
        /// A plain step under a milestone. Habits, choices, linked and split work keep their own rules.
        func isStep(_ t: TaskItem) -> Bool {
            t.goalId != nil && t.milestoneId.flatMap { stages[$0] } != nil && t.habitId == nil && t.routine == nil && t.choiceGroupId == nil
                && t.topThingDay == nil && (t.dependsOn ?? []).isEmpty && !linked.contains(t.id)
        }
        func limit(_ t: TaskItem) -> Date { min(input.deadline(for: t), stop(t.milestoneId.flatMap { marks[$0] }, cal)) }
        func rank(_ t: TaskItem) -> Rank {
            Rank(due: limit(t), stage: t.milestoneId.flatMap { stages[$0] } ?? .max, index: position[t.id] ?? .max)
        }
        let windows = input.blocks.filter { !$0.isDeleted && $0.kind == .protected }
        func overlaps(_ a: Block, _ b: Block) -> Bool { a.start < b.end && a.end > b.start }
        func movable(_ op: ChangeOp) -> TaskItem? {
            guard op.kind == .add, let b = op.after, b.kind == .task, !b.isPinned, b.splitPart != true, op.partOf == nil, op.linkedSplit == nil,
                  op.handPlaced != true, b.start >= input.now, let t = b.taskId.flatMap({ byId[$0] }), isStep(t),
                  !windows.contains(where: { overlaps($0, b) }) else { return nil }
            return t
        }
        let counts = Dictionary(grouping: ops.compactMap { $0.after?.taskId }, by: { $0 }).mapValues(\.count)
        guard ops.contains(where: { movable($0) != nil }) else { return ops }
        let spread = SpreadRule.goals(input.goals, tasks: input.tasks, habits: input.habits)
        let gone = Set(ops.compactMap { $0.before?.id })
        let standing = input.blocks.filter { !$0.isDeleted && !gone.contains($0.id) }
        var plan = ops

        /// Free time for a step with the plan in place, leaving out the bookings about to move.
        func free(_ t: TaskItem, _ plan: [ChangeOp], without: Set<UUID>) -> [DateInterval] {
            var probe = input
            probe.blocks = standing + plan.compactMap(\.after).filter { !without.contains($0.id) }
            let open = FreeTime.intervals(for: t, input: probe)
            // Work that is spread over days doesn't land on a day that already has some.
            guard let g = t.goalId, spread.contains(g), TaskRules.remainingMinutes(t) >= Defaults.minPartMinutes else { return open }
            let used = Set(probe.blocks.filter { $0.goalId == g && !$0.kind.isReservation && $0.minutes >= Defaults.minPartMinutes }.map { WorkPick.day($0.start, input) })
            return open.filter { !used.contains(WorkPick.day($0.start, input)) }
        }
        func room(_ open: [DateInterval], at start: Date, _ length: Double) -> Bool {
            open.contains { $0.start <= start && start.addingTimeInterval(length) <= $0.end }
        }
        func first(_ open: [DateInterval], from: Date, by: Date, _ length: Double) -> Date? {
            open.lazy.map { max($0.start, roundUp5(from)) == $0.start ? $0.start : roundUp5(from) }.enumerated()
                .first { i, s in s >= open[i].start && s.addingTimeInterval(length) <= min(open[i].end, by) }?.element
        }
        func placed(_ plan: [ChangeOp], _ i: Int, at start: Date, _ why: String) -> [ChangeOp] {
            var plan = plan
            guard var b = plan[i].after else { return plan }
            let length = b.duration
            b.start = start; b.end = start.addingTimeInterval(length)
            plan[i].after = b
            plan[i].reason = why
            plan[i].localCorrection = nil
            return plan
        }

        for goal in Set(ops.compactMap { movable($0)?.goalId }).sorted(by: { $0.uuidString < $1.uuidString }) {
            let steps = Dictionary(input.tasks.filter { $0.goalId == goal && isStep($0) && !$0.isDone && !$0.isDeleted }.map { ($0.id, rank($0)) },
                                   uniquingKeysWith: { a, _ in a })
            /// Where each open step of this goal sits, in time order.
            func booked(_ plan: [ChangeOp]) -> [(id: UUID, start: Date, end: Date, op: Int?)] {
                let old = standing.filter { $0.completedAt == nil && $0.start >= input.now }.compactMap { b in
                    b.taskId.flatMap { steps[$0] == nil ? nil : (id: $0, start: b.start, end: b.end, op: Int?.none) }
                }
                let new = plan.indices.compactMap { i -> (id: UUID, start: Date, end: Date, op: Int?)? in
                    guard let b = plan[i].after, let id = b.taskId, steps[id] != nil else { return nil }
                    return (id, b.start, b.end, movable(plan[i]) != nil && counts[id, default: 1] == 1 ? i : nil)
                }
                return (old + new).sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
            }
            func cost(_ plan: [ChangeOp]) -> Late {
                let all = booked(plan)
                var late = 0, disorder = 0
                for (i, a) in all.enumerated() {
                    if let r = steps[a.id], r.due > input.now, a.end > r.due { late += 1 }
                    for b in all[(i + 1)...] where a.id != b.id && steps[b.id]! < steps[a.id]! { disorder += 1 }
                }
                return Late(late: late, disorder: disorder)
            }
            func sound(_ plan: [ChangeOp], _ touched: [Int]) -> Bool {
                touched.allSatisfy { i in
                    guard let b = plan[i].after, let id = b.taskId, let t = byId[id] else { return false }
                    return b.start >= input.interval.start && b.end <= max(input.interval.end, ops.compactMap(\.after?.end).max() ?? .distantPast)
                        && room(free(t, plan, without: [b.id]), at: b.start, b.duration)
                }
            }
            /// The better plans one change away for a pair that is the wrong way round: `x` is booked before the earlier step `y`.
            func options(_ plan: [ChangeOp], x: (id: UUID, start: Date, end: Date, op: Int?), y: (id: UUID, start: Date, end: Date, op: Int?)) -> [[ChangeOp]] {
                var out = [[ChangeOp]]()
                let why = "Keeps the steps in order"
                if let i = x.op, let j = y.op {
                    let swapped = placed(placed(plan, j, at: x.start, why), i, at: y.start, why)
                    if sound(swapped, [i, j]) { out.append(swapped) }
                }
                if let j = y.op, let b = plan[j].after, let t = byId[y.id] {
                    let after = booked(plan).filter { $0.id != y.id && steps[$0.id]! < steps[y.id]! && $0.end <= x.start }.map(\.end).max() ?? input.now
                    if let s = first(free(t, plan, without: [b.id]), from: after, by: x.start, b.duration) { out.append(placed(plan, j, at: s, why)) }
                }
                if let i = x.op, let b = plan[i].after, let t = byId[x.id] {
                    let next = booked(plan).filter { steps[$0.id]! > steps[x.id]! && $0.start >= y.end }.map(\.start).min() ?? input.interval.end
                    if let s = first(free(t, plan, without: [b.id]), from: y.end, by: min(next, limit(t)), b.duration) { out.append(placed(plan, i, at: s, why)) }
                }
                return out
            }
            func settle() {
                var now = cost(plan)
                for _ in 0..<60 where now.late > 0 || now.disorder > 0 {
                    let all = booked(plan)
                    var better: [ChangeOp]?
                    // Work past its milestone's date first.
                    for a in all {
                        guard better == nil, let i = a.op, let t = byId[a.id], let r = steps[a.id], r.due > input.now, a.end > r.due, let b = plan[i].after else { continue }
                        let after = all.filter { $0.id != a.id && steps[$0.id]! < r && $0.end <= r.due }.map(\.end).max() ?? input.now
                        let open = free(t, plan, without: [b.id])
                        for from in [after, input.now] {
                            guard let s = first(open, from: from, by: r.due, b.duration) else { continue }
                            let next = placed(plan, i, at: s, "By its milestone’s date")
                            if cost(next) < now { better = next; break }
                        }
                    }
                    for (n, x) in all.enumerated() where better == nil {
                        for y in all[(n + 1)...] where better == nil && x.id != y.id && steps[y.id]! < steps[x.id]! {
                            better = options(plan, x: x, y: y).map { ($0, cost($0)) }.filter { $0.1 < now }.min { $0.1 < $1.1 }?.0
                        }
                    }
                    guard let better else { break }
                    plan = better
                    now = cost(plan)
                }
            }
            settle()
            // A later step is booked and an earlier one of the same milestone was skipped.
            let taken = Set(standing.filter { $0.completedAt == nil && !$0.kind.isReservation }.compactMap(\.taskId) + plan.compactMap { $0.after?.taskId })
            for t in fill.filter({ steps[$0.id] != nil && !taken.contains($0.id) }).sorted(by: { steps[$0.id]! < steps[$1.id]! }) {
                let mine = steps[t.id]!, all = booked(plan)
                guard let x = all.first(where: { byId[$0.id]?.milestoneId == t.milestoneId && $0.op != nil && steps[$0.id]! > mine }) else { continue }
                let length = Double(BlockLength.required(for: t)) * 60
                guard length > 0 else { continue }
                let after = all.filter { steps[$0.id]! < mine && $0.end <= x.start }.map(\.end).max() ?? input.now
                func adding(_ s: Date) -> [ChangeOp] {
                    plan + [ChangeOp(kind: .add, before: nil, after: Block(title: t.title, taskId: t.id, goalId: t.goalId, start: s, end: s.addingTimeInterval(length), now: input.now),
                                     reason: "Comes before " + (byId[x.id]?.title ?? "the next step"))]
                }
                let before = cost(plan)
                if let s = first(free(t, plan, without: []), from: after, by: min(x.start, limit(t)), length) {
                    plan = adding(s)
                } else if let i = x.op, let b = plan[i].after, let later = byId[x.id],
                          let s = first(free(t, plan, without: [b.id]), from: after, by: limit(t), length) {
                    let with = adding(s), end = s.addingTimeInterval(length)
                    if let to = first(free(later, with, without: [b.id]), from: end, by: limit(later), b.duration) {
                        let next = placed(with, i, at: to, "Keeps the steps in order")
                        if cost(next) <= before { plan = next }
                    }
                }
            }
            settle()
        }
        return plan
    }
}
