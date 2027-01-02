import Foundation
import DoBearCore

/// Snapshot for a single reviewable plan. The interval is half-open.
public struct PlanningInput {
    public var interval: DateInterval
    public var now: Date
    public var calendar: Calendar
    public var preferences: PlannerPreferences
    public var tasks: [TaskItem]
    public var goals: [Goal]
    public var blocks: [Block]
    public var events: [ExternalEvent]
    public var sessions: [FocusSession]
    /// Optional: lets eligibility drop tasks under a tombstoned milestone.
    public var milestones: [Milestone] = []
    /// Optional (additive): habits, so habit-backed tasks land at the habit's reminder time.
    public var habits: [Habit] = []
    public var goalLag: [UUID: Double] = [:]
    /// Optional (additive): seasons, so work for a season that hasn't started waits for it.
    public var seasons: [Season] = []
    /// Set for picked plans (`WorkPick`): goals keep their start dates and days keep a sensible length.
    var paced = false
    /// The quiet background pass moves what was missed and nothing still to come: no one is there to review it.
    var missedOnly = false
    /// Tasks someone ticked for the day themselves, and whether goal work is among them.
    var byHand = false, goalPicked = false
    var previewLaterDays = false
    public init(interval: DateInterval, now: Date, calendar: Calendar = AppCalendar.current,
                preferences: PlannerPreferences = .init(), tasks: [TaskItem] = [], goals: [Goal] = [],
                blocks: [Block] = [], events: [ExternalEvent] = [], sessions: [FocusSession] = []) {
        self.interval = interval
        self.now = now
        self.calendar = calendar
        self.preferences = preferences
        self.tasks = tasks
        self.goals = goals
        self.blocks = blocks
        self.events = events
        self.sessions = sessions
    }
    fileprivate var learnedPeak: WorkHours?
    fileprivate mutating func learnPeak() {
        guard Defaults.learnFocusHours else { learnedPeak = nil; return }
        learnedPeak = FocusHours.learned(preferences: preferences, sessions: sessions, blocks: blocks,
                                         tasks: tasks, now: now, calendar: calendar)
    }
    var cutoff: Date { now.addingTimeInterval(Double(max(0, preferences.freezeHorizonMinutes)) * 60) }
    /// The shared task-eligibility rules over this snapshot.
    public var eligibility: TaskRules.Eligibility {
        .init(tasks: tasks, blocks: blocks, goals: goals, milestones: milestones, now: now, leavePastEventsAlone: preferences.leavePastEventsAlone)
    }
}

func clock(_ minute: Int, day: Date, calendar: Calendar) -> Date {
    var start = calendar.startOfDay(for: day)
    let m = max(0, minute)
    if m >= 1440 { start = calendar.date(byAdding: .day, value: m / 1440, to: start)! }
    return calendar.date(bySettingHour: (m % 1440) / 60, minute: m % 60, second: 0, of: start)!
}

func overlap(_ a: DateInterval, _ b: DateInterval) -> Double {
    max(0, min(a.end, b.end).timeIntervalSince(max(a.start, b.start)))
}

/// Planned starts land on 5-minute marks (3:20, not 3:16): free stretches start at the next multiple of five.
/// Fixed commitments keep their own times; only where new work may begin is rounded.
func roundUp5(_ d: Date) -> Date {
    let step = 300.0
    let t = d.timeIntervalSinceReferenceDate
    let r = (t / step).rounded(.up) * step
    return r - t < 0.5 ? d : Date(timeIntervalSinceReferenceDate: r)
}

/// Calendar-aware work windows after subtracting buffered commitments.
public enum FreeTime {
    /// Free time for one block: a rule the owner saved for its task or goal decides the hours.
    public static func intervals(for block: Block, input: PlanningInput) -> [DateInterval] {
        guard !block.kind.isReservation else { return intervals(input: input) }
        if let id = block.taskId, let task = input.preferences.savedRules == nil ? nil : input.tasks.first(where: { $0.id == id }) {
            return intervals(for: task, input: input)
        }
        return intervals(goalId: block.goalId, taskId: block.taskId, input: input)
    }
    /// Free time for one task, by the same rules. Habits keep their own times.
    public static func intervals(for task: TaskItem, input: PlanningInput) -> [DateInterval] {
        guard input.preferences.savedRules != nil else { return intervals(input: input) }
        guard task.habitId == nil else {
            var plain = input
            plain.preferences.savedRules = nil
            return intervals(input: plain)
        }
        let goal = task.goalId ?? task.milestoneId.flatMap { id in input.milestones.first { $0.id == id }?.goalId }
        return intervals(goalId: goal, taskId: task.id, input: input)
    }
    public static func intervals(goalId: UUID?, taskId: UUID? = nil, input: PlanningInput) -> [DateInterval] {
        guard let own = input.preferences.following(goalId: goalId, taskId: taskId) else { return intervals(input: input) }
        var ruled = input
        ruled.preferences = own
        return intervals(input: ruled)
    }

    /// Returns ascending disjoint work intervals, clipped to the requested dates and freeze horizon.
    public static func intervals(input: PlanningInput) -> [DateInterval] {
        let cal = input.calendar, p = input.preferences.following() ?? input.preferences
        let buffer = Double(max(0, p.bufferMinutes)) * 60
        let breaks = p.protectedMeals(in: input.interval, calendar: cal, events: input.events, blocks: input.blocks).map { ($0.1.start, $0.1.end) }
        let busy = (breaks + input.events.filter { $0.occupiesTime && $0.end > $0.start }.map { ($0.start.addingTimeInterval(-buffer), $0.end.addingTimeInterval(buffer)) }
                    + input.blocks.filter { !$0.isDeleted }.map { ($0.start, $0.end) })
            .filter { $0.0 < $0.1 && $0.1.addingTimeInterval(buffer) > input.interval.start
                && $0.0.addingTimeInterval(-buffer) < input.interval.end }
            .sorted { $0.0 < $1.0 }
        // An overnight window that started yesterday can still be open today.
        var day = cal.startOfDay(for: max(input.interval.start, input.cutoff))
        if p.hours.spillMinutes > 0 || p.weekdayHours != nil { day = cal.date(byAdding: .day, value: -1, to: day)! }
        var result = [DateInterval]()
        while day < input.interval.end {
            defer { day = cal.dateInterval(of: .day, for: day)!.end }
            guard p.workDays.contains(cal.component(.weekday, from: day)), !(p.restDays?.contains(day) ?? false) else { continue }
            let hours = p.hours(on: day, calendar: cal)
            var cursor = max(result.last?.end ?? input.interval.start, input.cutoff, input.interval.start, clock(hours.startMinute, day: day, calendar: cal))
            let end = min(input.interval.end, clock(hours.effectiveEndMinute, day: day, calendar: cal))
            for (start, stop) in busy where stop > cursor && cursor < end {
                let next = min(end, start)
                let from = roundUp5(cursor)
                if next > from { result.append(.init(start: from, end: next)) }
                cursor = max(cursor, stop)
            }
            let from = roundUp5(cursor)
            if from < end { result.append(.init(start: from, end: end)) }
        }
        return result
    }
}

/// One complete placement, which may span multiple working days.
public struct SlotCandidate {
    public let chunks: [DateInterval]
    public let reason: String
    fileprivate let preference: Double
}

func deadline(_ task: TaskItem, _ cal: Calendar) -> Date {
    guard let d = task.dueDate else { return .distantFuture }
    return d == cal.startOfDay(for: d) ? clock(1440, day: d, calendar: cal) : d
}

/// Soft slot scores in seconds. One unit outweighs a full block's peak overlap.
/// Deadlines are compared before this score, and plan-level feasibility is checked again.
private struct Placement {
    let task: TaskItem
    let calendar: Calendar
    let preferences: PlannerPreferences
    let nearby: [Block]
    let draining: Set<UUID>
    let energy: EnergyTag?
    /// Q11: habit, routine and weekly-session goals are spread over days whatever the work style.
    var spread = false
    /// A Plan button's plan that also holds goal work.
    var goalWork = false

    func score(_ slot: DateInterval, fit: Double, base: Double) -> Double {
        let unit = slot.duration + 1
        let gap = Double(max(0, preferences.bufferMinutes) + 5) * 60
        var score = base
        if energy == .energizing { score = -fit }
        if energy == .draining { score = fit * 2 }
        let day = preferences.anchorDay(containing: slot.start, calendar: calendar)
        for block in nearby {
            let after = slot.start >= block.end && slot.start.timeIntervalSince(block.end) <= gap
            let before = slot.end <= block.start && block.start.timeIntervalSince(slot.end) <= gap
            if let goal = task.goalId, goal == block.goalId {
                if preferences.workStyle == .mix || spread {
                    if preferences.anchorDay(containing: block.start, calendar: calendar) == day { score -= 2 * unit }
                    // Back to back is worth it only for a place in the focus hours.
                    if after || before { score -= unit / 2 }
                } else if after || before { score += (after ? 3 : 2) * unit }
            }
            if let id = block.taskId, draining.contains(id) {
                if energy == .draining && (after || before) { score -= 10 * unit }
                if energy == .energizing && after { score += 6 * unit + fit }
            }
        }
        return score
    }
}

/// Ranked alternatives; an empty result means the complete estimate cannot fit.
extension PlanningInput {
    public func timeLeft(in block: Block, task: TaskItem?) -> TimeInterval? {
        TimeCredit.remainingSeconds(block: block, task: task, index: TimeCredit.Index(blocks: blocks, sessions: sessions),
                                    blocks: blocks, milestones: milestones).map(Planner.exactRemaining)
    }
}

public enum FindTime {
    /// Returns up to limit complete placements, ordered by deadline feasibility and configured hours.
    /// Each placement is one block of the task's full remaining length (owner rule: never squeezed into a gap).
    public static func candidates(for task: TaskItem, input: PlanningInput, limit: Int = 5) -> [SlotCandidate] {
        var input = input
        input.learnPeak()
        var task = task
        if let b = input.blocks.filter({ !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation && $0.taskId == task.id && $0.end <= input.now })
            .max(by: { $0.end < $1.end }), let seconds = input.timeLeft(in: b, task: task) {
            task.estimateMinutes = Int(seconds / 60)
            task.progress = nil
        }
        let general = ranked(task, input, free: FreeTime.intervals(for: task, input: input), limit: limit, whole: true)
        // A protected window that accepts the task comes first (when it still meets the deadline).
        let inside = windowFirst(task, input, limit: limit)
        guard !inside.isEmpty else { return general }
        return Array((inside + general.filter { g in !inside.contains { $0.chunks == g.chunks } }).prefix(limit))
    }

    public enum Picked: Equatable, Sendable {
        case book(DateInterval, String), taken(String), gone, full
    }
    /// A new task on the day or at the time the person chose: exactly then, even outside work hours or on a day off.
    /// Midnight means the day, without a time.
    public static func picked(_ date: Date, for task: TaskItem, input: PlanningInput) -> Picked {
        let cal = input.calendar, length = Double(TaskParts.schedulingMinutes(task)) * 60
        if date != cal.startOfDay(for: date) {
            // The minute being picked is still "now".
            guard date > input.now.addingTimeInterval(-60) else { return .gone }
            let slot = DateInterval(start: date, duration: length)
            func hits(_ start: Date, _ end: Date) -> Bool { start < slot.end && end > slot.start }
            if let b = input.blocks.first(where: { !$0.isDeleted && $0.kind != .protected && hits($0.start, $0.end) }) { return .taken(b.title) }
            if let e = input.events.first(where: { $0.occupiesTime && hits($0.start, $0.end) }) { return .taken(e.isPrivate ? "Busy" : e.title) }
            return .book(slot, "The time you picked")
        }
        guard let day = cal.dateInterval(of: .day, for: date), day.end > input.now else { return .gone }
        var input = input
        input.interval = DateInterval(start: max(day.start, input.now), end: day.end)
        input.preferences.workDays.insert(cal.component(.weekday, from: date))
        input.preferences.restDays?.remove(day.start)
        guard let first = candidates(for: task, input: input, limit: 1).first?.chunks.first else { return .full }
        return .book(first, "The day you picked")
    }

    /// Placements inside accepting protected windows (single chunk, meets the deadline unless already overdue).
    static func windowFirst(_ task: TaskItem, _ input: PlanningInput, limit: Int, movingFrom: Date? = nil, earliest: Bool = false,
                            minutes: Int? = nil) -> [SlotCandidate] {
        let need = Double(minutes ?? (task.routine == nil ? TaskParts.schedulingMinutes(task) : task.estimateMinutes)) * 60
        guard need > 0 else { return [] }
        let free = ProtectedWindows.gaps(for: task, input: input).filter { $0.duration >= need }
        guard !free.isEmpty else { return [] }
        let due = input.deadline(for: task)
        // Overdue work doesn't wait days for a protected window when there is ordinary free time sooner.
        var latest = Date.distantFuture
        if due < input.now, let soonest = ranked(task, input, free: FreeTime.intervals(input: input).filter({ $0.duration >= need }), limit: 1,
                                                 movingFrom: movingFrom, earliest: true).first?.chunks.first {
            latest = input.calendar.dateInterval(of: .day, for: soonest.start)?.end ?? soonest.end
        }
        return ranked(task, input, free: free, limit: limit, movingFrom: movingFrom, earliest: earliest)
            .filter { $0.chunks.count == 1 && $0.chunks[0].start < latest && (due < input.now || $0.chunks[0].end <= due) }
            .map { SlotCandidate(chunks: $0.chunks, reason: "Protected time", preference: $0.preference) }
    }

    /// `whole`: only single-block placements of the full length (no chunking across gaps).
    fileprivate static func ranked(_ task: TaskItem, _ input: PlanningInput, free: [DateInterval],
                                   limit: Int, movingFrom: Date? = nil, earliest: Bool = false,
                                   whole: Bool = false, placement: Placement? = nil,
                                   maxParts: Int? = nil, perDay: Int? = nil, minimumPart: Int? = nil) -> [SlotCandidate] {
        guard !free.isEmpty else { return [] }
        let stop = input.hardStop(for: task)
        let needed = task.routine == nil ? TaskParts.schedulingMinutes(task) : task.estimateMinutes
        guard needed > 0, limit > 0 else { return [] }
        let mustStayWhole = whole || !SplitPolicy.canSplit(task: task, blocks: input.blocks, milestones: input.milestones)
        let minimum = mustStayWhole ? needed : min(needed, max(1, minimumPart ?? input.preferences.minChunkMinutes))
        let cal = input.calendar
        let peak = input.learnedPeak ?? Analytics.peakHours(preferences: input.preferences)
        let startMinute = task.routine?.preferredStartHour.map { $0 * 60 } ?? peak.startMinute
        let rawEnd = task.routine?.preferredEndHour.map { $0 * 60 } ?? peak.endMinute
        let endMinute = rawEnd <= startMinute ? rawEnd + 1440 : rawEnd
        // Preferred window anchored on the day of `date`, or on the previous day when it spills past midnight.
        func preferred(_ date: Date) -> DateInterval {
            var a = clock(startMinute, day: date, calendar: cal), b = clock(endMinute, day: date, calendar: cal)
            if endMinute > 1440, date < clock(endMinute - 1440, day: date, calendar: cal) {
                let prev = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: date))!
                a = clock(startMinute, day: prev, calendar: cal); b = clock(endMinute, day: prev, calendar: cal)
            }
            return .init(start: a, end: max(a, b))
        }
        // A small errand leaves the focus hours to goal work.
        let errand = (placement?.goalWork == true || input.goalPicked) && task.goalId == nil && task.topThingDay == nil && task.energy != .draining && task.estimateMinutes < 45
        let light = task.routine == nil && (errand || task.tags.contains { $0.lowercased() == "light" })
        let due = input.deadline(for: task)
        let must = input.goals.contains { $0.id == task.goalId && $0.priority == .must }
        var plans = [SlotCandidate]()
        for (index, window) in free.enumerated() {
            let pref = preferred(window.start)
            let begin = pref.start, end = pref.end
            var starts = Set([window.start, begin, end, window.end.addingTimeInterval(Double(-needed) * 60)])
            if placement?.energy == .draining {
                // Leave room between demanding tasks without losing the end of the focus window.
                starts.insert(roundUp5(end.addingTimeInterval(Double(-needed) * 60)))
            }
            for first in starts.sorted() where first >= window.start && first < window.end {
                var left = needed, chunks = [DateInterval](), fit = 0.0
                var partsOnDay = [Date: Int]()
                for j in index..<free.count {
                    let start = j == index ? first : free[j].start
                    var take = min(left, Int(free[j].end.timeIntervalSince(start) / 60))
                    if take < left { take = min(take, left - minimum) }
                    guard take >= minimum else { if j == index { break }; continue }
                    // Q9 caps: at most `perDay` parts on a day; the last allowed part must hold everything left.
                    let partDay = cal.startOfDay(for: start)
                    if let perDay, partsOnDay[partDay, default: 0] >= perDay { if j == index { break }; continue }
                    if let maxParts, chunks.count == maxParts - 1, take < left { if j == index { break }; continue }
                    partsOnDay[partDay, default: 0] += 1
                    let chunk = DateInterval(start: start, duration: Double(take) * 60)
                    chunks.append(chunk)
                    let pw = preferred(start)
                    if pw.duration > 0 { fit += overlap(chunk, pw) }
                    left -= take
                    if left == 0 { break }
                }
                guard left == 0, let finish = chunks.last?.end, finish <= stop, (movingFrom == nil && task.routine == nil) || chunks.count == 1, !plans.contains(where: { $0.chunks == chunks }) else { continue }
                let reason: String
                if chunks.last!.end > due { reason = "First free time after the deadline" }
                else if let date = task.dueDate {
                    reason = "Due " + cal.weekdaySymbols[cal.component(.weekday, from: date) - 1]
                } else if light && fit == 0 { reason = "Outside your focus hours" }
                else if fit > 0 && !light { reason = "In your focus hours" }
                else { reason = must ? "For a must-do goal" : "In your work hours" }
                let base = light ? -fit : fit
                let score = placement?.score(chunks[0], fit: fit, base: base) ?? base
                plans.append(.init(chunks: chunks, reason: reason, preference: score))
            }
        }
        return Array(plans.sorted {
            let a = $0.chunks.last!.end, b = $1.chunks.last!.end
            if (a > due) != (b > due) { return a <= due }
            if let origin = movingFrom {
                let da = abs($0.chunks[0].start.timeIntervalSince(origin)), db = abs($1.chunks[0].start.timeIntervalSince(origin))
                if da != db { return da < db }
            }
            if earliest && a != b { return a < b }
            if $0.preference != $1.preference { return $0.preference > $1.preference }
            if $0.chunks.count != $1.chunks.count { return $0.chunks.count < $1.chunks.count }
            return $0.chunks[0].start < $1.chunks[0].start
        }.prefix(limit))
    }
}

extension FindTime {
    /// The next free time for a suggested block whose own time was taken, still ending by the task's due time
    /// (any time once that has passed) and after the steps it waits for; nil when nothing is left.
    public static func next(for block: Block, input: PlanningInput) -> DateInterval? {
        var probe = input
        probe.blocks.removeAll { $0.id == block.id }
        let task = block.taskId.flatMap { id in input.tasks.first { $0.id == id } }
        let due = task.map { deadline($0, input.calendar) } ?? .distantFuture
        let byId = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let steps = Set(task.map { TaskRules.blockers($0, byId: byId).map(\.id) } ?? [])
        let ready = input.blocks.filter { b in !b.isDeleted && b.completedAt == nil && b.taskId.map(steps.contains) == true }.map(\.end).max() ?? .distantPast
        guard let start = FreeTime.intervals(for: block, input: probe).lazy.compactMap({ gap -> Date? in
            let start = max(gap.start, ready)
            return gap.end.timeIntervalSince(start) >= block.duration ? start : nil
        }).first else { return nil }
        let found = DateInterval(start: start, duration: block.duration)
        if let task, found.end > input.hardStop(for: task) { return nil }
        return found.end <= due || due <= input.now ? found : nil
    }
}

/// A reviewable proposal and the IDs of tasks (or unlinked blocks) lacking space.
public struct PlanResult {
    public let changeSet: ChangeSet
    public let infeasible: [UUID]
}

// Stable names for preview selections and repeated computations on the same snapshot.
private func identifier(_ key: String) -> UUID {
    func hash(_ seed: UInt64) -> UInt64 { key.utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 1099511628211 } }
    let hex = String(format: "%016llx%016llx", hash(14695981039346656037), hash(7809847782465536322))
    let bytes = Array(hex)
    return UUID(uuidString: [0..<8,8..<12,12..<16,16..<20,20..<32].map { String(bytes[$0]) }.joined(separator: "-"))!
}

/// Stateless rule-based proposals. Apply the accepted operations before replanning.
public enum Planner {
    public static let replanSpillDays = 14
    /// How far back Replan looks for missed blocks. Older unticked blocks are abandoned history: they stay where they
    /// are instead of flooding the review (and the next two weeks) with months-old work.
    public static let replanLookBackDays = 30
    /// Work missed longer ago than this, with no date still ahead, goes back to the list instead of filling the days to come.
    public static let replanFreshDays = 7
    /// Work from earlier days that isn't due soon fills a day only this far (minutes), so catching up leaves room for the day itself.
    static let replanCatchUpDay = 360

    /// Only explicit picks, one occurrence each. Never tidy unrelated calendar blocks.
    /// The hours each task suits best are used while everything still fits; when that would leave a task out, the day
    /// is packed from the start instead.
    public static func manualDay(_ input: PlanningInput, orderedIDs: [UUID], earliest: Bool = false) -> ChangeSet {
        let plan = placeDay(input, orderedIDs: orderedIDs, earliest: earliest)
        func placed(_ c: ChangeSet) -> Int { Set(c.ops.compactMap { $0.after?.taskId }).count }
        guard !earliest, placed(plan) < Set(orderedIDs).count else { return plan }
        let packed = placeDay(input, orderedIDs: orderedIDs, earliest: true)
        return placed(packed) > placed(plan) ? packed : plan
    }
    private static func placeDay(_ input: PlanningInput, orderedIDs: [UUID], earliest: Bool) -> ChangeSet {
        let order = Dictionary(orderedIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let excluded = Set(input.tasks.map(\.id)).subtracting(order.keys)
        var input = input
        input.byHand = !earliest
        input.goalPicked = !earliest && input.tasks.contains { order[$0.id] != nil && $0.goalId != nil }
        let result = proposal(input, mode: .week, earliest: earliest, excludingTasks: excluded, manualOrder: order)
        var changes = result.changeSet
        changes.title = "Plan today"
        changes.ops.removeAll { $0.kind != .add }
        return BlockLength.enforce(changes, tasks: input.tasks)
    }

    /// Schedules unscheduled tasks and remaining routine occurrences in the supplied week.
    public static func planWeek(input: PlanningInput) -> PlanResult { run(input, mode: .week) }
    /// The same, for work `WorkPick` chooses: what the Plan buttons use.
    public static func planPicked(input: PlanningInput) -> PlanResult {
        var input = input
        input.paced = true
        return run(input, mode: .week, excludingTasks: WorkPick.excluded(input).union(gone(input)))
    }
    /// Habit tasks whose day is over before the period starts: tonight's habit is not next week's work.
    private static func gone(_ input: PlanningInput) -> Set<UUID> {
        let habits = HabitPlacement(input, blocks: [])
        return Set(input.tasks.filter { $0.habitId != nil && habits.isStale($0.id, now: max(input.now, input.interval.start)) }.map(\.id))
    }
    /// A coming week from the weekly review: like `planPicked`, and tasks missed in the last days get a new time in that
    /// week. Their old bookings move, so nothing is booked twice. What finds no room stays where it was missed.
    public static func planComing(input: PlanningInput) -> PlanResult {
        let cal = input.calendar, byId = input.eligibility.byId
        let since = cal.date(byAdding: .day, value: -replanFreshDays, to: cal.startOfDay(for: min(input.now, input.interval.start)))!
        let ahead = Set(input.blocks.filter { !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation && $0.end > input.now }.compactMap(\.taskId))
        // A task missed in the last days brings every booking it missed, however old, or that one would still count as its time.
        let past = MissedWork.blocks(input: input, since: .distantPast)
        let recent = Set(past.filter { $0.start >= since }.compactMap(\.taskId))
        let missed = Dictionary(grouping: past.filter { b in
            guard let t = b.taskId.flatMap({ byId[$0] }), t.habitId == nil, t.routine == nil, recent.contains(t.id), !ahead.contains(t.id) else { return false }
            return !TaskRules.hasHappened(t, now: input.now, calendar: cal, leavePastEventsAlone: input.preferences.leavePastEventsAlone)
        }, by: { $0.taskId! })
        guard !missed.isEmpty else { return planPicked(input: input) }
        var snapshot = input
        snapshot.paced = true
        let old = Set(missed.values.joined().map(\.id))
        snapshot.blocks.removeAll { old.contains($0.id) }
        for i in snapshot.tasks.indices {
            // Its booked length less the focus time already spent on it, as in Replan.
            guard let blocks = missed[snapshot.tasks[i].id], blocks.count == 1, blocks[0].splitPart != true, blocks[0].subtaskId == nil else { continue }
            let left = input.timeLeft(in: blocks[0], task: snapshot.tasks[i]) ?? blocks[0].duration
            snapshot.tasks[i].estimateMinutes = max(1, Int(left / 60))
            snapshot.tasks[i].progress = nil
        }
        let skipped = WorkPick.excluded(snapshot).union(gone(snapshot)).subtracting(missed.keys)
        let planned = run(snapshot, mode: .week, excludingTasks: skipped)
        var changes = planned.changeSet
        // Keep review removals in first-missed order, independent of dictionary hashing.
        var seen = Set<UUID>()
        for block in past {
            guard let id = block.taskId, let blocks = missed[id], seen.insert(id).inserted else { continue }
            let new = changes.ops.indices.filter { changes.ops[$0].kind == .add && changes.ops[$0].after?.taskId == id }
            guard !new.isEmpty else { continue }
            for (i, before) in zip(new, blocks.suffix(new.count)) {
                guard let slot = changes.ops[i].after else { continue }
                var after = before
                after.title = slot.title; after.start = slot.start; after.end = slot.end
                after.subtaskId = slot.subtaskId; after.splitPart = slot.splitPart; after.updatedAt = input.now
                var op = ChangeOp(id: identifier("move \(before.id) \(slot.start)"), kind: .move, before: before, after: after,
                                  reason: "Missed " + TimeFormat.weekdayDate(before.start))
                op.partOf = changes.ops[i].partOf
                if after.duration != before.duration || changes.ops[i].resizeAllowed == true { op.resizeAllowed = true }
                changes.ops[i] = op
            }
            changes.ops += blocks.dropLast(new.count).map {
                ChangeOp(id: identifier("missed \($0.id)"), kind: .remove, before: $0, after: nil, reason: "Missed " + TimeFormat.weekdayDate($0.start))
            }
        }
        return PlanResult(changeSet: changes, infeasible: planned.infeasible)
    }
    /// Fills the supplied work day using the existing packing rules without moving booked work.
    public static func planDay(input: PlanningInput) -> PlanResult {
        let result = planWeek(input: input)
        var changes = result.changeSet
        changes.title = "Plan today"
        return PlanResult(changeSet: changes, infeasible: result.infeasible)
    }

    /// Moves missed blocks (start passed, not ticked off, no session running on it now) whose task is not done, plus today's
    /// upcoming blocks that no longer fit, into the earliest free gap from now on that holds the whole block.
    /// Missed blocks from previous days come first (oldest first), then today's.
    /// Missed work moves whole unless a focus session left a smaller remaining allocation. `spillDays` caps how many days past the interval
    /// the search may go (tomorrow, then the following days). A past task block with no room in that horizon
    /// is removed ("Back to Unsorted"), so its task is unscheduled again; the task itself is never touched.
    public static func replanDay(input: PlanningInput, spillDays: Int = replanSpillDays, includePastDays: Bool = true) -> PlanResult {
        earliestReplan(input, spillDays: spillDays, includePastDays: includePastDays)
    }
    /// "Plan week": past and today's missed blocks first (earliestReplan, as `replanDay`), then the week is
    /// planned around their new slots; `picked` limits that to the work `WorkPick` chooses. One change set; planWeek alone never moves a missed block.
    public static func replanWeek(day: PlanningInput, week: PlanningInput, spillDays: Int = replanSpillDays, includePastDays: Bool = true,
                                  picked: Bool = false, todayOnly: Bool = false) -> PlanResult {
        var moved = replanDay(input: day, spillDays: spillDays, includePastDays: includePastDays)
        if todayOnly {
            // "Plan today" brings missed work into today and leaves the rest of it for Replan.
            var changes = moved.changeSet
            changes.ops.removeAll { op in
                guard let old = op.before, old.start < day.now else { return false }
                return op.after.map { !week.interval.contains($0.start) } ?? true
            }
            moved = .init(changeSet: changes, infeasible: moved.infeasible)
        }
        var snapshot = week
        // The replan snapshot already contains calendar events through the spill horizon.
        if todayOnly {
            snapshot.events = day.events
            snapshot.previewLaterDays = true
        }
        for op in moved.changeSet.ops {
            if let before = op.before { snapshot.blocks.removeAll { $0.id == before.id } }
            if let after = op.after { snapshot.blocks.removeAll { $0.id == after.id }; snapshot.blocks.append(after) }
        }
        // The Plan buttons may give goal work that was missed long ago new time, at the goal's own pace. Loose work stays on the list.
        let goalTasks = Set(week.tasks.filter { $0.goalId != nil }.map(\.id))
        let returnedToInbox = Set(moved.changeSet.ops.filter { $0.kind == .remove }.compactMap { $0.before?.taskId }.filter { !picked || !goalTasks.contains($0) })
        snapshot.paced = picked
        let planned = run(snapshot, mode: .week, excludingTasks: picked ? returnedToInbox.union(WorkPick.excluded(snapshot)) : returnedToInbox)
        // What found no time is named whichever half of the plan it belongs to.
        if moved.changeSet.isEmpty || planned.changeSet.isEmpty {
            return .init(changeSet: moved.changeSet.isEmpty ? planned.changeSet : moved.changeSet, infeasible: moved.infeasible + planned.infeasible)
        }
        // Taken off and booked again is one move.
        var ops = moved.changeSet.ops
        for op in planned.changeSet.ops {
            guard op.kind == .add, let new = op.after, let id = new.taskId, planned.changeSet.ops.filter({ $0.after?.taskId == id }).count == 1,
                  let i = ops.firstIndex(where: { $0.kind == .remove && $0.before?.taskId == id }), let old = ops[i].before, old.minutes == new.minutes
            else { ops.append(op); continue }
            var to = old
            to.start = new.start; to.end = new.end; to.updatedAt = day.now
            ops[i] = .init(id: identifier("move \(old.id) \(new.start)"), kind: .move, before: old, after: to, reason: "Missed " + TimeFormat.weekdayDate(old.start))
        }
        return .init(changeSet: .init(id: identifier("Replan" + ops.map { $0.id.uuidString }.joined()), source: .rule,
                                      title: "Replan", ops: ops, createdAt: day.now),
                     infeasible: moved.infeasible + planned.infeasible)
    }
    /// Moves eligible unfinished blocks from today into workdays after today.
    public static func rollover(input: PlanningInput) -> PlanResult { run(input, mode: .rollover) }
    private enum Mode { case week, day, rollover }
    /// Long work follows the work style (Mixed: over several days, Finish one thing first: in one go) as long as everything
    /// else still fits; when it doesn't, the other way is used if it leaves less out or late.
    private static func run(_ input: PlanningInput, mode: Mode, excludingTasks: Set<UUID> = []) -> PlanResult {
        let result = packed(input, mode: mode, excludingTasks: excludingTasks)
        guard mode == .week else { return result }
        var changes = result.changeSet
        changes.ops = StepOrder.arrange(changes.ops, input: input)
        return PlanResult(changeSet: changes, infeasible: result.infeasible)
    }
    private static func packed(_ input: PlanningInput, mode: Mode, excludingTasks: Set<UUID>) -> PlanResult {
        let style = input.preferences.workStyle == .mix
        let first = run(input, mode: mode, excludingTasks: excludingTasks, spreadLong: style)
        guard mode == .week, input.tasks.contains(where: { !excludingTasks.contains($0.id) && isLong($0) }) else { return first }
        let byId = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        /// Work left out or late: what is due in this period counts before the rest.
        func trouble(_ r: PlanResult) -> [Int] {
            let late = Set(r.changeSet.ops.compactMap { op -> UUID? in
                guard let b = op.after, let t = b.taskId.flatMap({ byId[$0] }) else { return nil }
                let due = input.deadline(for: t)
                return due > input.now && b.end > due ? t.id : nil
            })
            let out = late.union(r.infeasible)
            return [out.filter { byId[$0].map { input.deadline(for: $0) <= input.interval.end } ?? false }.count, out.count]
        }
        let cost = trouble(first)
        guard cost[1] > 0 else { return first }
        let other = run(input, mode: mode, excludingTasks: excludingTasks, spreadLong: !style)
        return trouble(other).lexicographicallyPrecedes(cost) ? other : first
    }
    /// Longer than one sitting, and nothing the person set says how to book it.
    static func isLong(_ t: TaskItem) -> Bool {
        t.routine == nil && t.habitId == nil && t.keepWhole != true && t.splitChoice != .whole && t.splitChoice != .notPlaced
            && TaskParts.schedulingMinutes(t) > Defaults.longTaskMinutes
    }
    private static func run(_ input: PlanningInput, mode: Mode, excludingTasks: Set<UUID>, spreadLong: Bool) -> PlanResult {
        var input = input
        input.learnPeak()
        // Compare two deterministic packing orders. Compact packing can save a
        // deadline or avoid overflow when a preferred window fragments the day.
        let preferred = proposal(input, mode: mode, earliest: false, excludingTasks: excludingTasks, spreadLong: spreadLong)
        let compact = proposal(input, mode: mode, earliest: true, excludingTasks: excludingTasks, spreadLong: spreadLong)
        let tasks = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func cost(_ result: PlanResult) -> [Double] {
            var missed = Set<UUID>(), overflow = 0.0, moves = 0.0, displacement = 0.0
            for id in result.infeasible {
                if let task = tasks[id], input.deadline(for: task) <= input.interval.end { missed.insert(id) }
                if mode == .week, let task = tasks[id] {
                    let remaining: Int
                    if let routine = task.routine {
                        let placed = (input.blocks + result.changeSet.ops.compactMap(\.after)).filter {
                            !$0.isDeleted && $0.taskId == id && $0.kind == .routine
                                && $0.start >= input.interval.start && $0.start < input.interval.end
                        }.count
                        remaining = max(0, routine.timesPerWeek - placed) * routine.minutes
                    } else { remaining = TaskRules.remainingMinutes(task) }
                    overflow += Double(remaining)
                } else {
                    overflow += Double(input.blocks.filter { $0.id == id || $0.taskId == id }.reduce(0) { $0 + $1.minutes })
                }
            }
            for op in result.changeSet.ops {
                guard let block = op.after else { continue }
                if let id = block.taskId, let task = tasks[id], block.end > input.deadline(for: task) { missed.insert(id) }
                if let old = op.before {
                    moves += 1
                    displacement += abs(block.start.timeIntervalSince(old.start))/60
                }
            }
            return [Double(missed.count), overflow, moves, displacement]
        }
        let compactCost = cost(compact), preferredCost = cost(preferred)
        let useCompact = compactCost.lexicographicallyPrecedes(preferredCost)
        let baseline = useCompact ? compact : preferred
        guard mode == .week, input.preferences.energyAware,
              input.tasks.contains(where: { $0.energy == .draining || $0.energy == .energizing }) else { return baseline }
        let adjusted = proposal(input, mode: mode, earliest: false, excludingTasks: excludingTasks, useEnergy: true, spreadLong: spreadLong)
        let adjustedCost = cost(adjusted), baselineCost = useCompact ? compactCost : preferredCost
        guard adjustedCost[0] <= baselineCost[0], adjustedCost[1] <= baselineCost[1],
              Set(adjusted.infeasible).isSubset(of: Set(baseline.infeasible)) else { return baseline }
        // Never trade one person's deadline for another with the same aggregate cost.
        func late(_ plan: PlanResult) -> Set<UUID> {
            Set(plan.changeSet.ops.compactMap { op in
                guard let b = op.after, let id = b.taskId, let t = tasks[id], b.end > input.deadline(for: t) else { return nil }
                return id
            })
        }
        return late(adjusted).isSubset(of: late(baseline)) ? adjusted : baseline
    }

    private static func proposal(_ original: PlanningInput, mode: Mode, earliest: Bool, excludingTasks: Set<UUID>, manualOrder: [UUID: Int]? = nil, useEnergy: Bool = false,
                                 spreadLong: Bool = false) -> PlanResult {
        var input = original, ops = [ChangeOp](), missing = [UUID](), splitAsks = [UUID](), settled = [ChoiceAlternative]()
        let cal = input.calendar
        let rules = original.eligibility
        // Existing blocks are handled below (routines count occurrences; any block means "already planned").
        let tasks = input.tasks.filter { !excludingTasks.contains($0.id) && rules.suggestable($0, allowScheduled: true) }
        // Lookups built once: with thousands of tasks, per-task scans of goals and blocks made a week plan take seconds.
        let mustGoals = Set(original.goals.filter { $0.priority == .must }.map(\.id))
        let liveBlocksByTask = Dictionary(grouping: original.blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.taskId != nil },
                                          by: { $0.taskId! })
        // Deadlines depend only on the task, goals, milestones and clock, none of which change while planning.
        let uniqueTasks = Dictionary(grouping: tasks, by: \.id).filter { $0.value.count == 1 }
        let deadlines = uniqueTasks.mapValues { input.deadline(for: $0[0]) }
        func deadlineOf(_ t: TaskItem) -> Date { deadlines[t.id] ?? input.deadline(for: t) }
        let available = FreeTime.intervals(input: input)
        let workDay = Double(input.preferences.hours.effectiveEndMinute - input.preferences.hours.startMinute) * 60
        let urgent = Set(tasks.compactMap { t -> UUID? in
            let due = deadlineOf(t)
            guard due <= input.interval.end else { return nil }
            let free = available.reduce(0.0) { $0 + max(0, min(due, $1.end).timeIntervalSince($1.start)) }
            return free - Double(TaskParts.schedulingMinutes(t)) * 60 < workDay ? t.id : nil
        })
        let starts = input.paced ? WorkPick.starts(original) : [:]
        // Matching protected work still contributes to today's load. Include the available
        // reserved minutes in capacity as well as the work booked into them.
        let dayLimits = input.paced ? WorkPick.limits(original, free: available + ProtectedWindows.gaps(input: original).map(\.gap)) : [:]
        /// Picked plans: nothing before the goal starts, and full days take only work due in this period.
        func pace(_ free: [DateInterval], _ t: TaskItem, minutes: Int) -> [DateInterval] {
            guard input.paced else { return free }
            var free = free
            if let start = t.goalId.flatMap({ starts[$0] }) {
                free = free.compactMap { $0.end <= start ? nil : DateInterval(start: max($0.start, start), end: $0.end) }
            }
            let due = deadlineOf(t)
            if t.habitId != nil || t.routine != nil || (due > input.now && due <= input.interval.end) { return free }
            let booked = WorkPick.booked(input)
            return free.filter { f in
                let day = WorkPick.day(f.start, input)
                let limit = dayLimits[day, default: WorkPick.longestDay]
                let onPace = t.goalId.flatMap { input.goalLag[$0] } == 0
                // Leave breathing room when on track, not at the cost of work with a cutoff.
                let budget = onPace && t.dueDate == nil ? limit : max(120, limit)
                return booked[day, default: 0] + minutes <= budget
            }
        }
        func must(_ t: TaskItem) -> Bool { t.goalId.map(mustGoals.contains) ?? false }
        /// Manual picks win. Inside the horizon, less than one workday of free slack
        /// puts deadlines first. Otherwise must goals win, then due date, lag, age,
        /// partial progress and a stable ID. Finish-first groups only within equal tiers.
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: input.now))!
        let catchingUp = tasks.contains { t in t.goalId.map { input.goalLag[$0, default: 0] > 0 } ?? false }
        func deferErrand(_ t: TaskItem) -> Bool {
            catchingUp && t.goalId == nil && t.topThingDay == nil && t.estimateMinutes <= 30 &&
                t.dueDate != nil && deadlineOf(t) > tomorrow
        }
        let listed = Dictionary(original.tasks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
        func precedes(_ a: TaskItem, _ b: TaskItem) -> Bool {
            if let order = manualOrder { return order[a.id, default: Int.max] < order[b.id, default: Int.max] }
            if deferErrand(a) != deferErrand(b) { return deferErrand(b) }
            // This trial is retained only if no new deadline or overflow is lost.
            if useEnergy && (a.energy == .draining) != (b.energy == .draining) { return a.energy == .draining }
            let ad = deadlineOf(a), bd = deadlineOf(b)
            if urgent.contains(a.id) != urgent.contains(b.id) { return urgent.contains(a.id) }
            if urgent.contains(a.id), ad != bd { return ad < bd }
            if must(a) != must(b) { return must(a) }
            if ad != bd { return ad < bd }
            let aLag = a.goalId.flatMap { input.goalLag[$0] } ?? 0
            let bLag = b.goalId.flatMap { input.goalLag[$0] } ?? 0
            if aLag != bLag { return aLag > bLag }
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            if let f = TaskRules.finishFirst(a, b) { return f }
            // Steps saved together keep the order they are listed in.
            if a.goalId != nil, a.goalId == b.goalId, let i = listed[a.id], let j = listed[b.id], i != j { return i < j }
            return a.id.uuidString < b.id.uuidString
        }
        var habits = HabitPlacement(original, blocks: original.blocks)
        if mode == .week {
            // Habits: at most one block per habit per work day. Extra existing ones in this range are proposed for removal
            // (their tasks are then planned on a free day below).
            var removed = Set<UUID>()
            for dup in habits.duplicates(in: input.blocks, interval: input.interval, now: input.now) where manualOrder == nil {
                ops.append(.init(id: identifier("habit dup \(dup.id)"), kind: .remove, before: dup, after: nil, reason: "Habit already on this day"))
                removed.insert(dup.id)
                input.blocks.removeAll { $0.id == dup.id }
            }
            // Phase 1: protected windows are filled first, earliest window first. Scoped windows take only matching
            // eligible tasks; a task spills into other free time only when its window is full. Habits keep their own time.
            var placedMinutes: [UUID: Int] = [:]
            var windowGroups = Set<UUID>()
            let booked = Set(input.blocks.filter { !$0.isDeleted && !$0.kind.isReservation }.compactMap(\.taskId))
            let fillable = tasks.filter { t in t.routine == nil && t.habitId == nil && !booked.contains(t.id) }
            for window in ProtectedWindows.windows(input.blocks, in: input.interval) {
                let accepting = fillable.filter { ProtectedWindows.accepts(window, $0, goals: input.goals, milestones: input.milestones, calendar: cal) }
                let ordered = manualOrder == nil ? ProtectedWindows.order(accepting, for: window, input: input) : accepting.sorted(by: precedes)
                for task in ordered {
                    var left = TaskParts.schedulingMinutes(task) - placedMinutes[task.id, default: 0]
                    guard left > 0, placedMinutes[task.id] == nil else { continue }
                    if let g = task.choiceGroupId, windowGroups.contains(g) { continue }
                    // Mixed long work uses its protected openings in the multi-day pass below.
                    if spreadLong && manualOrder == nil && isLong(task) && SplitPolicy.canSplit(task: task, blocks: input.blocks, milestones: input.milestones) { continue }
                    let due = input.deadline(for: task)
                    let minimum = min(left, max(1, input.preferences.minChunkMinutes))
                    for item in ProtectedWindows.gaps(following: task, input: input) where item.window.id == window.id && left > 0 {
                        // Owner rule: the whole remaining length in one gap, never a squeezed part of it.
                        let take = min(left, Int(item.gap.duration / 60))
                        let chunk = DateInterval(start: item.gap.start, duration: Double(max(0, take)) * 60)
                        // Never past the deadline (unless already overdue): then normal planning finds earlier time.
                        guard take == left, take >= minimum, chunk.end <= input.hardStop(for: task), due < input.now || chunk.end <= due,
                              task.goalId.flatMap({ starts[$0] }).map({ chunk.start >= $0 }) ?? true else { continue }
                        let id = identifier("block \(task.id) \(chunk.start.timeIntervalSinceReferenceDate)")
                        var block = Block(id: id, title: task.title, taskId: task.id, goalId: task.goalId, kind: .task,
                                          start: chunk.start, end: chunk.end, now: input.now)
                        if let part = TaskParts.remaining(task) { TaskParts.link(&block, to: part, of: task) }
                        ops.append(.init(id: identifier("add \(id)"), kind: .add, before: nil, after: block, reason: "Protected time"))
                        input.blocks.append(block)
                        left -= take
                        placedMinutes[task.id, default: 0] += take
                        if let g = task.choiceGroupId { windowGroups.insert(g) }
                    }
                }
            }
            // Either/or: a group with any planned member is decided; otherwise only its first member is planned.
            let byId = rules.byId
            // N× a week habits are spread evenly over the days that have room (5 over Mon–Fri: one each day).
            var spread: [UUID: (days: [Date], step: Int, last: Int?)] = [:]
            var groups = Set(input.blocks.filter { !$0.isDeleted && !$0.kind.isReservation }.compactMap { $0.taskId.flatMap { byId[$0]?.choiceGroupId } })
            var ordered = tasks.sorted(by: precedes)
            if manualOrder == nil && !earliest && input.preferences.workStyle == .finishFirst {
                // Stable grouping within a priority band. Compact packing retains deadline order as a safety net.
                var first = [UUID: Int]()
                for (i, t) in ordered.enumerated() where !urgent.contains(t.id) {
                    if let goal = t.goalId, first[goal] == nil { first[goal] = i }
                }
                func rank(_ item: (offset: Int, element: TaskItem)) -> Int {
                    let t = item.element
                    return urgent.contains(t.id) ? item.offset : t.goalId.flatMap { first[$0] } ?? item.offset
                }
                ordered = ordered.enumerated().sorted { rank($0) < rank($1) }.map(\.element)
            }
            let draining = Set(original.tasks.filter { $0.energy == .draining }.map(\.id))
            // Q14: an undecided either/or group gets the member that fits before its deadline; list order breaks ties.
            var choicePick = [UUID: UUID](), choiceMembers = [UUID: [UUID]]()
            if manualOrder == nil {
                for t in tasks { if let g = t.choiceGroupId, !groups.contains(g) { choiceMembers[g, default: []].append(t.id) } }
                if !choiceMembers.isEmpty {
                    for (g, members) in choiceMembers {
                        let fitting = members.first { id in
                            guard let t = byId[id] else { return false }
                            let due = deadlineOf(t)
                            guard let slot = FindTime.ranked(t, input, free: FreeTime.intervals(for: t, input: input), limit: 1, earliest: true, whole: true).first else { return false }
                            return slot.chunks.last!.end <= due
                        }
                        choicePick[g] = fitting ?? members[0]
                    }
                }
            }
            var settledChoices = [ChoiceAlternative]()
            let spreadGoals = SpreadRule.goals(original.goals, tasks: original.tasks, habits: original.habits)
            if !spreadGoals.isEmpty && manualOrder == nil && !earliest && input.preferences.workStyle == .finishFirst {
                // Q11: habit-style goals are never grouped back to back; they keep their place in the plain order.
                let plain = tasks.sorted(by: precedes)
                let position = Dictionary(plain.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
                let grouped = ordered.filter { !($0.goalId.map(spreadGoals.contains) ?? false) }
                var merged = [TaskItem](), g = 0
                for t in plain where t.goalId.map(spreadGoals.contains) ?? false {
                    while g < grouped.count, position[grouped[g].id, default: 0] < position[t.id, default: 0] { merged.append(grouped[g]); g += 1 }
                    merged.append(t)
                }
                ordered = merged + grouped[g...]
            }
            let hasWindows = !ProtectedWindows.windows(input.blocks, in: input.interval).isEmpty
            var cachedFree: [DateInterval]?
            for task in ordered {
                if let g = task.choiceGroupId {
                    let planned = input.blocks.contains { !$0.isDeleted && !$0.kind.isReservation && $0.taskId == task.id }
                    if !planned, let pick = choicePick[g], pick != task.id { continue }
                    guard planned || groups.insert(g).inserted else { continue }
                    if !planned, let members = choiceMembers[g], members.count > 1 {
                        settledChoices.append(.init(chosen: task.id, others: members.filter { $0 != task.id }))
                    }
                }
                let prior = liveBlocksByTask[task.id] ?? []
                let continuing = !prior.isEmpty && prior.allSatisfy { $0.splitPart == true }
                let placed = placedMinutes[task.id, default: 0] + (continuing ? prior.reduce(0) { $0 + $1.minutes } : 0)
                let leftover = TaskParts.schedulingMinutes(task) - placed
                if placed > 0 && leftover <= 0 { continue }
                let existing = (continuing ? [] : prior).filter { !removed.contains($0.id) }
                // A habit task whose day has passed is a missed occurrence, not work to pile onto today.
                if existing.isEmpty, habits.isStale(task.id, now: input.now) { continue }
                var days = Set(existing.filter { $0.kind == .routine && $0.start >= input.interval.start && $0.start < input.interval.end }.map { cal.startOfDay(for: $0.start) })
                let count = existing.filter { $0.kind == .routine && $0.start >= input.interval.start && $0.start < input.interval.end }.count
                let repeats = manualOrder != nil ? (existing.isEmpty ? 1 : 0) : task.routine.map { max(0, $0.timesPerWeek - count) } ?? (existing.isEmpty ? 1 : 0)
                for _ in 0..<repeats {
                    var request = task
                    if let routine = task.routine { request.estimateMinutes = routine.minutes }
                    if placed > 0 { request.estimateMinutes = leftover; request.progress = nil }
                    var free: [DateInterval]
                    if input.preferences.savedRules != nil {
                        free = FreeTime.intervals(for: task, input: input)
                    } else {
                        if cachedFree == nil { cachedFree = FreeTime.intervals(input: input) }
                        free = cachedFree ?? []
                    }
                    if hasWindows && task.routine == nil && task.habitId == nil {
                        // Keep fallback placements inside the window, so ordinary blocks never straddle its edge.
                        free += ProtectedWindows.gaps(for: request, input: input, onlyReleased: !spreadLong || !isLong(task))
                        free.sort { $0.start < $1.start }
                    }
                    if continuing && isLong(task) {
                        let used = Set(prior.map { WorkPick.day($0.start, input) })
                        let otherDays = free.filter { !used.contains(WorkPick.day($0.start, input)) }
                        if otherDays.contains(where: { $0.duration >= Double(leftover) * 60 && $0.start.addingTimeInterval(Double(leftover) * 60) <= deadlineOf(task) }) {
                            free = otherDays
                        } else if input.previewLaterDays && deadlineOf(task) > input.interval.end {
                            continue
                        }
                    }
                    if input.preferences.workStyle == .mix && task.goalId != nil && task.dueDate == nil && task.routine == nil && task.habitId == nil {
                        let twins = Set(tasks.filter { $0.id != task.id && $0.goalId == task.goalId && $0.dueDate == nil &&
                            $0.title.caseInsensitiveCompare(task.title) == .orderedSame && $0.notes == task.notes && $0.listId == task.listId }.map(\.id))
                        if !twins.isEmpty {
                            let used = Set(input.blocks.filter { !$0.isDeleted && $0.taskId.map(twins.contains) == true }.map { WorkPick.day($0.start, input) })
                            free.removeAll { used.contains(WorkPick.day($0.start, input)) }
                        }
                    }
                    let open = free
                    free = pace(free, request, minutes: request.estimateMinutes)
                    if task.routine != nil {
                        free = free.filter { $0.duration >= Double(request.estimateMinutes) * 60 }
                        let distinct = free.filter { !days.contains(cal.startOfDay(for: $0.start)) }
                        if !distinct.isEmpty { free = distinct }
                    }
                    let best: SlotCandidate
                    if let h = task.habitId {
                        let minutes = BlockLength.required(for: request)
                        let allowed = habits.free(task.id, free, minutes: minutes)
                        if spread[h] == nil {
                            let pending = tasks.filter { t in
                                t.habitId == h && !habits.isStale(t.id, now: input.now)
                                    && !original.blocks.contains { !$0.isDeleted && !removed.contains($0.id) && $0.taskId == t.id }
                            }.count
                            let days = Array(Set(allowed.map { habits.anchor($0.start) })).sorted()
                            spread[h] = (days, max(1, days.count / max(1, pending)), nil)
                        }
                        var free = allowed
                        if let s = spread[h], let last = s.last, !s.days.isEmpty {
                            let target = s.days[min(last + s.step, s.days.count - 1)]
                            let later = allowed.filter { habits.anchor($0.start) >= target }
                            if !later.isEmpty { free = later }
                        }
                        if let slot = habits.reminderSlot(task.id, free, minutes: minutes) {
                            best = SlotCandidate(chunks: [slot], reason: "Habit time", preference: 0)
                        } else if let found = FindTime.ranked(request, input, free: free, limit: 1,
                                                              earliest: true, whole: true).first {
                            best = found
                        } else { missing.append(task.id); break }
                    } else {
                        let spread = task.goalId.map(spreadGoals.contains) ?? false
                        // Work that another task due within a day is waiting for comes as early as it can.
                        let earliest = earliest || (input.paced || input.byHand) && input.tasks.contains {
                            !$0.isDone && !$0.isDeleted && $0.dependsOn?.contains(task.id) == true
                                && deadline($0, cal) > input.now && deadline($0, cal) <= input.now.addingTimeInterval(86400)
                        }
                        let placement: Placement?
                        if !free.isEmpty, !earliest, manualOrder == nil, task.routine == nil {
                            let nearby = input.blocks.filter { !$0.isDeleted && !$0.kind.isReservation &&
                                $0.end >= input.interval.start && $0.start < input.interval.end }
                            placement = Placement(task: task, calendar: cal, preferences: input.preferences,
                                                  nearby: nearby, draining: draining, energy: useEnergy ? task.energy : nil, spread: spread,
                                                  goalWork: input.paced && tasks.contains { $0.goalId != nil })
                        } else { placement = nil }
                        let due = deadlineOf(task)
                        func onTime(_ c: SlotCandidate?) -> Bool { c.map { $0.chunks.last!.end <= due || due <= input.now } ?? false }
                        var wholeFit = FindTime.ranked(request, input, free: free, limit: 1, earliest: earliest, whole: true, placement: placement).first
                        if spread, task.routine == nil, let goal = task.goalId {
                            // Q11: a day that already has this goal's work is used only when no other day fits in time.
                            let busyDays = Set(input.blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.goalId == goal
                                && $0.start >= input.interval.start && $0.start < input.interval.end }
                                .map { input.preferences.anchorDay(containing: $0.start, calendar: cal) })
                            let otherDays = free.filter { !busyDays.contains(input.preferences.anchorDay(containing: $0.start, calendar: cal)) }
                            if !busyDays.isEmpty, otherDays.count < free.count,
                               let apart = FindTime.ranked(request, input, free: otherDays, limit: 1, earliest: earliest, whole: true, placement: placement).first,
                               onTime(apart) || !onTime(wholeFit) {
                                wholeFit = apart
                            }
                        }
                        /// Long work over different days, one part a day, all of it before the deadline. nil when it doesn't fit that way.
                        func overDays() -> SlotCandidate? {
                            guard spreadLong, manualOrder == nil, placed == 0, isLong(task),
                                  SplitPolicy.canSplit(task: task, blocks: input.blocks, milestones: input.milestones) else { return nil }
                            let total = TaskParts.schedulingMinutes(request)
                            let count = max(2, Int((Double(total) / Double(Defaults.longTaskMinutes)).rounded(.up)))
                            let size = (total / count + 4) / 5 * 5
                            var left = total, chunks = [DateInterval](), days = Set<Date>(), reason = ""
                            // For a one-day plan verify the rest fits before offering just today's part.
                            var windows = open
                            if input.previewLaterDays && due > input.interval.end {
                                var later = input
                                let end = cal.date(byAdding: .day, value: replanSpillDays, to: input.interval.end)!
                                later.interval = DateInterval(start: input.interval.end, end: min(end, due))
                                windows += FreeTime.intervals(for: task, input: later) + ProtectedWindows.gaps(for: task, input: later)
                            }
                            let reserved = ProtectedWindows.gaps(for: task, input: input)
                            while left > 0 {
                                var part = request
                                part.subtasks = []; part.progress = nil
                                part.estimateMinutes = left <= size ? left : size
                                let available = chunks.isEmpty ? open : windows
                                let gaps = pace(available, part, minutes: part.estimateMinutes)
                                    .filter { !days.contains(input.preferences.anchorDay(containing: $0.start, calendar: cal)) }
                                let matching = gaps.filter { reserved.contains($0) }
                                let first = FindTime.ranked(part, input, free: matching, limit: 1, earliest: true, whole: true).first
                                guard let slot = onTime(first) ? first : FindTime.ranked(part, input, free: gaps, limit: 1, earliest: earliest, whole: true, placement: placement).first,
                                      onTime(slot) else { return nil }
                                if chunks.isEmpty { reason = slot.reason }
                                chunks += slot.chunks
                                days.insert(input.preferences.anchorDay(containing: slot.chunks[0].start, calendar: cal))
                                left -= part.estimateMinutes
                            }
                            return SlotCandidate(chunks: chunks.sorted { $0.start < $1.start }, reason: reason, preference: 0)
                        }
                        let days = overDays()
                        // Q9: otherwise keep tasks whole. Split only when the whole task can't fit in time and the user agreed
                        // (per task, or "Split long tasks automatically"); otherwise ask once on the task.
                        var chosen = days ?? wholeFit
                        let minPart = Defaults.minPartMinutes
                        if days == nil, !onTime(wholeFit), task.routine == nil, request.estimateMinutes >= 2 * minPart,
                           SplitPolicy.canSplit(task: task, blocks: input.blocks, milestones: input.milestones) {
                            let auto = input.preferences.splitLongTasksAutomatically
                            func parts(_ maxParts: Int?) -> SlotCandidate? {
                                FindTime.ranked(request, input, free: free, limit: 1, earliest: earliest, placement: placement,
                                                maxParts: maxParts, perDay: Defaults.maxPartsPerDay,
                                                minimumPart: auto && task.splitChoice != .split ? nil : minPart).first
                            }
                            if task.splitChoice == .split || auto {
                                if let split = parts(task.splitChoice == .split ? 2 : nil), onTime(split) || wholeFit == nil { chosen = split }
                            } else if task.splitChoice == nil, let split = parts(2), onTime(split) || wholeFit == nil {
                                splitAsks.append(task.id)
                            }
                        }
                        if task.splitChoice == .notPlaced, !onTime(wholeFit) { chosen = nil }
                        // Late is the owner's to choose. "Not placed" says it doesn't fit and shows what could move.
                        if task.dueDate != nil, chosen != nil, !onTime(chosen) { chosen = nil }
                        guard let found = chosen else {
                            // Practice past its goal's last day isn't work that didn't fit.
                            let ends = task.routine == nil ? nil : input.goals.first { $0.id == task.goalId }.map(input.practiceEnd)
                            if ends.map({ $0 < input.interval.end }) != true { missing.append(task.id) }
                            break
                        }
                        best = found
                    }
                    cachedFree = nil
                    for (part, chunk) in best.chunks.enumerated() where chunk.start < input.interval.end {
                        let id = identifier("block \(task.id) \(chunk.start.timeIntervalSinceReferenceDate)")
                        var block = Block(id: id, title: task.title, taskId: task.id, goalId: task.goalId,
                                          kind: task.routine == nil ? .task : .routine, start: chunk.start, end: chunk.end, now: input.now)
                        if let part = TaskParts.remaining(task) { TaskParts.link(&block, to: part, of: task) }
                        let partNote = best.chunks.count > 1 ? " · Part \(part + 1) of \(best.chunks.count)" : ""
                        let choiceNote = settledChoices.last?.chosen == task.id ? " · Either/or" : ""
                        var op = ChangeOp(id: identifier("add \(id)"), kind: .add, before: nil, after: block, reason: best.reason + partNote + choiceNote)
                        // Parts (and what's left beside earlier bookings) keep the length shown.
                        if best.chunks.count > 1 { op.partOf = task.id }
                        if best.chunks.count > 1 || continuing { op.after?.splitPart = true }
                        if best.chunks.count > 1 || placed > 0 { op.resizeAllowed = true }
                        ops.append(op)
                        input.blocks.append(block)
                        days.insert(cal.startOfDay(for: chunk.start))
                        habits.record(task.id, at: chunk.start)
                        if let h = task.habitId, let s = spread[h] {
                            let placedDay = habits.anchor(chunk.start)
                            spread[h]?.last = s.days.lastIndex { $0 <= placedDay }
                        }
                    }
                }
            }
            let placedTasks = Set(ops.compactMap { $0.after?.taskId })
            settled = settledChoices.filter { placedTasks.contains($0.chosen) }
        } else {
            // "Today" is the current work day; with overnight hours 01:00 still belongs to yesterday's day.
            let wh = input.preferences
            let workDay = wh.workDay(for: wh.anchorDay(containing: input.now, calendar: cal), calendar: cal)
            let today = workDay.start, tomorrow = workDay.end
            // Owner rule: a past block is replanned unless ticked off; only a session running right now holds it.
            let started = Set(input.sessions.filter { !$0.isDeleted && $0.end == nil }.compactMap(\.blockId))
            // A block whose task is waiting, locked, skipped or done stays put: moving it would schedule that task.
            // Work booked in order ("Do after") moves in order, as in Replan.
            let booked = Set(input.blocks.filter { !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation }.compactMap(\.taskId))
            func steps(_ b: Block) -> [TaskItem] { b.taskId.flatMap { rules.byId[$0] }.map { TaskRules.blockers($0, byId: rules.byId) } ?? [] }
            // Rollover never moves today's Top Thing off today.
            func movable(_ b: Block) -> Bool {
                guard let id = b.taskId else { return true }
                guard let t = rules.byId[id] else { return true }
                if mode == .rollover, let top = t.topThingDay, top >= today, top < tomorrow { return false }
                return rules.suggestable(t, allowScheduled: true) || (mode == .rollover && !t.isDone && rules.movable(t, booked: booked))
            }
            let eligible = input.blocks.filter { b in
                !b.isDeleted && !b.kind.isReservation && !b.isPinned && b.completedAt == nil && !started.contains(b.id) && movable(b)
                    && b.start >= today && b.start < tomorrow
                    && (b.end <= input.now || (mode == .rollover && !input.missedOnly && b.start >= input.cutoff))
            }.sorted { a,b in
                let ta = tasks.first { $0.id == a.taskId }, tb = tasks.first { $0.id == b.taskId }
                if let ta, let tb, ta.id != tb.id { return precedes(ta,tb) }
                if a.start != b.start { return a.start < b.start }
                return a.id.uuidString < b.id.uuidString
            }
            if mode == .rollover {
                input.interval = .init(start: min(input.interval.end, max(input.interval.start, tomorrow)), end: input.interval.end)
            } else {
                let end = min(input.interval.end, tomorrow)
                input.interval = .init(start: min(end,max(input.interval.start,today)), end: end)
            }
            var queue = [Block](), queued = Set<UUID>()
            func enqueue(_ b: Block) {
                guard queued.insert(b.id).inserted else { return }
                for step in steps(b) { eligible.filter { $0.taskId == step.id }.forEach(enqueue) }
                queue.append(b)
            }
            eligible.forEach(enqueue)
            for block in queue {
                let range = input.interval
                defer { input.interval = range }
                let limit = automaticLimit(block, input: original)
                if limit <= range.start { missing.append(block.taskId ?? block.id); continue }
                input.interval.end = min(range.end, limit)
                let before = Set(steps(block).map(\.id))
                let stepsEnd = input.blocks.filter { b in b.completedAt == nil && !b.isDeleted && b.taskId.map(before.contains) ?? false }.map(\.end).max()
                if !before.isDisjoint(with: missing) || stepsEnd.map({ $0 <= input.now }) ?? false { missing.append(block.taskId ?? block.id); continue }
                var task = tasks.first { $0.id == block.taskId } ?? TaskItem(id: block.id, title: block.title, goalId: block.goalId, now: input.now)
                let duration = original.timeLeft(in: block, task: task) ?? block.duration
                task.estimateMinutes = Int(ceil(duration / 60))
                task.progress = nil
                habits.forget(block, remaining: input.blocks)
                var free = FreeTime.intervals(for: block, input: input).filter { $0.duration >= Double(task.estimateMinutes) * 60 }
                let isHabit = habits.habit(of: block.taskId) != nil
                if isHabit, let id = block.taskId { free = habits.free(id, free, minutes: task.estimateMinutes) }
                if let stepsEnd {
                    free = free.filter { $0.end > stepsEnd }.map { DateInterval(start: max($0.start, stepsEnd), end: $0.end) }
                        .filter { $0.duration >= Double(task.estimateMinutes) * 60 }
                }
                var probe = task; probe.progress = nil
                let inWindow = (block.taskId == nil && block.goalId == nil) || isHabit || block.kind == .routine ? nil
                    : FindTime.windowFirst(probe, input, limit: 1, movingFrom: block.start, earliest: earliest).first?.chunks.first
                        .flatMap { slot in stepsEnd.map { slot.start >= $0 } ?? true ? slot : nil }
                guard let slot = inWindow ?? FindTime.ranked(task,input,free: free,limit: 1,movingFrom: block.start, earliest: earliest).first?.chunks.first else {
                    habits.record(block.taskId, at: block.start)
                    missing.append(block.taskId ?? block.id); continue
                }
                habits.record(block.taskId, at: slot.start)
                var after = block
                after.start = slot.start
                after.end = slot.start.addingTimeInterval(duration)
                after.updatedAt = input.now
                input.blocks.removeAll { $0.id == block.id }
                input.blocks.append(after)
                ops.append(.init(id: identifier("move \(block.id) \(slot.start)"), kind: .move, before: block, after: after,
                                 reason: mode == .rollover ? "Didn’t fit today" : "Missed earlier"))
                if duration != block.duration { ops[ops.count - 1].resizeAllowed = true }
            }
        }
        var seen = Set<UUID>()
        let title = mode == .week ? "Plan the week" : mode == .day ? "Replan today" : "Move unfinished blocks"
        var changes = ChangeSet(id: identifier(title + ops.map { $0.id.uuidString }.joined()), source: .rule,
                                title: title, ops: ops, createdAt: input.now)
        if !splitAsks.isEmpty { changes.splitQuestions = Array(Set(splitAsks)).sorted { $0.uuidString < $1.uuidString } }
        if !settled.isEmpty { changes.alternatives = settled }
        return .init(changeSet: changes, infeasible: missing.filter { seen.insert($0).inserted })
    }
}

extension Planner {
    /// Deterministic replan: every block keeps its exact duration and lands in the earliest gap that fits it whole.
    /// Q8: the exact time left, to the minute (never rounded up to five), at least one minute.
    public static func exactRemaining(_ seconds: TimeInterval) -> TimeInterval { max(60, (seconds / 60).rounded() * 60) }
    /// "22 of 60 min done · 38 min left": the sum shown wherever remaining time is proposed.
    public static func remainingText(planned: Int, left: Int) -> String {
        func m(_ v: Int) -> String { v > 60 ? TimeFormat.duration(minutes: v) : "\(v) min" }
        let done = max(0, planned - left)
        guard done > 0 else { return "\(m(left)) left" }
        return "\(planned > 60 ? m(done) : "\(done)") of \(m(planned)) done · \(m(left)) left"
    }

    // Automatic moves cannot push a later step or put its prerequisite after it.
    private static func automaticLimit(_ block: Block, input: PlanningInput) -> Date {
        guard input.missedOnly, let id = block.taskId else { return .distantFuture }
        let following = Set(input.tasks.filter { !$0.isDeleted && !$0.isDone && $0.dependsOn?.contains(id) == true }.map(\.id))
        return input.blocks.lazy.filter {
            !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation && $0.start >= input.now
                && $0.taskId.map(following.contains) == true
        }.map(\.start).min() ?? .distantFuture
    }

    static func earliestReplan(_ original: PlanningInput, spillDays: Int, includePastDays: Bool) -> PlanResult {
        let cal = original.calendar, now = original.now, rules = original.eligibility
        let prefs = original.preferences
        let workDay = prefs.workDay(for: prefs.anchorDay(containing: now, calendar: cal), calendar: cal)
        // Owner rule: sessions never hold a block back (history stays as is) unless one is running right now.
        let started = Set(original.sessions.filter { !$0.isDeleted && $0.end == nil }.compactMap(\.blockId))
        // Habits: never a second block of one habit on a day, never past the habit task's day.
        let allHabits = HabitPlacement(original, blocks: original.blocks)
        // Work booked in order ("Do after") moves in order: a later step counts as ready while every step before it is booked.
        let open = Set(original.blocks.filter { !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation }.compactMap(\.taskId))
        func before(_ t: TaskItem) -> [TaskItem] { TaskRules.blockers(t, byId: rules.byId) }
        func ready(_ t: TaskItem) -> Bool { rules.movable(t, booked: open) }
        func movable(_ b: Block) -> Bool {
            guard !b.isDeleted, !b.isPinned, b.completedAt == nil, !started.contains(b.id),
                  !b.kind.isReservation, b.end > b.start,
                  b.start >= workDay.start, b.start < workDay.end else { return false }
            guard let id = b.taskId else { return true }
            guard let t = rules.byId[id] else { return true }
            return !t.isDone && ready(t)
        }
        // Previous days: every unticked block (pinned too) whose task is live and not done. Ticked or done is history;
        // a missed daily habit is not carried forward (its task's day has passed).
        let lookBack = cal.date(byAdding: .day, value: -replanLookBackDays, to: workDay.start)!
        let recent = cal.date(byAdding: .day, value: -replanFreshDays, to: workDay.start)!
        let liveGoals = Set(original.goals.filter { !$0.isDeleted && !$0.archived && !$0.isCompleted && !$0.isPaused }.map(\.id))
        func pastMissed(_ b: Block) -> Bool {
            guard !b.isDeleted, b.completedAt == nil, !started.contains(b.id), !b.kind.isReservation, b.end > b.start,
                  b.start < workDay.start, b.start >= lookBack else { return false }
            // Goal time with no task is made up too, while it is recent and the goal is still going.
            if b.taskId == nil, let goal = b.goalId { return b.kind == .task && b.start >= recent && liveGoals.contains(goal) }
            guard let id = b.taskId, let t = rules.byId[id], !t.isDeleted, !t.isDone, !TaskRules.hasHappened(t, now: now, calendar: cal, leavePastEventsAlone: original.preferences.leavePastEventsAlone) else { return false }
            return (!TaskRules.isLocked(t, byId: rules.byId) || ready(t)) && !allHabits.isStale(id, now: now)
        }
        let past = includePastDays ? original.blocks.filter(pastMissed) : []
        let candidates = (past + original.blocks.filter(movable)).sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
        // Missed: its end has passed and it is not ticked off (finished sessions don't count).
        // A block whose time is now isn't missed: it stays where it is and the rest is planned around it.
        let current = Set(candidates.filter { $0.start < now && $0.end > now }.map(\.id))
        var moving = candidates.filter { $0.start < now && !current.contains($0.id) }
        // Upcoming blocks stay unless they no longer fit: outside work hours, on a rest day, or overlapping
        // an event or a block that stays (an earlier kept upcoming block wins).
        let upcoming = candidates.filter { $0.start >= now }
        let upcomingIDs = Set(upcoming.map(\.id)), missedIDs = Set(moving.map(\.id))
        var kept = original.blocks.filter { !$0.isDeleted && !upcomingIDs.contains($0.id) && !missedIDs.contains($0.id) }
        var check = original
        check.preferences.bufferMinutes = 0
        check.preferences.freezeHorizonMinutes = 0
        if original.missedOnly { kept += upcoming }
        for b in upcoming where !original.missedOnly {
            if let id = b.taskId, let task = rules.byId[id], let part = TaskParts.remaining(task),
               let minutes = part.estimateMinutes, b.subtaskId == part.id, b.minutes != minutes,
               SplitPolicy.canSplit(task: task, block: b, blocks: original.blocks, milestones: original.milestones) {
                moving.append(b)
                continue
            }
            // A protected window that holds the block is its container, not a conflict.
            check.blocks = kept.filter { window in
                guard window.kind == .protected, window.start <= b.start, b.end <= window.end else { return true }
                return !ProtectedWindows.allows(b, in: window, occupied: kept, input: check)
            }
            check.interval = .init(start: b.start, end: b.end)
            check.now = min(now, b.start)
            let gaps = FreeTime.intervals(for: b, input: check)
            if gaps.contains(where: { $0.start <= b.start && b.end <= $0.end }) { kept.append(b) } else { moving.append(b) }
        }
        moving.sort { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
        var input = original
        let end = cal.date(byAdding: .day, value: max(0, spillDays), to: max(original.interval.end, workDay.end))!
        input.interval = .init(start: max(now, min(original.interval.start, now)), end: max(now, end))
        // The search starts at now: blocks that ended a day or more before it can't occupy a slot (keeps big histories fast).
        let relevant = input.interval.start.addingTimeInterval(-86400)
        input.blocks = kept.filter { $0.end > relevant }
        func roundUp(_ d: Date) -> Date {
            let step = 300.0, t = d.timeIntervalSinceReferenceDate
            return Date(timeIntervalSinceReferenceDate: (t / step).rounded(.up) * step)
        }
        var ops = [ChangeOp](), missing = [UUID]()
        let credit = TimeCredit.Index(blocks: original.blocks, sessions: original.sessions)
        var habits = HabitPlacement(original, blocks: kept)
        let pastIDs = Set(past.map(\.id))
        func missedDay(_ d: Date) -> String { TimeFormat.weekdayDate(d) }
        var returnedTasks = Set<UUID>()
        func backToInbox(_ block: Block) {
            if let id = block.taskId { returnedTasks.insert(id) }
            ops.append(.init(id: identifier("inbox \(block.id)"), kind: .remove, before: block, after: nil, reason: "Back to Unsorted"))
        }
        var remainingBlocks = [UUID: UUID]()
        for block in original.blocks where !block.isDeleted && block.completedAt == nil {
            if let taskId = block.taskId, let task = rules.byId[taskId], let part = TaskParts.remaining(task),
               block.subtaskId == part.id {
                remainingBlocks[taskId] = block.id
            }
        }
        for block in moving where block.subtaskId == nil {
            guard let id = block.taskId, remainingBlocks[id] == nil,
                  let task = rules.byId[id], TaskParts.remaining(task) != nil,
                  SplitPolicy.canSplit(task: task, block: block, blocks: original.blocks, milestones: original.milestones)
            else { continue }
            remainingBlocks[id] = block.id
        }
        // What is still due comes first, soonest first; then Core goals, Secondary goals and loose work, each oldest first.
        // Today's Top Thing goes ahead of all but work due today.
        func due(_ b: Block) -> Date { b.taskId.flatMap { rules.byId[$0] }.map { original.deadline(for: $0) } ?? .distantFuture }
        let soon = cal.date(byAdding: .day, value: max(1, spillDays), to: workDay.end)!
        func pressing(_ b: Block) -> Bool { let d = due(b); return d > now && d <= soon }
        func loose(_ b: Block) -> Bool { b.goalId == nil && b.taskId.flatMap { rules.byId[$0]?.goalId } == nil }
        let coreGoals = Set(original.goals.filter { $0.priority == .must }.map(\.id))
        func core(_ b: Block) -> Bool { (b.goalId ?? b.taskId.flatMap { rules.byId[$0]?.goalId }).map(coreGoals.contains) ?? false }
        func top(_ b: Block) -> Bool { b.taskId.flatMap { rules.byId[$0]?.topThingDay }.map { cal.isDate($0, inSameDayAs: workDay.start) } ?? false }
        func rank(_ b: Block) -> Int { top(b) ? 1 : due(b) <= workDay.end ? 0 : 2 }
        moving = moving.filter { pressing($0) || top($0) }.sorted { (rank($0), due($0), $0.start, $0.id.uuidString) < (rank($1), due($1), $1.start, $1.id.uuidString) }
            + moving.filter { !pressing($0) && !top($0) && core($0) } + moving.filter { !pressing($0) && !top($0) && !loose($0) && !core($0) }
            + moving.filter { !pressing($0) && !top($0) && loose($0) }
        // Old work with no date ahead was abandoned, not missed. Its task stays on the list.
        let fresh = cal.date(byAdding: .day, value: -replanFreshDays, to: workDay.start)!
        let needed = Set(original.blocks.filter { !$0.isDeleted && $0.completedAt == nil && $0.start >= fresh }
            .flatMap { b in b.taskId.flatMap { rules.byId[$0] }.map(before)?.map(\.id) ?? [] })
        func abandoned(_ b: Block) -> Bool {
            // A step that later booked work waits for is still wanted.
            !(b.taskId.map(needed.contains) ?? false) && pastIDs.contains(b.id) && b.start < fresh && b.taskId != nil && !pressing(b) && habits.habit(of: b.taskId) == nil
        }
        // Catching up never fills a day beyond a normal day's work.
        let limits = WorkPick.limits(input, free: FreeTime.intervals(input: input))
        // "Gym 4x a week" means four days: one full session of such a goal a day.
        let rhythm = Dictionary(original.goals.compactMap { g in g.weekRhythm.map { (g.id, $0.minutes) } }, uniquingKeysWith: { a, _ in a })
        func session(_ b: Block) -> UUID? {
            guard let g = b.goalId ?? b.taskId.flatMap({ rules.byId[$0]?.goalId }), let minutes = rhythm[g], minutes > 0, b.minutes * 4 >= minutes * 3 else { return nil }
            return g
        }
        func name(_ b: Block) -> String { b.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        // Steps before a step are placed first, whatever order they were missed in.
        var queue = [Block](), queued = Set<UUID>()
        func enqueue(_ b: Block) {
            guard queued.insert(b.id).inserted else { return }
            if let t = b.taskId.flatMap({ rules.byId[$0] }) {
                for step in before(t) { moving.filter { $0.taskId == step.id }.forEach(enqueue) }
            }
            queue.append(b)
        }
        moving.forEach(enqueue)
        let waiting = DueWaiting(input, except: Set(moving.compactMap(\.taskId)), booked: input.blocks)
        var next = 0, madeRoom = Set<UUID>(), pushed = Set<UUID>(), again = [UUID: Int]()
        while next < queue.count {
            let block = queue[next]
            next += 1
            let isPast = pastIDs.contains(block.id)
            // A past block of a waiting, locked or skipped task is not moved (that would schedule it); it goes back to the inbox.
            if isPast, let id = block.taskId, let t = rules.byId[id], t.habitId == nil, !ready(t) {
                backToInbox(block); continue
            }
            if abandoned(block) { backToInbox(block); continue }
            // Q8: a block with focus already done moves exactly the time left (22 of 60 min done → 38 min, never
            // rounded to 40). Only its start aligns to the 5-minute grid. Habits, pinned blocks and blocks with nothing done move whole.
            var need = block.duration
            let task = block.taskId.flatMap { rules.byId[$0] }
            let remainingPart = task.flatMap(TaskParts.remaining)
            let isPartBlock = remainingPart != nil && block.taskId.flatMap({ remainingBlocks[$0] }) == block.id
            if remainingPart == nil || isPartBlock, let left = TimeCredit.remainingSeconds(block: block, task: task, index: credit,
                                                      blocks: original.blocks, milestones: original.milestones) {
                need = Planner.exactRemaining(left)
            }
            let resized = need != block.duration
            // Never before the end of the steps it follows.
            let steps = task.map(before) ?? []
            let after = input.blocks.filter { b in b.completedAt == nil && !b.isDeleted && steps.contains { $0.id == b.taskId } }.map(\.end).max()
            // Nor when one of those steps found no time.
            if steps.contains(where: { missing.contains($0.id) || returnedTasks.contains($0.id) }) { missing.append(block.taskId ?? block.id); continue }
            let gaps = ProtectedWindows.openings(for: block, input: input).compactMap { g -> DateInterval? in
                guard let after, g.start < after else { return g }
                return g.end > after ? DateInterval(start: after, end: g.end) : nil
            }
            let stop = min(task.map { input.hardStop(for: $0) } ?? .distantFuture, automaticLimit(block, input: original))
            let catchingUp = isPast && !pressing(block)
            let booked = catchingUp ? WorkPick.booked(input) : [:]
            func earliest(_ gaps: [DateInterval]) -> Date? {
                gaps.compactMap { g -> Date? in
                    let s = roundUp(g.start)
                    let start = s.addingTimeInterval(need) <= g.end ? s : (g.start.addingTimeInterval(need) <= g.end ? g.start : nil)
                    guard let start, start.addingTimeInterval(need) <= stop else { return nil }
                    if catchingUp {
                        let day = WorkPick.day(start, input)
                        guard booked[day, default: 0] + Int(need / 60) <= min(max(120, limits[day, default: WorkPick.longestDay]), replanCatchUpDay),
                              !input.blocks.contains(where: { !$0.isDeleted && (name($0) == name(block) || session($0) != nil && session($0) == session(block)) && WorkPick.day($0.start, input) == day }) else { return nil }
                    }
                    guard let id = block.taskId else { return start }
                    return habits.allows(id, at: start) ? start : nil
                }.min()
            }
            // Time after the due date is no use: the work is shown as not placed, with ways to make room.
            // Work with a nearer deadline and no time yet keeps the time it needs. An errand gives way to a goal that would
            // otherwise miss this week (or its own date).
            var held = [DateInterval]()
            if !waiting.isEmpty, habits.habit(of: block.taskId) == nil {
                let last = pressing(block) ? due(block) : Date.distantFuture
                held = waiting.held(before: last, goalsOnly: false, around: input.blocks)
                if !loose(block), !held.isEmpty {
                    let limit = pressing(block) ? last : cal.dateInterval(of: .weekOfYear, for: now)?.end ?? workDay.end
                    if earliest(DueWaiting.carve(gaps, held)).map({ $0.addingTimeInterval(need) <= limit }) != true {
                        held = waiting.held(before: last, goalsOnly: true, around: input.blocks)
                    }
                }
            }
            let available = DueWaiting.carve(gaps, held)
            var preferred = available
            if let task, input.preferences.workStyle == .mix, isLong(task) {
                let days = Set(input.blocks.filter { $0.taskId == task.id && !$0.isDeleted }.map { WorkPick.day($0.start, input) })
                let separate = available.filter { !days.contains(WorkPick.day($0.start, input)) }
                if let first = earliest(separate), first.addingTimeInterval(need) <= due(block) { preferred = separate }
            }
            var slot = earliest(preferred).flatMap { pressing(block) && $0.addingTimeInterval(need) > due(block) ? nil : $0 }
            if slot == nil, pressing(block), includePastDays {
                // Work that can wait gives up its time: what has no date near, loose before goals, the latest first.
                let limit = due(block)
                func rank(_ b: Block) -> Int { b.goalId == nil ? 0 : original.goals.first { $0.id == b.goalId }?.priority == .must ? 2 : 1 }
                let flexible = input.blocks.filter { b in
                    guard b.start >= now, b.completedAt == nil, !b.kind.isReservation, !started.contains(b.id), !queued.contains(b.id), !b.isPinned, b.start < limit, due(b) > max(limit, soon),
                          let t = b.taskId.flatMap({ rules.byId[$0] }), t.topThingDay == nil, t.habitId == nil, (t.dependsOn ?? []).isEmpty else { return false }
                    return !steps.contains { $0.id == t.id }
                }.sorted { (rank($0), $1.start, $0.id.uuidString) < (rank($1), $0.start, $1.id.uuidString) }
                let all = input.blocks
                var out = [Block]()
                for b in flexible.prefix(6) {
                    out.append(b)
                    input.blocks.removeAll { $0.id == b.id }
                    let open = ProtectedWindows.openings(for: block, input: input).compactMap { g -> DateInterval? in
                        guard let after, g.start < after else { return g }
                        return g.end > after ? DateInterval(start: after, end: g.end) : nil
                    }
                    guard let s = earliest(DueWaiting.carve(open, held)), s.addingTimeInterval(need) <= limit else { continue }
                    slot = s
                    break
                }
                if let s = slot {
                    // Only what is really in the way moves.
                    let gap = Double(original.preferences.bufferMinutes) * 60
                    for b in out where b.end + gap <= s || b.start >= s.addingTimeInterval(need + gap) { input.blocks.append(b) }
                    for b in out where !input.blocks.contains(where: { $0.id == b.id }) { queued.insert(b.id); queue.append(b); madeRoom.insert(b.id) }
                } else { input.blocks = all }
            }
            guard let start = slot else {
                if madeRoom.contains(block.id) { backToInbox(block); continue }
                if isPast, block.taskId == nil { continue }
                if pressing(block) || stop != .distantFuture { missing.append(block.taskId ?? block.id); continue }
                // No room in the horizon: a past task block goes back to the inbox (habits and unlinked blocks stay).
                if isPast, block.taskId != nil, habits.habit(of: block.taskId) == nil { backToInbox(block) }
                else { missing.append(block.taskId ?? block.id) }
                continue
            }
            habits.record(block.taskId, at: start)
            var moved = block
            moved.start = start
            moved.end = start.addingTimeInterval(need)
            if isPartBlock, let task, let remainingPart,
               SplitPolicy.canSplit(task: task, block: block, blocks: original.blocks, milestones: original.milestones) {
                TaskParts.link(&moved, to: remainingPart, of: task)
            }
            moved.updatedAt = now
            input.blocks.append(moved)
            // A later step still booked before this one ends moves after it.
            if let id = block.taskId {
                let overtaken = input.blocks.filter { b in
                    b.start >= now && b.start < moved.end && !b.isDeleted && !b.isPinned && b.completedAt == nil && (!queued.contains(b.id) || again[b.id, default: 0] < 5)
                        && b.taskId.flatMap { rules.byId[$0]?.dependsOn }?.contains(id) == true
                }
                input.blocks.removeAll { b in overtaken.contains { $0.id == b.id } }
                for b in overtaken {
                    if queued.insert(b.id).inserted {
                        queue.append(b); pushed.insert(b.id)
                    } else if let i = ops.firstIndex(where: { $0.kind == .move && $0.before?.id == b.id }), let old = ops[i].before {
                        // Placed earlier in this plan, before the step it follows moved later: find it a new time.
                        ops.remove(at: i)
                        again[b.id, default: 0] += 1
                        queue.append(old)
                    } else {
                        input.blocks.append(b)
                    }
                }
            }
            let reason = madeRoom.contains(block.id) ? "Makes room for due work" : pushed.contains(block.id) ? "Keeps the order" : isPast ? "Missed " + missedDay(block.start)
                : block.start < now ? "Missed earlier" : "That time no longer works"
            var op = ChangeOp(id: identifier("move \(block.id) \(start)"), kind: .move, before: block, after: moved,
                              reason: resized ? reason + " · " + Self.remainingText(planned: block.minutes, left: Int(need / 60)) : reason)
            if resized { op.resizeAllowed = true }
            ops.append(op)
        }
        // A part created by focus without a calendar block still needs a placement.
        if includePastDays {
            let removed = Set(ops.filter { $0.kind == .remove }.compactMap { $0.before?.id })
            for task in original.tasks where rules.suggestable(task, allowScheduled: true) {
                guard let part = TaskParts.remaining(task),
                      !original.blocks.contains(where: {
                          !$0.isDeleted && $0.completedAt == nil && $0.taskId == task.id &&
                              !removed.contains($0.id) && ($0.subtaskId == nil || $0.subtaskId == part.id)
                      }),
                      !input.blocks.contains(where: { !$0.isDeleted && $0.completedAt == nil && $0.subtaskId == part.id })
                else { continue }
                let gap = FindTime.candidates(for: task, input: input, limit: 1).first?.chunks.first
                guard let gap else { missing.append(task.id); continue }
                let id = identifier("part \(part.id) \(gap.start)")
                var block = Block(id: id, title: task.title, taskId: task.id, goalId: task.goalId,
                                  start: gap.start, end: gap.end, now: now)
                TaskParts.link(&block, to: part, of: task)
                input.blocks.append(block)
                ops.append(.init(id: identifier("add \(id)"), kind: .add, before: nil, after: block, reason: "Schedule remaining part"))
            }
        }
        var seen = Set<UUID>()
        return .init(changeSet: .init(id: identifier("Replan today" + ops.map { $0.id.uuidString }.joined()), source: .rule,
                                      title: "Replan today", ops: ops, createdAt: now),
                     infeasible: missing.filter { seen.insert($0).inserted })
    }
}

/// Rest day: moves the day's movable blocks into the following days' free time (work hours and existing
/// commitments respected, so capacity is never exceeded). Fixed items stay; unplaceable task blocks go back to the inbox.
public enum RestDay {
    /// Fixed on a rest day: pinned, done, started (a session or running now), protected time and habit occurrences.
    public static func isFixed(_ b: Block, input: PlanningInput) -> Bool {
        let started = Set(input.sessions.filter { !$0.isDeleted }.compactMap(\.blockId))
        let habit = b.taskId.map { id in input.tasks.contains { $0.id == id && $0.habitId != nil } } ?? false
        return b.isPinned || b.completedAt != nil || started.contains(b.id) || b.kind == .protected || habit
            || (b.start <= input.now && b.end > input.now)
    }

    /// Proposes the rest-day change set for `day`. Searches the next `horizonDays` days.
    public static func propose(day: Date, input original: PlanningInput, horizonDays: Int = 7, moveFixed: Set<UUID> = [], skipHabits: Bool = false) -> PlanResult {
        let cal = original.calendar
        let start = cal.startOfDay(for: day), next = cal.date(byAdding: .day, value: 1, to: start)!
        var input = original
        input.preferences.restDays = (input.preferences.restDays ?? []).union([start])
        input.interval = .init(start: next, end: cal.date(byAdding: .day, value: max(1, horizonDays) + 1, to: start)!)
        let movable = original.blocks.filter { b in
            !b.isDeleted && b.start >= start && b.start < next && (!isFixed(b, input: original) || (moveFixed.contains(b.id) && b.completedAt == nil && !b.kind.isReservation))
                && (b.taskId == nil || !original.tasks.contains { $0.id == b.taskId && ($0.isDone || $0.isDeleted) })
        }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
        let moving = Set(movable.map(\.id))
        input.blocks.removeAll { moving.contains($0.id) }
        var ops = [ChangeOp](), missing = [UUID]()
        let rules = original.eligibility
        for block in movable {
            // A waiting, locked or skipped task is not moved into another day; its block goes back to the inbox.
            if let id = block.taskId, let t = rules.byId[id], !rules.suggestable(t, allowScheduled: true) {
                ops.append(.init(id: identifier("rest inbox \(block.id)"), kind: .remove, before: block, after: nil, reason: "Back to Unsorted"))
                continue
            }
            var task = original.tasks.first { $0.id == block.taskId } ?? TaskItem(id: block.id, title: block.title, goalId: block.goalId, now: input.now)
            task.estimateMinutes = max(1, Int(ceil(block.duration / 60)))
            task.progress = nil
            task.routine = nil
            let free = FreeTime.intervals(for: block, input: input).filter { $0.duration >= block.duration }
            let inWindow = block.taskId == nil ? nil
                : FindTime.windowFirst(task, input, limit: 1, movingFrom: block.start, earliest: true).first?.chunks.first
            if let slot = inWindow ?? FindTime.ranked(task, input, free: free, limit: 1, movingFrom: block.start, earliest: true).first?.chunks.first {
                var after = block
                after.start = slot.start
                after.end = slot.start.addingTimeInterval(block.duration)
                after.updatedAt = input.now
                input.blocks.append(after)
                ops.append(.init(id: identifier("rest move \(block.id) \(slot.start)"), kind: .move, before: block, after: after, reason: "Rest day"))
            } else if block.taskId != nil {
                ops.append(.init(id: identifier("rest inbox \(block.id)"), kind: .remove, before: block, after: nil, reason: "Back to Unsorted"))
            } else {
                missing.append(block.id)
            }
        }
        var set = ChangeSet(id: identifier("rest \(start.timeIntervalSinceReferenceDate)" + ops.map { $0.id.uuidString }.joined()),
                            source: .rule, title: "Rest day", ops: ops, createdAt: input.now)
        if skipHabits {
            let habitTasks = Set(original.tasks.filter { $0.habitId != nil }.map(\.id))
            for b in original.blocks where !b.isDeleted && b.start >= start && b.start < next && b.completedAt == nil && b.taskId.map(habitTasks.contains) == true {
                set.ops.append(ChangeOp(kind: .remove, before: b, after: nil, reason: "Skip habit"))
            }
            set.skipRestHabits = true
        }
        set.restDay = start
        return .init(changeSet: set, infeasible: missing)
    }
}

extension PlanningInput {
    /// A manual window belongs to this proposal only. Explicit starts may be inside the automatic freeze horizon.
    public func availableToday(from: Date, until: Date) -> PlanningInput? {
        let day = calendar.dateInterval(of: .day, for: now)!
        let start = roundUp5(max(from, now)), end = min(until, day.end)
        guard start < end else { return nil }
        var copy = self
        copy.interval = DateInterval(start: start, end: end)
        copy.preferences.workDays = [calendar.component(.weekday, from: now)]
        copy.preferences.restDays = nil
        copy.preferences.weekdayHours = nil
        // Hours picked by hand for today win over a saved rule.
        copy.preferences.savedRules = nil
        copy.preferences.hours = WorkHours(startMinute: 0, endMinute: 1440)
        copy.preferences.freezeHorizonMinutes = 0
        return copy
    }

    public func manualCapacity(for tasks: [TaskItem]) -> Int {
        var gaps = FreeTime.intervals(input: self)
        for task in tasks where task.habitId == nil && task.routine == nil {
            gaps += ProtectedWindows.gaps(for: task, input: self)
        }
        var end = interval.start, total = 0, count = 0
        for gap in gaps.sorted(by: { $0.start < $1.start }) where gap.end > end {
            if gap.start > end || count == 0 { count += 1 }
            total += Int(gap.end.timeIntervalSince(max(end, gap.start)) / 60)
            end = gap.end
        }
        return total
    }
}
