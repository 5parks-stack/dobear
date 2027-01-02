import Foundation
import DoBearCore

/// Work due soon that has no time yet. While missed work is given new time, this holds the latest time each piece could
/// still be done in, so catching up on something that can wait never costs a deadline.
struct DueWaiting {
    private struct Piece { let task: TaskItem, due: Date, parts: [Double], free: [DateInterval] }
    /// Latest deadline first.
    private let pieces: [Piece]
    private let known: Set<UUID>
    private let calendar: Calendar
    var isEmpty: Bool { pieces.isEmpty }
    /// Enough for any real fortnight; keeps a big library fast.
    private static let most = 40

    /// `except`: tasks already being given new time. `booked`: blocks the free time already leaves out.
    init(_ input: PlanningInput, except: Set<UUID>, booked: [Block]) {
        calendar = input.calendar
        known = Set(booked.map(\.id))
        let rules = input.eligibility, now = input.now
        let due = except.isEmpty ? [] : rules.onePerChoiceGroup(input.tasks.filter { t in
            guard t.dueDate != nil || t.goalId != nil, t.habitId == nil, t.routine == nil, !except.contains(t.id), rules.suggestable(t) else { return false }
            let d = input.deadline(for: t)
            return d > now && d <= input.interval.end
        })
        guard !due.isEmpty else { pieces = []; return }
        let left = WorkPick.excluded(input)
        let shared = input.preferences.savedRules == nil ? FreeTime.intervals(input: input) : nil
        pieces = due.filter { !left.contains($0.id) }.map { ($0, input.deadline(for: $0)) }
            .sorted { ($0.1, $0.0.id.uuidString) < ($1.1, $1.0.id.uuidString) }.prefix(Self.most).reversed().map { t, d in
                let minutes = max(5, TaskParts.schedulingMinutes(t))
                let count = input.preferences.workStyle == .mix && Planner.isLong(t) ? max(2, Int((Double(minutes) / Double(Defaults.longTaskMinutes)).rounded(.up))) : 1
                let free = (shared ?? FreeTime.intervals(for: t, input: input)) + ProtectedWindows.gaps(for: t, input: input)
                return Piece(task: t, due: d, parts: Array(repeating: Double(minutes) * 60 / Double(count), count: count),
                             free: free.compactMap { $0.start < d ? DateInterval(start: $0.start, end: min($0.end, d)) : nil }.sorted { $0.start < $1.start })
            }
    }

    /// The time to leave alone for work due before `date`, around everything placed since. Work that can't fit holds nothing.
    func held(before date: Date, goalsOnly: Bool, around blocks: [Block]) -> [DateInterval] {
        let taken = blocks.filter { !known.contains($0.id) && !$0.isDeleted && $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) }
        var out = [DateInterval]()
        for piece in pieces where piece.due < date && (!goalsOnly || piece.task.goalId != nil
            // Even when the rest of the week is full, a time-specific cutoff is a commitment.
            || piece.task.dueDate.map { calendar.startOfDay(for: $0) != $0 } == true) {
            var mine = [DateInterval](), days = Set<Date>()
            for need in piece.parts {
                let gaps = Self.carve(piece.free, taken + out + mine)
                guard let gap = gaps.last(where: { $0.duration >= need && !days.contains(calendar.startOfDay(for: $0.start)) }) else { mine = []; break }
                days.insert(calendar.startOfDay(for: gap.start))
                // FreeTime rounds the next opening up to five minutes. Reserve a usable start.
                let latest = gap.end.addingTimeInterval(-need).timeIntervalSinceReferenceDate
                let start = Date(timeIntervalSinceReferenceDate: (latest / 300).rounded(.down) * 300)
                mine.append(DateInterval(start: max(gap.start, start), duration: need))
            }
            out += mine
        }
        return out
    }

    /// `free` without the parts that overlap `busy`.
    static func carve(_ free: [DateInterval], _ busy: [DateInterval]) -> [DateInterval] {
        guard !busy.isEmpty else { return free }
        var out = free
        for b in busy {
            out = out.flatMap { f -> [DateInterval] in
                guard b.start < f.end, b.end > f.start else { return [f] }
                return (f.start < b.start ? [DateInterval(start: f.start, end: b.start)] : []) + (b.end < f.end ? [DateInterval(start: b.end, end: f.end)] : [])
            }
        }
        return out
    }
}
