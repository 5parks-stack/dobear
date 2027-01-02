import Foundation
import DoBearCore

/// Q5: work that doesn't fit this week stays visible in a "Not placed" list ("2 h not placed") with three ways forward,
/// each a reviewable `ChangeSet`: place it outside work hours (one evening or weekend slot, work hours never change),
/// make room (shorten, move to next week or drop a lower-priority block), or next week's first free slots (with a late
/// warning past the deadline). Nothing is ever dropped silently.
public enum NotPlaced {
    public struct Item: Identifiable, Equatable, Sendable {
        public var id: UUID { task.id }
        public let task: TaskItem
        public let minutes: Int
        public init(task: TaskItem, minutes: Int) { self.task = task; self.minutes = minutes }
    }

    /// Parked tasks still waiting for time: live, open, not waiting or locked, and with no unfinished block from `now` on.
    public static func items(parked: [UUID], tasks: [TaskItem], blocks: [Block], goals: [Goal] = [], milestones: [Milestone] = [],
                             now: Date, leavePastEventsAlone: Bool = false) -> [Item] {
        guard !parked.isEmpty else { return [] }
        let rules = TaskRules.Eligibility(tasks: tasks, blocks: blocks, goals: goals, milestones: milestones, now: now, leavePastEventsAlone: leavePastEventsAlone)
        let booked = Set(blocks.filter { !$0.isDeleted && $0.completedAt == nil && $0.end > now }.compactMap(\.taskId))
        var seen = Set<UUID>()
        return parked.compactMap { id in
            guard seen.insert(id).inserted, let t = rules.byId[id], !t.isDeleted, !t.isDone, !booked.contains(id),
                  rules.suggestable(t, allowScheduled: true) else { return nil }
            return Item(task: t, minutes: max(5, TaskParts.schedulingMinutes(t)))
        }
    }

    /// "2 h not placed", "45 min not placed".
    public static func totalText(_ items: [Item]) -> String {
        TimeFormat.duration(minutes: items.reduce(0) { $0 + $1.minutes }) + " not placed"
    }

    static func add(_ task: TaskItem, _ chunks: [DateInterval], reason: String, now: Date) -> [ChangeOp] {
        chunks.map { chunk in
            var block = Block(title: task.title, taskId: task.id, goalId: task.goalId, start: chunk.start, end: chunk.end, now: now)
            if let part = TaskParts.remaining(task) { TaskParts.link(&block, to: part, of: task) }
            return ChangeOp(kind: .add, before: nil, after: block, reason: reason)
        }
    }

    // MARK: Place outside work hours

    /// Up to `limit` whole slots this week in the evenings (after work until `Defaults.eveningEndMinute`) and on days off
    /// (during the usual work hours), earliest first. Work hours themselves never change.
    public static func outsideHours(_ task: TaskItem, input: PlanningInput, limit: Int = 3) -> [DateInterval] {
        let p = input.preferences
        var evenings = input
        evenings.preferences.hours = WorkHours(startMinute: p.hours.effectiveEndMinute % 1440, endMinute: Defaults.eveningEndMinute)
        var daysOff = input
        daysOff.preferences.workDays = Set(1...7).subtracting(p.workDays)
        var probe = task
        probe.keepWhole = true
        var slots = [DateInterval]()
        if !p.hours.isOvernight, p.hours.endMinute < Defaults.eveningEndMinute {
            slots += FindTime.candidates(for: probe, input: evenings, limit: limit * 2).compactMap { $0.chunks.count == 1 ? $0.chunks[0] : nil }
        }
        if !daysOff.preferences.workDays.isEmpty {
            slots += FindTime.candidates(for: probe, input: daysOff, limit: limit * 2).compactMap { $0.chunks.count == 1 ? $0.chunks[0] : nil }
        }
        var seen = Set<Date>()
        return Array(slots.filter { seen.insert($0.start).inserted }.sorted { $0.start < $1.start }.prefix(limit))
    }

    public static func place(_ task: TaskItem, at slot: DateInterval, reason: String = "Outside work hours", now: Date) -> ChangeSet {
        ChangeSet(source: .rule, title: "Place " + task.title, ops: add(task, [slot], reason: reason, now: now), createdAt: now)
    }

    // MARK: Next week

    /// The first free slot next week that holds the whole task. `late` is true when it ends after the deadline.
    public static func nextWeek(_ task: TaskItem, input: PlanningInput) -> (changeSet: ChangeSet, late: Bool)? {
        let need = Double(max(5, TaskParts.schedulingMinutes(task))) * 60
        guard let gap = FreeTime.intervals(for: task, input: input).first(where: { $0.duration >= need }) else { return nil }
        let slot = DateInterval(start: gap.start, duration: need)
        let due = input.deadline(for: task)
        let late = slot.end > due
        let reason = late ? "Next week, after the deadline on " + TimeFormat.weekdayDate(due.addingTimeInterval(-1))
            : "Next week"
        return (ChangeSet(source: .rule, title: "Next week: " + task.title, ops: add(task, [slot], reason: reason, now: input.now),
                          createdAt: input.now), late)
    }

    // MARK: Make room

    public enum RoomAction: String, Sendable { case shorten, nextWeek, drop
        public var label: String { self == .shorten ? "Shorten" : self == .nextWeek ? "Next week" : "Drop" }
    }

    public struct RoomOption: Identifiable, Sendable {
        public var id: String { block.id.uuidString + action.rawValue }
        public let block: Block
        public let action: RoomAction
        /// The change to the lower-priority block plus the not-placed task in the time it frees.
        public let changeSet: ChangeSet
        /// "Shorten Tidy inbox to 30 min", "Move Tidy inbox to next week", "Drop Tidy inbox".
        public let label: String
        public init(block: Block, action: RoomAction, changeSet: ChangeSet, label: String) {
            self.block = block; self.action = action; self.changeSet = changeSet; self.label = label
        }
    }

    /// Lower-priority blocks placed this week that could give way, lowest priority first: upcoming, unfinished,
    /// unpinned task blocks whose task has no deadline this week, isn't a habit or routine, isn't today's Top Thing and
    /// doesn't belong to a must goal.
    public static func roomCandidates(for task: TaskItem, input: PlanningInput, limit: Int = 3) -> [Block] {
        let byId = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let must = Set(input.goals.filter { $0.priority == .must }.map(\.id))
        let cutoff = input.cutoff
        return input.blocks.filter { b in
            guard !b.isDeleted, b.kind == .task, !b.isPinned, b.completedAt == nil, b.start >= cutoff,
                  b.start < input.interval.end, b.taskId != task.id, let id = b.taskId, let t = byId[id] else { return false }
            return t.habitId == nil && t.routine == nil && t.topThingDay == nil && !(t.goalId.map(must.contains) ?? false)
                && input.deadline(for: t) > input.interval.end
        }.sorted { a, b in
            let ga = a.goalId == nil ? 0 : 1, gb = b.goalId == nil ? 0 : 1
            return (ga, b.start, a.id.uuidString) < (gb, a.start, b.id.uuidString)
        }.prefix(limit).map { $0 }
    }

    /// For each candidate block, the actions that actually free enough time for `task` this week.
    public static func makeRoom(for task: TaskItem, input: PlanningInput, nextWeek next: PlanningInput) -> [RoomOption] {
        var options = [RoomOption]()
        let need = max(5, TaskParts.schedulingMinutes(task))
        for block in roomCandidates(for: task, input: input) {
            func option(_ action: RoomAction, change: ChangeOp, label: String) {
                var probe = input
                probe.blocks.removeAll { $0.id == block.id }
                if let after = change.after, action == .shorten { probe.blocks.append(after) }
                guard let slot = FindTime.candidates(for: task, input: probe, limit: 1).first else { return }
                let set = ChangeSet(source: .rule, title: "Make room: " + task.title,
                                    ops: [change] + add(task, slot.chunks, reason: "Room made", now: input.now), createdAt: input.now)
                options.append(RoomOption(block: block, action: action, changeSet: set, label: label))
            }
            let shorter = (block.minutes - need) / 5 * 5
            if shorter >= Defaults.minPartMinutes {
                var after = block
                after.end = block.start.addingTimeInterval(Double(shorter) * 60)
                after.updatedAt = input.now
                var op = ChangeOp(kind: .edit, before: block, after: after, reason: "Shortened to make room")
                op.resizeAllowed = true
                option(.shorten, change: op, label: "Shorten " + block.title + " to " + TimeFormat.duration(minutes: shorter))
            }
            var probe = next
            probe.blocks.removeAll { $0.id == block.id }
            if let gap = FreeTime.intervals(for: block, input: probe).first(where: { $0.duration >= block.duration }) {
                var after = block
                after.start = gap.start
                after.end = gap.start.addingTimeInterval(block.duration)
                after.updatedAt = input.now
                option(.nextWeek, change: ChangeOp(kind: .move, before: block, after: after, reason: "Moved to next week"),
                       label: "Move " + block.title + " to next week")
            }
            option(.drop, change: ChangeOp(kind: .remove, before: block, after: nil, reason: "Back to Unsorted"),
                   label: "Drop " + block.title)
        }
        return options
    }
}
