import Foundation
import DoBearCore

/// Edit proposed additions and moves. The original proposal stays intact on any failed placement.
public enum ManualPlanEditor {
    public enum Problem: Error, Equatable {
        case missing, outsideHours, conflict, invalidDuration
    }

    public static func editable(_ op: ChangeOp) -> Bool {
        guard op.kind == .add || op.kind == .move, let b = op.after else { return false }
        return !b.kind.isReservation && !b.isPinned && b.completedAt == nil && op.before?.isPinned != true
    }

    public static func sorted(_ plan: ChangeSet, in input: PlanningInput) -> [Block] {
        plan.ops.filter(editable).compactMap(\.after)
            .filter { $0.start >= input.interval.start && $0.start < input.interval.end }
            .sorted { $0.start < $1.start }
    }

    public static func move(_ plan: ChangeSet, id: UUID, by direction: Int, input: PlanningInput) throws -> ChangeSet {
        let rows = sorted(plan, in: input)
        guard direction == 1 || direction == -1, let index = rows.firstIndex(where: { $0.id == id }),
              rows.indices.contains(index + direction) else { throw Problem.missing }
        let first = rows[min(index, index + direction)], second = rows[max(index, index + direction)]
        var earlier = second, later = first
        earlier.start = first.start
        earlier.end = earlier.start.addingTimeInterval(second.duration)
        // Keep the original gap when packed together. Across separate openings, keep the later slot where possible.
        let buffer = Double(max(0, input.preferences.bufferMinutes)) * 60
        let gap = second.start.timeIntervalSince(first.end)
        later.start = gap <= buffer + 299 ? earlier.end.addingTimeInterval(gap) : max(second.start, earlier.end.addingTimeInterval(buffer))
        later.end = later.start.addingTimeInterval(first.duration)
        return try replacing([earlier, later], in: plan, input: input)
    }

    public static func retime(_ plan: ChangeSet, id: UUID, start: Date, end: Date, input: PlanningInput) throws -> ChangeSet {
        guard var b = sorted(plan, in: input).first(where: { $0.id == id }) else { throw Problem.missing }
        guard end.timeIntervalSince(start) >= 300 else { throw Problem.invalidDuration }
        b.start = start
        b.end = end
        return try replacing([b], in: plan, input: input)
    }

    /// The day's proposals in the same order with at least `minutes` between them and anything already booked. Work
    /// moves later first, then earlier when the day runs out. Nil when the day has no room; the same plan when it
    /// already has the breaks.
    public static func spaced(_ plan: ChangeSet, minutes: Int = 10, input: PlanningInput) -> ChangeSet? {
        let rows = sorted(plan, in: input), pad = Double(minutes) * 60
        func padded(_ b: Block) -> Block {
            var b = b
            b.start -= pad
            b.end += pad
            return b
        }
        var fixed = input
        fixed.preferences.bufferMinutes = max(fixed.preferences.bufferMinutes, minutes)
        let moving = Set(plan.ops.compactMap { $0.before?.id } + rows.map(\.id))
        fixed.blocks = input.blocks.filter { !moving.contains($0.id) }.map { $0.kind.isReservation || $0.isDeleted ? $0 : padded($0) }

        func place(later: Bool) -> [Block]? {
            var probe = fixed, placed = [Block](), last: Block?
            for row in later ? rows : rows.reversed() {
                let task = row.taskId.flatMap { id in input.tasks.first { $0.id == id } }
                let due = task.map { deadline($0, input.calendar) } ?? .distantFuture
                let gaps = ProtectedWindows.openings(for: row, input: probe).sorted { $0.start < $1.start }
                var b = row
                if later {
                    let from = max(row.start, last.map { $0.end.addingTimeInterval(pad) } ?? row.start)
                    guard let start = gaps.lazy.map({ (max($0.start, from), $0.end) })
                        .first(where: { $0.0.addingTimeInterval(row.duration) <= $0.1 })?.0 else { return nil }
                    b.start = start
                } else {
                    let to = min(row.end, last.map { $0.start.addingTimeInterval(-pad) } ?? row.end)
                    guard let end = gaps.reversed().lazy.map({ (min($0.end, to), $0.start) })
                        .first(where: { $0.0.addingTimeInterval(-row.duration) >= $0.1 })?.0 else { return nil }
                    b.start = end.addingTimeInterval(-row.duration)
                }
                b.end = b.start.addingTimeInterval(row.duration)
                guard b.start >= input.interval.start, b.end <= input.interval.end, b.end <= max(due, row.end) else { return nil }
                placed.append(b)
                probe.blocks.append(padded(b))
                last = b
            }
            return placed
        }
        guard let placed = place(later: true) ?? place(later: false) else { return nil }
        var result = plan
        for b in placed {
            guard let i = result.ops.firstIndex(where: { $0.after?.id == b.id }), result.ops[i].after?.start != b.start else { continue }
            result.ops[i].after = b
            result.ops[i].handPlaced = true
        }
        return result
    }

    private static func replacing(_ edits: [Block], in plan: ChangeSet, input: PlanningInput) throws -> ChangeSet {
        var proposal = plan, probe = input
        let ids = Set(edits.map(\.id))
        // Original positions become available only for moves included in this preview.
        let vacated = Set(plan.ops.filter { $0.kind == .move }.compactMap { $0.before?.id })
        probe.blocks.removeAll { vacated.contains($0.id) }
        probe.blocks += plan.ops.compactMap(\.after).filter { !ids.contains($0.id) }
        for b in edits {
            guard let i = proposal.ops.firstIndex(where: { $0.after?.id == b.id && editable($0) }) else { throw Problem.missing }
            if let old = proposal.ops[i].before {
                guard let live = input.blocks.first(where: { $0.id == old.id }),
                      ChangeSetAcceptance.sameSlot(old, live) else { throw Problem.missing }
            }
            if let id = b.taskId, !input.tasks.contains(where: { $0.id == id && !$0.isDeleted && !$0.isDone }) {
                throw Problem.missing
            }
            guard b.start >= input.interval.start, b.end <= input.interval.end else { throw Problem.outsideHours }
            let gaps = ProtectedWindows.openings(for: b, input: probe)
            guard gaps.contains(where: { $0.start <= b.start && $0.end >= b.end }) else { throw Problem.conflict }
            if proposal.ops[i].after?.duration != b.duration { proposal.ops[i].resizeAllowed = true }
            proposal.ops[i].after = b
            proposal.ops[i].handPlaced = true
            probe.blocks.append(b)
        }
        return proposal
    }
}
