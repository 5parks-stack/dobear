import Foundation
import DoBearCore

/// Finds times for the parts of one bigger piece of work, in order, with the planner's own rules for each part.
public enum PartPlacement {
    /// How far ahead parts are booked. The calendar is read for the same stretch.
    public static let days = 14

    /// A block for each part that fits, by task id. One part a day; two when one a day doesn't fit in time; more only
    /// when a deadline or the owner's own time range (`rush`) leaves no other way. Parts stay in order, so nothing is
    /// booked after a part that has no time.
    /// `input` holds everything already booked, and its interval is the stretch to stay inside. `startExactly` books the
    /// first part at the interval's start, a clock time the owner named, unless something is there.
    public static func book(_ parts: [TaskItem], input: PlanningInput, startExactly: Bool = false, rush: Bool = false) -> [UUID: Block] {
        guard !parts.isEmpty else { return [:] }
        var base = input
        // Only what is booked around then matters.
        base.blocks = input.blocks.filter {
            !$0.isDeleted && $0.end > input.interval.start.addingTimeInterval(-86_400) && $0.start < input.interval.end.addingTimeInterval(86_400)
        }
        let booked = Set(base.blocks.compactMap(\.taskId))
        base.tasks = input.tasks.filter { booked.contains($0.id) && $0.routine == nil && $0.habitId == nil }
        base.habits = []
        let hurry = rush || parts.contains { let due = input.deadline(for: $0); return due > input.now && due <= input.interval.end }
        var best: [UUID: Block] = [:]
        for (perDay, earliest) in [(1, false), (2, false), (2, true)] + (hurry ? [(parts.count, true)] : []) {
            let found = attempt(parts, base, perDay: perDay, earliest: earliest, startExactly: startExactly)
            if found.count > best.count { best = found }
            if best.count == parts.count { break }
        }
        return best
    }

    private static func attempt(_ parts: [TaskItem], _ base: PlanningInput, perDay: Int, earliest: Bool, startExactly: Bool) -> [UUID: Block] {
        var input = base, out: [UUID: Block] = [:], onDay: [Date: Int] = [:]
        let cal = base.calendar, prefs = base.preferences
        var cursor = max(base.interval.start, base.now)

        func keep(_ block: Block, _ part: TaskItem, day: Date) {
            out[part.id] = block
            onDay[day, default: 0] += 1
            input.blocks.append(block)
            cursor = block.end
        }

        for (i, part) in parts.enumerated() {
            let due = base.deadline(for: part)
            let limit = due > base.now ? min(due, base.interval.end) : base.interval.end
            // The order is kept here, so the part itself counts as ready and stays in one piece.
            var ready = part
            ready.dependsOn = nil
            ready.keepWhole = true
            if i == 0, startExactly {
                let slot = DateInterval(start: cursor, duration: Double(part.estimateMinutes) * 60)
                if slot.end <= limit, isClear(slot, input) {
                    keep(Block(title: part.title, taskId: part.id, goalId: part.goalId, start: slot.start, end: slot.end),
                         part, day: prefs.anchorDay(containing: slot.start, calendar: cal))
                    continue
                }
            }
            var day = prefs.anchorDay(containing: cursor, calendar: cal)
            while out[part.id] == nil {
                let hours = prefs.workDay(for: day, calendar: cal)
                guard hours.start < limit else { return out }
                let start = max(cursor, hours.start), end = min(limit, hours.end)
                if onDay[day, default: 0] < perDay, start < end {
                    input.interval = DateInterval(start: start, end: end)
                    input.tasks = base.tasks + [ready]
                    let ops = earliest ? Planner.manualDay(input, orderedIDs: [ready.id], earliest: true).ops
                        : Planner.planWeek(input: input).changeSet.ops
                    let found = ops.filter { $0.kind == .add && $0.after?.taskId == ready.id }.compactMap(\.after)
                    if found.count == 1, found[0].minutes == part.estimateMinutes, found[0].start >= start, found[0].end <= end {
                        keep(found[0], part, day: day)
                    }
                }
                day = cal.date(byAdding: .day, value: 1, to: day)!
            }
        }
        return out
    }

    private static func isClear(_ slot: DateInterval, _ input: PlanningInput) -> Bool {
        !input.blocks.contains { !$0.isDeleted && $0.start < slot.end && $0.end > slot.start }
            && !input.events.contains { $0.occupiesTime && $0.start < slot.end && $0.end > slot.start }
    }
}
