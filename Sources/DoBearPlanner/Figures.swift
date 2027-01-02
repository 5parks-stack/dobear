import Foundation
import DoBearCore

/// One piece of credited time: who it belongs to, when it happened and how much counts.
public struct CreditedSpan: Sendable {
    public let goalId: UUID?
    public let taskId: UUID?
    /// Set when the time comes from a finished block, or a focus session, that no live task owns.
    public let blockId: UUID?
    public let sessionId: UUID?
    public let interval: DateInterval
    public let seconds: Double

    /// The part of `seconds` that falls inside `range` (all of it without one).
    public func seconds(in range: DateInterval?) -> Double {
        guard let range else { return seconds }
        if interval.duration <= 0 { return range.includes(interval.start) ? seconds : 0 }
        return seconds * overlap(range, interval) / interval.duration
    }
}

/// The records a figure was worked out from. Equal only when they are the very same arrays, never merely alike: that takes
/// no time to check, and holding on to them means a changed copy always has another address.
struct Records: Equatable, @unchecked Sendable {
    let blocks: [Block], sessions: [FocusSession], tasks: [TaskItem]
    var asOf: Date?
    static func == (a: Records, b: Records) -> Bool {
        func same<T>(_ x: [T], _ y: [T]) -> Bool {
            x.count == y.count && (x.isEmpty || x.withUnsafeBufferPointer { p in y.withUnsafeBufferPointer { p.baseAddress == $0.baseAddress } })
        }
        return a.asOf == b.asOf && same(a.blocks, b.blocks) && same(a.sessions, b.sessions) && same(a.tasks, b.tasks)
    }
}

/// The last few answers to a costly question.
final class RecentAnswers<Key: Equatable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = [(key: Key, value: Value)]()
    private let limit: Int
    init(limit: Int = 2) { self.limit = limit }
    func value(_ key: Key, _ work: () -> Value) -> Value {
        if let known = lock.withLock({ kept.first { $0.key == key }?.value }) { return known }
        let new = work()
        lock.withLock { kept = Array(([(key, new)] + kept).prefix(limit)) }
        return new
    }
}

/// The shared definitions behind the numbers more than one screen shows. Screens call these and never add up blocks or
/// sessions themselves. The others live next to their data: `TimeCredit.focusHours` (focus time),
/// `WeeklyReview.completion` (completion), `TaskRules.isOverdue` and `WeeklyReview.summary` (overdue, rolled over),
/// `Analytics.trajectory` (goal progress and pace), `DayLoad` (free time in a day) and `Percent` (rounding).
public enum Figures {
    /// All time done, in pieces. Hours per goal, per area, per week and in total are sums over this one list, so they
    /// always add up.
    /// - A task credits its time by the time rule (`TimeCredit`): the full allocation when done, the time focused so far
    ///   while open.
    /// - A finished block without a live task counts by its length, and a focus session without one by its work time
    ///   (no pauses, no Pomodoro breaks).
    /// - Overlap counts once, whichever goals are involved: a task's own blocks and focus win, then other finished blocks,
    ///   then other focus sessions. Between two of a kind the earlier one wins, or the shorter if they start together.
    /// - Tasks made by habits count like any other task. Reservations (holds, protected windows) and deleted records don't.
    ///
    /// Every goal asks for this list with the same records after each change, so the last answers are kept.
    public static func creditedSpans(blocks: [Block], sessions: [FocusSession], tasks: [TaskItem]) -> [CreditedSpan] {
        let records = Records(blocks: blocks, sessions: sessions, tasks: tasks)
        return spanMemo.value(records) { workedOutSpans(blocks: blocks, sessions: sessions, tasks: tasks) }
    }
    private static let spanMemo = RecentAnswers<Records, [CreditedSpan]>()

    private static func workedOutSpans(blocks: [Block], sessions: [FocusSession], tasks: [TaskItem]) -> [CreditedSpan] {
        let known = Dictionary(tasks.filter { !$0.isDeleted }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = [CreditedSpan]()
        if !known.isEmpty {
            let index = TimeCredit.Index(blocks: blocks, sessions: sessions)
            for t in known.values {
                out += TimeCredit.entries(t, index: index).map {
                    CreditedSpan(goalId: $0.goalId, taskId: $0.taskId, blockId: nil, sessionId: nil, interval: $0.interval, seconds: $0.seconds)
                }
            }
        }
        let live = blocks.filter { !$0.isDeleted && $0.end > $0.start }
        let byId = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let finished = live.filter { $0.completedAt != nil && !$0.kind.isReservation }
        func span(_ b: Block) -> DateInterval { DateInterval(start: b.start, end: b.end) }

        func owned(_ s: FocusSession) -> Bool { (s.taskId ?? s.blockId.flatMap { byId[$0]?.taskId }).map { known[$0] != nil } ?? false }
        // Time a task already accounts for: its finished blocks (an either/or task skipped by its sibling credits none)
        // and its focus.
        var cover = union(finished.filter { b in b.taskId.flatMap { known[$0] }.map { $0.skippedFor == nil } ?? false }.map(span)
            + sessions.compactMap { s in
                guard owned(s), TimeCredit.workSeconds(s) > 0, let end = s.end, end > s.start else { return nil }
                return DateInterval(start: s.start, end: end)
            })
        let loose = finished.filter { b in !(b.taskId.map { known[$0] != nil } ?? false) }
            .sorted { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }
        var reached = Date.distantPast
        for b in loose {
            let from = max(b.start, reached)
            reached = max(reached, b.end)
            guard from < b.end else { continue }
            for piece in pieces(of: DateInterval(start: from, end: b.end), outside: cover) {
                out.append(.init(goalId: b.goalId, taskId: nil, blockId: b.id, sessionId: nil, interval: piece, seconds: piece.duration))
            }
        }
        cover = union(cover + loose.map(span))
        reached = .distantPast
        for s in sessions.sorted(by: { ($0.start, $0.end ?? $0.start, $0.id.uuidString) < ($1.start, $1.end ?? $1.start, $1.id.uuidString) }) {
            guard !s.isDeleted, !owned(s), let end = s.end, end > s.start else { continue }
            let block = s.blockId.flatMap { byId[$0] }
            let work = InsightStats.focusedHours(s) * 3600, wall = end.timeIntervalSince(s.start), from = max(s.start, reached)
            guard work > 0 else { continue }
            reached = max(reached, end)
            guard from < end else { continue }
            for piece in pieces(of: DateInterval(start: from, end: end), outside: cover) {
                out.append(.init(goalId: s.goalId ?? block?.goalId, taskId: nil, blockId: nil, sessionId: s.id, interval: piece,
                                 seconds: work * piece.duration / wall))
            }
        }
        return out
    }

    /// Hours booked in a period: every live block by its length inside it, done or not. Reservations (holds, protected
    /// windows) are containers for work, not work, so they are left out. `goal` nil = all blocks.
    public static func plannedHours(_ blocks: [Block], goal: UUID? = nil, in period: DateInterval) -> Double {
        blocks.reduce(0) { total, b in
            guard !b.isDeleted, !b.kind.isReservation, b.end > b.start, goal == nil || b.goalId == goal else { return total }
            return total + overlap(period, .init(start: b.start, end: b.end)) / 3600
        }
    }

    // MARK: Intervals

    /// Sorted, disjoint intervals covering the same time.
    static func union(_ intervals: [DateInterval]) -> [DateInterval] {
        var out = [DateInterval]()
        for iv in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = out.last, iv.start <= last.end { out[out.count - 1] = .init(start: last.start, end: max(last.end, iv.end)) }
            else { out.append(iv) }
        }
        return out
    }

    /// The parts of `interval` outside `cover` (sorted and disjoint, from `union`).
    static func pieces(of interval: DateInterval, outside cover: [DateInterval]) -> [DateInterval] {
        var lo = 0, hi = cover.count
        while lo < hi { let mid = (lo + hi) / 2; if cover[mid].end <= interval.start { lo = mid + 1 } else { hi = mid } }
        var out = [DateInterval](), cursor = interval.start
        while lo < cover.count, cover[lo].start < interval.end {
            if cover[lo].start > cursor { out.append(.init(start: cursor, end: cover[lo].start)) }
            cursor = max(cursor, cover[lo].end)
            lo += 1
        }
        if cursor < interval.end { out.append(.init(start: cursor, end: interval.end)) }
        return out
    }
}
