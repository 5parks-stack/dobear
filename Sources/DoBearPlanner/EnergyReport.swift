import Foundation
import DoBearCore

/// Energy report: plain aggregates of the user's own tags (daily-sync tags, task-detail tags, journal check-ins).
/// Nothing is learned; every number is recomputed from stored records.
public enum EnergyReport {
    public static let minimumTagged = 5

    /// A journal energy check-in on a 1–5 scale.
    public struct CheckIn: Sendable {
        public let date: Date
        public let level: Int
        public init(date: Date, level: Int) { self.date = date; self.level = level }
    }

    public struct Sample: Sendable {
        public let date: Date?
        public let title: String?
        public let goalId: UUID?
        public let areaId: UUID?
        /// +1 energizing, 0 neutral, −1 draining (check-ins map 1…5 to −1…+1).
        public let score: Double
        public init(date: Date?, title: String?, goalId: UUID?, areaId: UUID?, score: Double) {
            self.date = date; self.title = title; self.goalId = goalId; self.areaId = areaId; self.score = score
        }
    }

    static func score(_ tag: EnergyTag) -> Double { switch tag { case .energizing: 1; case .neutral: 0; case .draining: -1 } }

    /// One sample per tagged task (latest daily-sync tag wins over the task's own tag), plus check-ins.
    /// A task's time is its first block's start, else its completion, else the sync date.
    public static func samples(tasks: [TaskItem], blocks: [Block], goals: [Goal], reflections: [Reflection],
                               checkIns: [CheckIn] = []) -> [Sample] {
        let resolver = AreaStats.Resolver(goals: goals, tasks: tasks, blocks: blocks)
        var tagged = [UUID: (EnergyTag, Date)]()
        for r in reflections.filter({ !$0.isDeleted }).sorted(by: { $0.date < $1.date }) {
            for (taskId, tag) in r.energy { tagged[taskId] = (tag, r.date) }
        }
        let firstBlock = Dictionary(grouping: blocks.filter { !$0.isDeleted && $0.taskId != nil }, by: { $0.taskId! })
            .mapValues { $0.min { $0.start < $1.start }! }
        var out = [Sample]()
        for t in tasks where !t.isDeleted {
            guard let tag = tagged[t.id]?.0 ?? t.energy else { continue }
            let date = firstBlock[t.id]?.start ?? t.completedAt ?? tagged[t.id]?.1
            out.append(Sample(date: date, title: t.title, goalId: t.goalId, areaId: resolver.area(t), score: score(tag)))
        }
        let journal = reflections.filter { !$0.isDeleted }.compactMap { r in r.energyLevel.map { CheckIn(date: r.date, level: $0) } }
        for c in checkIns + journal where (1...5).contains(c.level) {
            out.append(Sample(date: c.date, title: nil, goalId: nil, areaId: nil, score: Double(c.level - 3) / 2))
        }
        return out
    }

    public static func hasEnough(_ samples: [Sample]) -> Bool { samples.count >= minimumTagged }

    // MARK: Ranking

    public enum Dimension: Sendable { case goal, area, title, timeOfDay }

    public struct Rank: Identifiable, Sendable {
        public let key: String
        public let label: String
        public let goalId: UUID?
        public let areaId: UUID?
        public let energizing: Int
        public let neutral: Int
        public let draining: Int
        public let net: Double
        public var count: Int { energizing + neutral + draining }
        public var id: String { key }
    }

    public static func timeOfDay(_ hour: Int) -> String { hour < 12 ? "Morning" : hour < 17 ? "Afternoon" : "Evening" }

    /// Groups samples and ranks by net score (energizing first), then by count.
    public static func rank(_ samples: [Sample], by dim: Dimension, calendar: Calendar) -> [Rank] {
        var groups = [String: (label: String, goal: UUID?, area: UUID?, items: [Double])]()
        for s in samples {
            let key: String, label: String
            switch dim {
            case .goal: guard let g = s.goalId else { continue }; key = g.uuidString; label = ""
            case .area: guard let a = s.areaId else { continue }; key = a.uuidString; label = ""
            case .title:
                guard let t = s.title, !HabitStats.normalize(t).isEmpty else { continue }
                key = HabitStats.normalize(t); label = t
            case .timeOfDay:
                guard let d = s.date else { continue }
                label = timeOfDay(calendar.component(.hour, from: d)); key = label
            }
            groups[key, default: (label, s.goalId, s.areaId, [])].items.append(s.score)
        }
        return groups.map { key, g in
            Rank(key: key, label: g.label, goalId: dim == .goal ? g.goal : nil, areaId: dim == .area ? g.area : nil,
                 energizing: g.items.filter { $0 > 0 }.count, neutral: g.items.filter { $0 == 0 }.count,
                 draining: g.items.filter { $0 < 0 }.count, net: g.items.reduce(0, +))
        }
        .sorted { ($0.net, $0.count, $1.key) > ($1.net, $1.count, $0.key) }
    }

    // MARK: Heat strips

    public struct Cell: Identifiable, Sendable {
        public let index: Int
        public let average: Double
        public let count: Int
        public var id: Int { index }
    }

    /// Average score by hour of day (0…23); hours without samples are omitted.
    public static func byHour(_ samples: [Sample], calendar: Calendar) -> [Cell] {
        strip(samples, calendar: calendar) { calendar.component(.hour, from: $0) }
    }

    /// Average score by weekday, 0 = the calendar's first weekday.
    public static func byWeekday(_ samples: [Sample], calendar: Calendar) -> [Cell] {
        strip(samples, calendar: calendar) { (calendar.component(.weekday, from: $0) - calendar.firstWeekday + 7) % 7 }
    }

    private static func strip(_ samples: [Sample], calendar: Calendar, key: (Date) -> Int) -> [Cell] {
        var groups = [Int: [Double]]()
        for s in samples { if let d = s.date { groups[key(d), default: []].append(s.score) } }
        return groups.keys.sorted().map { k in Cell(index: k, average: groups[k]!.reduce(0, +) / Double(groups[k]!.count), count: groups[k]!.count) }
    }

    // MARK: Drainers you keep scheduling

    public struct Drainer: Identifiable, Sendable {
        public let title: String
        public let drained: Int
        /// Blocks with this title from four weeks back through the coming week.
        public let scheduled: Int
        public var id: String { HabitStats.normalize(title) }
    }

    /// Titles tagged draining at least twice (net < 0) that still get booked repeatedly.
    public static func drainers(_ samples: [Sample], blocks: [Block], now: Date, calendar: Calendar) -> [Drainer] {
        let from = calendar.date(byAdding: .weekOfYear, value: -4, to: now)!, to = now.addingTimeInterval(7 * 86400)
        let recent = blocks.filter { !$0.isDeleted && $0.start >= from && $0.start < to }
        return rank(samples, by: .title, calendar: calendar).filter { $0.net < 0 && $0.draining >= 2 }.compactMap { r in
            let n = recent.filter { HabitStats.normalize($0.title) == r.key }.count
            return n >= 2 ? Drainer(title: r.label, drained: r.draining, scheduled: n) : nil
        }
        .sorted { ($0.scheduled, $0.drained) > ($1.scheduled, $1.drained) }
    }

    // MARK: Suggestions

    public struct Suggestion: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let detail: String
        public let actionTitle: String
        public let changeSet: ChangeSet
    }

    /// Rule-based moves for the coming week (`input.interval`). Each suggestion is a reviewable ChangeSet.
    /// 1. Put a draining block right after an energizing block on the same day.
    /// 2. Batch open draining tasks on the weekday with the best average energy.
    public static func suggestions(_ samples: [Sample], input: PlanningInput, limit: Int = 3) -> [Suggestion] {
        guard hasEnough(samples) else { return [] }
        let cal = input.calendar
        let titles = rank(samples, by: .title, calendar: cal)
        let netByTitle = Dictionary(titles.map { ($0.key, $0.net) }, uniquingKeysWith: { a, _ in a })
        func net(_ title: String) -> Double { netByTitle[HabitStats.normalize(title)] ?? 0 }
        let upcoming = input.blocks.filter { !$0.isDeleted && $0.completedAt == nil && $0.start > input.cutoff && input.interval.includes($0.start) }
            .sorted { $0.start < $1.start }
        var out = [Suggestion]()
        var touched = Set<UUID>()

        // 1. Drainer after an energizer.
        for drain in upcoming where !drain.isPinned && !drain.kind.isReservation && net(drain.title) < 0 {
            guard out.count < limit else { break }
            let sameDay = upcoming.filter { cal.isDate($0.start, inSameDayAs: drain.start) && $0.id != drain.id && net($0.title) > 0 }
            guard let lift = sameDay.first, !(drain.start >= lift.end && drain.start <= lift.end.addingTimeInterval(3600)) else { continue }
            var probe = input
            probe.blocks = input.blocks.filter { $0.id != drain.id }
            probe.interval = DateInterval(start: lift.end, end: cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: lift.end))!)
            guard let slot = ProtectedWindows.openings(for: drain, input: probe).first(where: { $0.duration >= drain.duration && $0.start <= lift.end.addingTimeInterval(3600) }) else { continue }
            var moved = drain; moved.start = slot.start; moved.end = slot.start.addingTimeInterval(drain.duration)
            touched.insert(drain.id)
            out.append(Suggestion(id: "after-\(drain.id)", title: "Do \(drain.title) after \(lift.title)",
                                  detail: "You rated \(drain.title) draining and \(lift.title) energising. Free \(TimeFormat.dayAtTime(moved.start)).",
                                  actionTitle: "Move",
                                  changeSet: ChangeSet(source: .rule, title: "Move \(drain.title)",
                                                       ops: [.init(kind: .move, before: drain, after: moved, reason: "After \(lift.title)")])))
        }

        // 2. Batch open draining tasks on the best-energy weekday.
        let scheduledTasks = Set(input.blocks.filter { !$0.isDeleted && $0.completedAt == nil }.compactMap(\.taskId))
        let drainTasks = input.tasks.filter { !$0.isDeleted && !$0.isDone && !scheduledTasks.contains($0.id)
            && ($0.energy == .draining || net($0.title) < 0) }
        if out.count < limit, drainTasks.count >= 2 {
            let weekdayScore = Dictionary(byWeekday(samples, calendar: cal).map { ($0.index, $0.average) }, uniquingKeysWith: { a, _ in a })
            var days = [Date](), d = cal.startOfDay(for: input.interval.start)
            while d < input.interval.end {
                if input.preferences.workDays.contains(cal.component(.weekday, from: d)) && d >= cal.startOfDay(for: input.now) { days.append(d) }
                d = cal.date(byAdding: .day, value: 1, to: d)!
            }
            func wd(_ day: Date) -> Int { (cal.component(.weekday, from: day) - cal.firstWeekday + 7) % 7 }
            // Best average energy; ties go to the later day (end-of-week admin).
            let ranked = days.sorted { (weekdayScore[wd($0)] ?? 0, $0) > (weekdayScore[wd($1)] ?? 0, $1) }
            let batch = Array(drainTasks.sorted { TaskRules.remainingMinutes($0) < TaskRules.remainingMinutes($1) }.prefix(4))
            let length = Double(batch.reduce(0) { $0 + max(10, TaskRules.remainingMinutes($1)) }) * 60
            var probe = input
            probe.blocks = input.blocks
            for day in ranked {
                probe.interval = DateInterval(start: day, end: cal.date(byAdding: .day, value: 1, to: day)!)
                guard let slot = FreeTime.intervals(input: probe).first(where: { $0.duration >= length }) else { continue }
                var cursor = slot.start
                let ops: [ChangeOp] = batch.map { t in
                    let b = Block(title: t.title, taskId: t.id, goalId: t.goalId, kind: .task, start: cursor,
                                  end: cursor.addingTimeInterval(Double(max(10, TaskRules.remainingMinutes(t))) * 60))
                    cursor = b.end
                    return ChangeOp(kind: .add, before: nil, after: b, reason: "Group small tasks")
                }
                let name = TimeFormat.weekday(day, wide: true)
                let label = commonLabel(batch, goals: input.goals)
                out.append(Suggestion(id: "batch-\(day.timeIntervalSince1970)", title: "Group \(label) on \(name)",
                                      detail: "\(batch.count) tasks, \(TimeFormat.weekday(slot.start)) \(TimeFormat.range(slot.start, cursor)).",
                                      actionTitle: "Schedule",
                                      changeSet: ChangeSet(source: .rule, title: "Group \(label)", ops: ops)))
                break
            }
        }
        return Array(out.prefix(limit))
    }

    static func commonLabel(_ tasks: [TaskItem], goals: [Goal]) -> String {
        let ids = Set(tasks.map(\.goalId))
        if ids.count == 1, let id = ids.first ?? nil, let g = goals.first(where: { $0.id == id }) { return g.title }
        return "admin"
    }
}
