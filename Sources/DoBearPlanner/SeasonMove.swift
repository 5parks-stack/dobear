import Foundation
import DoBearCore

extension PlannerService {
    /// Run inside the same mutation as the date edit, after any explicit changes in the basket.
    /// Search backwards through the bookings for a later start so each vacated slot can be reused.
    public static func moveSeasonWork(_ edit: EditOp, in data: inout AppData, input: PlanningInput,
                                      keeping blocks: Set<UUID> = [], dates: Set<UUID> = []) -> [String] {
        guard edit.moveWork == true, let old = edit.originalStart, let limit = edit.originalEnd,
              let start = edit.seasonStart, let end = edit.seasonEnd, start < end,
              data.seasons.contains(where: { !$0.isDeleted && $0.id == edit.seasonId && $0.start == start && $0.end == end })
        else { return [] }
        let cal = input.calendar, now = input.now
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: old), to: start).day ?? 0
        guard days != 0 else { return [] }
        let goals = Set(data.goals.filter {
            !$0.isDeleted && $0.seasonId == edit.seasonId && (edit.sharedGoals?.contains($0.id) ?? true)
        }.map(\.id))
        let fixed = Set(data.milestones.filter { $0.isPinned || $0.isDeleted || !goals.contains($0.goalId) }.map(\.id))
        var left: [String] = []
        func shifted(_ date: Date?, _ title: String) -> Date? {
            guard let date, old <= date, date < limit else { return nil }
            guard let next = cal.date(byAdding: .day, value: days, to: date),
                  next >= cal.startOfDay(for: now), next < end else {
                left.append(title)
                return nil
            }
            return next
        }
        for i in data.milestones.indices {
            let m = data.milestones[i]
            guard !m.isDone, !fixed.contains(m.id), !dates.contains(m.id),
                  let next = shifted(m.dueDate, m.title) else { continue }
            data.milestones[i].dueDate = next
            data.milestones[i].updatedAt = now
        }
        var tasks = Set<UUID>()
        let byId = Dictionary(data.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in data.tasks.indices {
            let t = data.tasks[i]
            guard !t.isDeleted, !t.isDone, t.skippedFor == nil, let g = t.goalId, goals.contains(g),
                  edit.sharedTasks?.contains(t.id) ?? true else { continue }
            tasks.insert(t.id)
            guard !dates.contains(t.id), t.milestoneId.map(fixed.contains) != true,
                  let next = shifted(t.dueDate, t.title) else { continue }
            data.tasks[i].dueDate = next
            data.tasks[i].updatedAt = now
        }
        var probe = input
        probe.tasks = data.tasks
        probe.milestones = data.milestones
        let updated = Dictionary(data.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        probe.preferences = data.settings.planner
        probe.preferences.freezeHorizonMinutes = 0
        let indices = data.blocks.indices.filter { i in
            let b = data.blocks[i]
            guard !blocks.contains(b.id), !b.isDeleted, !b.isPinned, !b.kind.isReservation,
                  b.completedAt == nil, b.start >= now, b.duration > 0,
                  b.goalId.map(goals.contains) != false else { return false }
            return b.taskId.map(tasks.contains) ?? (b.goalId != nil)
        }.sorted { data.blocks[$0].start < data.blocks[$1].start }
        for i in days > 0 ? Array(indices.reversed()) : indices {
            let b = data.blocks[i]
            let target = max(start, now, cal.date(byAdding: .day, value: days, to: b.start) ?? end)
            guard target < end, b.taskId.flatMap({ byId[$0] }).map({ TaskRules.isLocked($0, byId: byId) }) != true
            else { left.append(b.title); continue }
            probe.interval = DateInterval(start: target, end: end)
            probe.blocks = data.blocks.filter { $0.id != b.id }
            // Overnight work windows can spill into a rest day.
            for day in probe.preferences.restDays ?? [] where day < end {
                if let tomorrow = cal.date(byAdding: .day, value: 1, to: day), tomorrow > target {
                    probe.blocks.append(Block(title: "", start: day, end: tomorrow))
                }
            }
            let latest = b.taskId.flatMap { updated[$0] }.map { task -> Date in
                var limit = probe.deadline(for: task)
                // Preserve an already-late booking's exact offset only, never increase its lateness.
                if let original = byId[task.id], b.end > input.deadline(for: original), original.dueDate != task.dueDate {
                    limit = max(limit, target.addingTimeInterval(b.duration))
                }
                return min(limit, probe.hardStop(for: task))
            } ?? end
            guard let gap = ProtectedWindows.openings(for: b, input: probe).first(where: {
                $0.duration >= b.duration && $0.start.addingTimeInterval(b.duration) <= latest
            }) else {
                left.append(b.title)
                continue
            }
            data.blocks[i].start = gap.start
            data.blocks[i].end = gap.start.addingTimeInterval(b.duration)
            data.blocks[i].updatedAt = now
            data.blocks[i].moveCount = (b.moveCount ?? 0) + 1
        }
        return left
    }
}
