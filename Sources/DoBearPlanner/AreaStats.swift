import Foundation
import DoBearCore

/// "Where your time went": time by life area. Items inherit the area of their goal unless they set their own.
/// A nil area id means "Unassigned".
public enum AreaStats {
    public enum Granularity: String, CaseIterable, Sendable {
        case day, week, month
        var component: Calendar.Component { switch self { case .day: .day; case .week: .weekOfYear; case .month: .month } }
    }

    /// Resolves the life area of tasks, blocks, sessions and habits.
    public struct Resolver {
        let goalArea: [UUID: UUID]
        let tasks: [UUID: TaskItem]
        let blocks: [UUID: Block]
        public init(goals: [Goal], tasks: [TaskItem], blocks: [Block]) {
            goalArea = Dictionary(goals.compactMap { g in g.areaId.map { (g.id, $0) } }, uniquingKeysWith: { a, _ in a })
            self.tasks = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            self.blocks = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        public func area(goal: UUID?) -> UUID? { goal.flatMap { goalArea[$0] } }
        public func area(_ t: TaskItem) -> UUID? { t.areaId ?? area(goal: t.goalId) }
        public func area(_ b: Block) -> UUID? {
            let task = b.taskId.flatMap { tasks[$0] }
            return b.areaId ?? task?.areaId ?? area(goal: b.goalId ?? task?.goalId)
        }
        public func area(_ s: FocusSession) -> UUID? {
            let block = s.blockId.flatMap { blocks[$0] }
            let task = s.taskId.flatMap { tasks[$0] } ?? block?.taskId.flatMap { tasks[$0] }
            return s.areaId ?? block?.areaId ?? task?.areaId ?? area(goal: s.goalId ?? block?.goalId ?? task?.goalId)
        }
        public func area(_ h: Habit) -> UUID? { h.areaId ?? area(goal: h.goalId) }
    }

    /// A piece of done time inside a period.
    public struct Spent: Sendable {
        public let date: Date
        public let hours: Double
        public let areaId: UUID?
    }

    /// Done time by area, from the shared list of credited time (`Figures.creditedSpans`), so areas add up to the same
    /// hours as goals. Time that crosses the edge of the period counts by the share inside it.
    public static func spent(goals: [Goal], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession], in interval: DateInterval) -> [Spent] {
        spent(credited(goals: goals, tasks: tasks, blocks: blocks, sessions: sessions), in: interval)
    }

    private typealias AreaSpan = (span: CreditedSpan, areaId: UUID?)

    private static func credited(goals: [Goal], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession]) -> [AreaSpan] {
        let r = Resolver(goals: goals, tasks: tasks, blocks: blocks)
        let byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return Figures.creditedSpans(blocks: blocks, sessions: sessions, tasks: tasks).map { span in
            let area = span.taskId.flatMap { r.tasks[$0] }.map(r.area) ?? span.blockId.flatMap { r.blocks[$0] }.map(r.area)
                ?? span.sessionId.flatMap { byId[$0] }.map(r.area) ?? r.area(goal: span.goalId)
            return (span, area)
        }
    }

    private static func spent(_ credited: [AreaSpan], in interval: DateInterval) -> [Spent] {
        credited.compactMap {
            let seconds = $0.span.seconds(in: interval)
            return seconds > 0 ? Spent(date: max($0.span.interval.start, interval.start), hours: seconds / 3600, areaId: $0.areaId) : nil
        }
    }

    public struct Slice: Identifiable, Sendable {
        public let bucket: Date
        public let areaId: UUID?
        public let hours: Double
        public var id: String { "\(bucket.timeIntervalSince1970)-\(areaId?.uuidString ?? "none")" }
    }

    /// Done hours by bucket (day/week/month) and area, for the buckets with any. Time that crosses midnight is split.
    public static func buckets(goals: [Goal], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession], interval: DateInterval,
                               granularity: Granularity, calendar: Calendar) -> [Slice] {
        let all = credited(goals: goals, tasks: tasks, blocks: blocks, sessions: sessions)
        var out = [Slice](), cursor = interval.start
        while cursor < interval.end {
            let bucket = calendar.dateInterval(of: granularity.component, for: cursor)!
            var sums = [UUID?: Double]()
            for s in spent(all, in: DateInterval(start: cursor, end: min(bucket.end, interval.end))) { sums[s.areaId, default: 0] += s.hours }
            out += sums.map { Slice(bucket: bucket.start, areaId: $0.key, hours: $0.value) }
                .sorted { ($0.areaId?.uuidString ?? "~") < ($1.areaId?.uuidString ?? "~") }
            cursor = bucket.end
        }
        return out
    }

    public enum TargetStatus: Sendable { case under, on, over }

    public struct Total: Identifiable, Sendable {
        public let areaId: UUID?
        public let planned: Double
        public let actual: Double
        public var id: String { areaId?.uuidString ?? "unassigned" }
    }

    /// Planned (block) vs spent hours per area in the interval. Order follows `areas`, then Unassigned.
    public static func totals(areas: [LifeArea], goals: [Goal], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession],
                              interval: DateInterval) -> [Total] {
        let r = Resolver(goals: goals, tasks: tasks, blocks: blocks)
        var planned = [UUID?: Double](), actual = [UUID?: Double]()
        for (area, group) in Dictionary(grouping: blocks, by: { r.area($0) }) {
            let hours = Figures.plannedHours(group, in: interval)
            if hours > 0 { planned[area] = hours }
        }
        for s in spent(goals: goals, tasks: tasks, blocks: blocks, sessions: sessions, in: interval) { actual[s.areaId, default: 0] += s.hours }
        let known = Set(areas.map(\.id))
        // Ids of deleted areas fold into Unassigned.
        for (k, v) in planned where k != nil && !known.contains(k!) { planned[k] = nil; planned[nil, default: 0] += v }
        for (k, v) in actual where k != nil && !known.contains(k!) { actual[k] = nil; actual[nil, default: 0] += v }
        var out = areas.map { Total(areaId: $0.id, planned: planned[$0.id] ?? 0, actual: actual[$0.id] ?? 0) }
        if (planned[nil] ?? 0) + (actual[nil] ?? 0) > 0 { out.append(Total(areaId: nil, planned: planned[nil] ?? 0, actual: actual[nil] ?? 0)) }
        return out
    }

    /// Over compares with the full weekly target (the marker on the bar), so a good start to the week isn't "over".
    /// Under means behind the share of the target due by now (`elapsedFraction` of the week), with 10% leeway.
    public static func status(actual: Double, target: Double, elapsedFraction: Double = 1) -> TargetStatus {
        if actual > target * 1.1 + 0.25 { return .over }
        if actual < target * min(1, max(0, elapsedFraction)) * 0.9 { return .under }
        return .on
    }
}
