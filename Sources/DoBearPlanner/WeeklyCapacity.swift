import Foundation
import DoBearCore

/// A read-only projection of the busiest affected week above 80% occupancy.
public struct WeeklyCapacity {
    public let weekStart: Date
    public let fraction: Double
    public let bufferMinutes: Int

    public static func warning(for proposal: ChangeSet, only selection: Set<UUID>? = nil,
                               input: PlanningInput, data: AppData? = nil) -> WeeklyCapacity? {
        let ops = BlockLength.enforce(proposal, tasks: data?.tasks ?? input.tasks).ops
            .filter { selection?.contains($0.id) ?? true }
        let accepted = ChangeSetAcceptance.evaluate(ops, source: proposal.source, blocks: input.blocks,
                                                     events: input.events, data: data) { block, window, occupied in
            ProtectedWindows.allows(block, in: window, occupied: occupied, input: input)
        }.accepted
        let cal = input.calendar
        var prefs = input.preferences
        var weeks = Set<Date>()
        if let rest = proposal.restDay {
            let day = cal.startOfDay(for: rest)
            prefs.restDays = (prefs.restDays ?? []).union([day])
            weeks.insert(cal.dateInterval(of: .weekOfYear, for: day)!.start)
        }
        for block in accepted.flatMap({ [$0.before, $0.after].compactMap { $0 } }) where block.end > block.start {
            let anchor = prefs.anchorDay(containing: block.start, calendar: cal)
            var week = cal.dateInterval(of: .weekOfYear, for: anchor)!.start
            while prefs.workDay(for: week, calendar: cal).start < block.end {
                weeks.insert(week)
                week = cal.date(byAdding: .day, value: 7, to: week)!
            }
        }
        guard !weeks.isEmpty else { return nil }
        let replaced = Set(accepted.compactMap { $0.before?.id })
        let blocks = input.blocks.filter { !replaced.contains($0.id) } + accepted.compactMap(\.after)
        // Free time as the calendar counts it: no gap kept around meetings.
        let busy = (blocks.filter { !$0.isDeleted }.map { ($0.start, $0.end) }
                    + input.events.filter { $0.occupiesTime && $0.end > $0.start }.map { ($0.start, $0.end) })
            .filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }

        // Count exact elapsed time, without the planner's start-time rounding or freeze horizon.
        return weeks.sorted().compactMap { week -> WeeklyCapacity? in
            let next = cal.date(byAdding: .day, value: 7, to: week)!
            let range = DateInterval(start: prefs.workDay(for: week, calendar: cal).start,
                                     end: prefs.workDay(for: next, calendar: cal).start)
            var total = 0.0, used = 0.0
            // Yesterday's overnight shift may spill into this week.
            for offset in -1..<7 {
                let day = cal.date(byAdding: .day, value: offset, to: week)!
                guard prefs.workDays.contains(cal.component(.weekday, from: day)),
                      !prefs.isRestDay(day, calendar: cal),
                      let window = prefs.hours(on: day, calendar: cal).window(on: day, calendar: cal).intersection(with: range) else { continue }
                total += window.duration
                var cursor = window.start
                let breaks = prefs.protectedMeals(in: window, calendar: cal, events: input.events, blocks: blocks).map { ($0.1.start, $0.1.end) }
                for (start, end) in (busy + breaks).sorted(by: { $0.0 < $1.0 }) {
                    let from = max(cursor, start)
                    if from >= window.end { break }
                    let to = min(window.end, end)
                    if to > from {
                        used += to.timeIntervalSince(from)
                        cursor = to
                    }
                }
            }
            guard total > 0, used > total * 0.8 else { return nil }
            return WeeklyCapacity(weekStart: week, fraction: used / total,
                                  bufferMinutes: Int(max(0, total - used) / 60))
        }.max { $0.fraction < $1.fraction }
    }
}
