import Foundation
import DoBearCore

/// Deterministic statistics and rule-based recommendations for the Insights screen.
/// Nothing here learns from usage: every number is recomputed from the stored records.
public enum InsightStats {
    // MARK: Hours

    /// Hours of a finished session, run live or credited by ticking, by the one work-time rule (`TimeCredit.workSeconds`:
    /// no pauses, no Pomodoro breaks). For a "Focus" total use `TimeCredit.focusHours`, which leaves credited time out.
    public static func focusedHours(_ s: FocusSession) -> Double {
        var s = s
        s.credited = nil
        return TimeCredit.workSeconds(s) / 3600
    }

    public struct GoalWeek: Identifiable {
        public let goalId: UUID
        public let weekStart: Date
        public let plannedHours: Double
        public let actualHours: Double
        public var id: String { goalId.uuidString + "\(weekStart.timeIntervalSince1970)" }
    }

    /// Planned block hours vs hours credited to the goal (`Analytics.goalHours`) per goal and week.
    /// `planned` narrows the blocks the plan counts, such as those due so far.
    public static func plannedVsActual(goals: [Goal], tasks: [TaskItem], blocks: [Block], planned due: [Block]? = nil,
                                       sessions: [FocusSession], weeks: [DateInterval]) -> [GoalWeek] {
        var result = [GoalWeek]()
        let spans = Dictionary(grouping: Figures.creditedSpans(blocks: blocks, sessions: sessions, tasks: tasks), by: \.goalId)
        for week in weeks {
            for g in goals {
                let planned = Figures.plannedHours(due ?? blocks, goal: g.id, in: week)
                // Round 2: actual = hours credited to the goal that week (the time rule, same as goal progress).
                let actual = (spans[g.id] ?? []).reduce(0) { $0 + $1.seconds(in: week) } / 3600
                result.append(.init(goalId: g.id, weekStart: week.start, plannedHours: planned, actualHours: actual))
            }
        }
        return result
    }

    // MARK: Focus quality

    public struct HeatCell: Identifiable {
        /// 0 = first weekday of the calendar.
        public let weekday: Int
        public let hour: Int
        public let minutes: Double
        public let score: Double?
        public var id: Int { weekday * 24 + hour }
    }

    /// Focus minutes and average score by weekday and hour since a date.
    public static func focusHeatmap(sessions: [FocusSession], since: Date, until: Date = .distantFuture, calendar: Calendar) -> [HeatCell] {
        var minutes = [Int: Double](), scores = [Int: [Double]]()
        let period = DateInterval(start: since, end: max(since, until))
        // Recommendations also use this helper with credited work. Live charts filter it out first.
        let workSessions = sessions.map { session in
            var s = session
            s.credited = nil
            return s
        }
        TimeCredit.forEachFocusSpan(workSessions, in: period) { s, from, end, work, duration in
            var cursor = from
            let ratio = work / duration
            while cursor < end {
                let hourStart = calendar.dateInterval(of: .hour, for: cursor)!
                let slice = min(end, hourStart.end).timeIntervalSince(cursor)
                let wd = (calendar.component(.weekday, from: cursor) - calendar.firstWeekday + 7) % 7
                let key = wd * 24 + calendar.component(.hour, from: cursor)
                minutes[key, default: 0] += slice * ratio / 60
                if Defaults.showFocusScore, let v = s.score?.score { scores[key, default: []].append(Double(v)) }
                cursor = hourStart.end
            }
        }
        return Set(minutes.keys).sorted().map { key in
            let list = scores[key] ?? []
            return HeatCell(weekday: key / 24, hour: key % 24, minutes: minutes[key] ?? 0,
                            score: list.isEmpty ? nil : list.reduce(0, +) / Double(list.count))
        }
    }

    /// Best contiguous two-hour window by focused minutes weighted by score.
    public static func bestWindow(_ cells: [HeatCell]) -> (startHour: Int, score: Double?)? {
        var byHour = [Int: (m: Double, s: [Double])]()
        for c in cells {
            byHour[c.hour, default: (0, [])].m += c.minutes
            if let s = c.score { byHour[c.hour, default: (0, [])].s.append(s) }
        }
        func weight(_ h: Int) -> Double {
            guard let v = byHour[h] else { return 0 }
            let avg = v.s.isEmpty ? 70 : v.s.reduce(0, +) / Double(v.s.count)
            return v.m * avg / 100
        }
        guard let best = (6..<21).max(by: { weight($0) + weight($0 + 1) < weight($1) + weight($1 + 1) }),
              weight(best) + weight(best + 1) > 0 else { return nil }
        let s = (byHour[best]?.s ?? []) + (byHour[best + 1]?.s ?? [])
        return (best, s.isEmpty ? nil : s.reduce(0, +) / Double(s.count))
    }

    // MARK: Completion and reschedules

    public struct DayRate: Identifiable {
        public let weekday: Int
        public let done: Int
        public let total: Int
        public var id: Int { weekday }
        public var rate: Double { total == 0 ? 0 : Double(done) / Double(total) }
    }

    /// Completion of past blocks by weekday since a date.
    public static func completionByWeekday(blocks: [Block], since: Date, now: Date, calendar: Calendar) -> [DayRate] {
        var done = [Int](repeating: 0, count: 7), total = [Int](repeating: 0, count: 7)
        for b in blocks where b.start >= since && WeeklyReview.countsTowardCompletion(b, now: now) {
            let wd = (calendar.component(.weekday, from: b.start) - calendar.firstWeekday + 7) % 7
            total[wd] += 1
            if b.completedAt != nil { done[wd] += 1 }
        }
        return (0..<7).map { DayRate(weekday: $0, done: done[$0], total: total[$0]) }
    }

    /// Blocks moved at least twice, most-moved first.
    public static func hotspots(blocks: [Block], since: Date) -> [Block] {
        blocks.filter { !$0.isDeleted && $0.end >= since && ($0.moveCount ?? 0) >= 2 }
            .sorted { ($0.moveCount ?? 0, $0.start) > ($1.moveCount ?? 0, $1.start) }
    }

    // MARK: Streaks

    public struct Streak {
        public let current: Int
        public let best: Int
        public let days: Set<Date>
    }

    /// Consecutive days with at least one finished focus session.
    public static func focusStreak(sessions: [FocusSession], today: Date, calendar: Calendar) -> Streak {
        let days = Set(sessions.filter { focusedHours($0) > 0 }.map { calendar.startOfDay(for: $0.start) })
        var best = 0, run = 0, previous: Date?
        for d in days.sorted() {
            run = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == d ? run + 1 : 1
            best = max(best, run); previous = d
        }
        var current = 0
        var cursor = calendar.startOfDay(for: today)
        if !days.contains(cursor) { cursor = calendar.date(byAdding: .day, value: -1, to: cursor)! }
        while days.contains(cursor) { current += 1; cursor = calendar.date(byAdding: .day, value: -1, to: cursor)! }
        return Streak(current: current, best: best, days: days)
    }

    // MARK: Trajectory and forecast

    public struct PacePoint: Identifiable {
        public let date: Date
        public let fraction: Double
        public var id: Double { date.timeIntervalSince1970 }
    }

    public struct Forecast {
        public let actual: [PacePoint]
        /// Straight-line projection of the current pace to the season's end, clamped to 0...1.
        public let projectedAtEnd: Double
        /// Day the goal reaches 100% at the current pace, if that is on or before the season's end.
        public let projectedFinish: Date?
        /// Where the dotted projection line stops: the finish date at 100%, or the season's end below 100%.
        public let projectionEnd: PacePoint
        /// True when the current pace reaches 100% by the season's end (or the goal is already done).
        public var willFinish: Bool { projectedFinish != nil }
        /// Percentage points per week needed from today to reach 100% by the season's end.
        public let neededFractionPerWeek: Double
        /// Units or milestones per week needed from today to finish on time.
        public let neededPerWeek: Double
        public let unit: String
    }

    public static func forecast(goal: Goal, season: Season, milestones: [Milestone], today: Date, calendar: Calendar) -> Forecast {
        let marks = milestones.filter { !$0.isDeleted && $0.goalId == goal.id }
        let start = calendar.startOfDay(for: season.start)
        var points = [PacePoint(date: start, fraction: 0)]
        let progress: Double
        let total: Double, done: Double, unit: String
        if let target = goal.targetValue, target > 0 {
            progress = min(1, max(0, goal.progressValue / target))
            total = target; done = goal.progressValue; unit = goal.unit ?? "units"
        } else {
            // Dated by completion, so renaming or pinning an old milestone doesn't move the line.
            let doneMarks = marks.filter(\.isDone).sorted { ($0.doneDate ?? today) < ($1.doneDate ?? today) }
            for (i, m) in doneMarks.enumerated() {
                guard let date = m.doneDate, date > start, date <= today else { continue }
                points.append(.init(date: date, fraction: Double(i + 1) / Double(max(1, marks.count))))
            }
            progress = Double(doneMarks.count) / Double(max(1, marks.count))
            total = Double(marks.count); done = Double(doneMarks.count); unit = "milestones"
        }
        points.append(.init(date: today, fraction: progress))
        let elapsed = max(1, today.timeIntervalSince(start))
        let length = max(1, season.end.timeIntervalSince(start))
        let projected = min(1, progress / elapsed * length)
        var finish: Date? = nil
        if progress >= 1 {
            finish = min(today, points.last?.date ?? today)
        } else if progress > 0 {
            let at = start.addingTimeInterval(elapsed / progress)
            if at <= season.end { finish = at }
        }
        let end = finish.map { PacePoint(date: max($0, today), fraction: 1) }
            ?? PacePoint(date: max(season.end, today), fraction: projected)
        let weeksLeft = max(1 / 7, season.end.timeIntervalSince(today) / (7 * 86400))
        return Forecast(actual: points, projectedAtEnd: projected, projectedFinish: finish, projectionEnd: end,
                        neededFractionPerWeek: max(0, 1 - progress) / weeksLeft,
                        neededPerWeek: max(0, total - done) / weeksLeft, unit: unit)
    }

    // MARK: Recommendations

    public struct Recommendation: Identifiable {
        public enum Kind { case schedule, protect, move, split, rest }
        public let id = UUID()
        public let kind: Kind
        public let title: String
        public let detail: String
        public let actionTitle: String
        public let goalId: UUID?
        public let changeSet: ChangeSet?
        /// True when the card names a private goal or task: never pass its text to the AI.
        public var touchesPrivate = false
    }

    /// Rule-based "What to do next" cards for the coming seven days. Each action is a reviewable ChangeSet.
    /// `input.interval` should cover the next seven days; `history` the recent past used for patterns.
    /// `log` is the goal log (keep-up check-ins, stretch attempts, outcome scores), so goal kinds get the same status
    /// here as on the goal page and Today.
    public static func recommendations(input: PlanningInput, season: Season?, milestones: [Milestone],
                                       history: DateInterval, limit: Int = 5,
                                       log: [GoalLogEntry] = []) -> [Recommendation] {
        let cal = input.calendar
        var out = [Recommendation]()
        let free = FreeTime.intervals(input: input)
        var used = [DateInterval]()
        func available(_ slot: DateInterval) -> Bool {
            free.contains { $0.start <= slot.start && $0.end >= slot.end } && !used.contains { $0.intersects(slot) && $0.end != slot.start && $0.start != slot.end }
        }
        func label(_ d: Date) -> String { TimeFormat.dayAtTime(d) }
        let rules = input.eligibility
        var suggestedTasks = Set<UUID>(), suggestedGroups = Set<UUID>()
        func isPrivate(goal: UUID?, task: UUID?) -> Bool {
            (goal.flatMap { id in input.goals.first { $0.id == id } }?.isPrivate ?? false)
                || (task.flatMap { rules.byId[$0] }?.isPrivate ?? false)
        }
        func schedule(_ task: TaskItem) -> (ChangeSet, Date)? {
            // Never book the same task twice, nor two members of one either/or group.
            if !task.isPlaceholder {
                guard !suggestedTasks.contains(task.id), task.choiceGroupId.map({ !suggestedGroups.contains($0) }) ?? true else { return nil }
            }
            var probe = input
            probe.blocks += used.map { Block(title: "", start: $0.start, end: $0.end) }
            guard let slot = FindTime.candidates(for: task, input: probe, limit: 1).first, let first = slot.chunks.first else { return nil }
            used += slot.chunks
            if !task.isPlaceholder { suggestedTasks.insert(task.id); if let g = task.choiceGroupId { suggestedGroups.insert(g) } }
            let ops = slot.chunks.map {
                ChangeOp(kind: .add, before: nil, after: Block(title: task.title, taskId: task.isPlaceholder ? nil : task.id, goalId: task.goalId,
                                                              kind: task.isPlaceholder ? .focus : .task, start: $0.start, end: $0.end),
                         reason: slot.reason)
            }
            return (ChangeSet(source: .rule, title: "Schedule \(task.title)", ops: ops), first.start)
        }
        // Shared eligibility: no waiting, locked, skipped, decided either/or, already scheduled or tombstoned work.
        func urgentFirst(_ a: TaskItem, _ b: TaskItem) -> Bool {
            let da = deadline(a, cal), db = deadline(b, cal)
            if da != db { return da < db }
            if let f = TaskRules.finishFirst(a, b) { return f }
            return (a.createdAt, a.id.uuidString) < (b.createdAt, b.id.uuidString)
        }
        let openTasks = rules.suggestions(input.tasks.filter { $0.routine == nil }.sorted(by: urgentFirst))
        var noRoom = false

        // 1. Goals behind pace.
        if let season {
            let week = cal.dateInterval(of: .weekOfYear, for: input.now)!
            // Keep-up goals need a check-in, not time (Today's goal asks cover them); paused goals plan nothing.
            let active: [Goal] = input.goals.filter { g in !g.isDeleted && !g.archived && !g.isCompleted && !g.isSupportArea
                && !g.isPaused && g.goalKind != .keepUp && g.seasonId == season.id }
            var ranked = [(Goal, Trajectory)]()
            for g in active {
                let t = Analytics.trajectory(goal: g, season: season, milestones: milestones, blocks: input.blocks, week: week, today: input.now, calendar: cal, sessions: input.sessions, tasks: input.tasks,
                                             restDays: input.preferences.restDays ?? [], log: log, habits: input.habits)
                if t.status == .behind || t.status == .offTrack { ranked.append((g, t)) }
            }
            ranked.sort { a, b in a.1.progressFraction - a.1.expectedFraction < b.1.progressFraction - b.1.expectedFraction }
            for (goal, t) in ranked {
                // The goal's next task; when it is locked, its first open prerequisite ("unblocks X").
                let candidates = input.tasks.filter { $0.goalId == goal.id && $0.routine == nil
                    && rules.ineligible($0).map { $0 == .locked } ?? true }.sorted(by: urgentFirst)
                let goalHasScheduled = input.tasks.contains { $0.goalId == goal.id && !$0.isDone && rules.isScheduled($0) }
                let next = candidates.lazy.compactMap { rules.actionable($0) }
                    .first { a in !suggestedTasks.contains(a.task.id) && (a.task.choiceGroupId.map { !suggestedGroups.contains($0) } ?? true) }
                // Every real task waiting, locked or booked: only fall back to a generic block when nothing is planned.
                if next == nil && goalHasScheduled && !candidates.isEmpty { continue }
                // A generic "Deep work" block only makes sense for goals measured in time and tasks.
                if next == nil && goal.goalKind != .standard && goal.goalKind != .project { continue }
                let task = next?.task
                    ?? TaskItem(title: "Deep work · \(goal.title)", goalId: goal.id, estimateMinutes: 90, tags: [TaskItem.placeholderTag])
                guard let (cs, start) = schedule(task) else { noRoom = true; continue }
                // nil when the goal is level or ahead on progress and only short on hours: never a negative gap.
                let gap = Analytics.behindText(progress: t.progressFraction, expected: t.expectedFraction).map { $0 + ". " } ?? ""
                let why = next?.unblocks.map { " It unblocks \($0.title)." } ?? ""
                var rec = Recommendation(kind: .schedule, title: "Book time for \(goal.title)",
                                 detail: why.isEmpty ? "\(gap)Free \(label(start))." : "Free \(label(start)).\(why)",
                                 actionTitle: "Schedule", goalId: goal.id, changeSet: cs)
                rec.touchesPrivate = isPrivate(goal: goal.id, task: next?.task.id)
                out.append(rec)
            }
            if noRoom {
                out.append(.init(kind: .rest, title: "No free time this week",
                                 detail: "\(ranked.first?.0.title ?? "A goal") is behind and your next 7 days are full.",
                                 actionTitle: "", goalId: nil, changeSet: nil))
            }
        }

        // Blocks a rule may move: not pinned, not protected, not today's Top Thing, not a waiting/locked task's.
        func ruleMovable(_ b: Block) -> Bool {
            guard !b.isDeleted, !b.isPinned, b.completedAt == nil, !b.kind.isReservation else { return false }
            guard let id = b.taskId, let t = rules.byId[id] else { return true }
            if let top = t.topThingDay, cal.isDate(top, inSameDayAs: b.start) { return false }
            return rules.suggestable(t, allowScheduled: true)
        }

        // 2. Overbooked days: move the latest movable block to the lightest day.
        var day = cal.startOfDay(for: input.now)
        while day < input.interval.end {
            let over = Analytics.capacity(day: day, input: input).overbookedMinutes
            if over >= 30,
               let block = input.blocks.filter({ ruleMovable($0) && $0.start > input.now
                    && cal.isDate($0.start, inSameDayAs: day) }).max(by: { $0.start < $1.start }) {
                let length = block.duration
                if let slot = free.first(where: { !cal.isDate($0.start, inSameDayAs: day) && $0.duration >= length
                        && available(.init(start: $0.start, duration: length)) }) {
                    let target = DateInterval(start: slot.start, duration: length)
                    used.append(target)
                    var moved = block; moved.start = target.start; moved.end = target.end
                    var rec = Recommendation(kind: .move, title: "\(TimeFormat.weekday(day, wide: true)) is \(TimeFormat.duration(minutes: over)) over",
                                     detail: "Move \(block.title) to \(label(target.start)).",
                                     actionTitle: "Move block", goalId: block.goalId,
                                     changeSet: ChangeSet(source: .rule, title: "Move \(block.title)",
                                                          ops: [.init(kind: .move, before: block, after: moved, reason: "Overbooked")]))
                    rec.touchesPrivate = isPrivate(goal: block.goalId, task: block.taskId)
                    out.append(rec)
                }
            }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }

        // 3. Protect the best focus window on remaining workdays.
        let cells = focusHeatmap(sessions: input.sessions.filter { history.includes($0.start) }, since: history.start, calendar: cal)
        if let best = bestWindow(cells) {
            var ops = [ChangeOp]()
            var d = cal.startOfDay(for: input.now)
            while d < input.interval.end, ops.count < 5 {
                let wd = cal.component(.weekday, from: d)
                if input.preferences.workDays.contains(wd), !input.preferences.isRestDay(d, calendar: cal), let start = cal.date(bySettingHour: best.startHour, minute: 0, second: 0, of: d), start > input.now {
                    let slot = DateInterval(start: start, duration: 2 * 3600)
                    let protected = input.blocks.contains { !$0.isDeleted && $0.kind == .protected && $0.start < slot.end && $0.end > slot.start }
                    if !protected && available(slot) {
                        used.append(slot)
                        ops.append(.init(kind: .add, before: nil, after: Block(title: "Protected focus", kind: .protected, start: slot.start, end: slot.end),
                                         reason: "You focus best then"))
                    }
                }
                d = cal.date(byAdding: .day, value: 1, to: d)!
            }
            if !ops.isEmpty {
                let h = best.startHour
                out.append(.init(kind: .protect, title: "Protect \(TimeFormat.hourRange(h, h + 2))",
                                 detail: "You focus best then. Holds it on \(ops.count) day\(ops.count == 1 ? "" : "s").",
                                 actionTitle: "Protect time", goalId: nil,
                                 changeSet: ChangeSet(source: .rule, title: "Protect focus time", ops: ops)))
            }
        }

        // 4. Reschedule hotspots: give a repeatedly moved block a steady slot in the peak window.
        for block in hotspots(blocks: input.blocks.filter { ruleMovable($0) && $0.start > input.now }, since: input.now).prefix(1) {
            let probe = TaskItem(title: block.title, goalId: block.goalId, estimateMinutes: block.minutes)
            var p = input; p.blocks = input.blocks.filter { $0.id != block.id } + used.map { Block(title: "", start: $0.start, end: $0.end) }
            guard let slot = FindTime.candidates(for: probe, input: p, limit: 1).first, let first = slot.chunks.first,
                  first.duration >= block.duration else { continue }
            used.append(first)
            var moved = block; moved.start = first.start; moved.end = first.start.addingTimeInterval(block.duration); moved.isPinned = true
            var rec = Recommendation(kind: .split, title: "Fix a time for \(block.title)",
                             detail: "Moved \(block.moveCount ?? 0) times. Free \(label(first.start)).",
                             actionTitle: "Pin", goalId: block.goalId,
                             changeSet: ChangeSet(source: .rule, title: "Pin \(block.title)", ops: [.init(kind: .move, before: block, after: moved, reason: "Moved often")]))
            rec.touchesPrivate = isPrivate(goal: block.goalId, task: block.taskId)
            out.append(rec)
        }

        // 5. Overdue tasks.
        for task in openTasks.filter({ deadline($0, cal) < input.now }).prefix(1) {
            guard let (cs, start) = schedule(task) else { continue }
            var rec = Recommendation(kind: .schedule, title: "Finish \(task.title)", detail: "Overdue. Free \(label(start)).",
                             actionTitle: "Schedule", goalId: task.goalId, changeSet: cs)
            rec.touchesPrivate = isPrivate(goal: task.goalId, task: task.id)
            out.append(rec)
        }

        func early(_ d: Date) -> Bool { cal.component(.hour, from: d) < 12 }
        // 6. Draining goals: put the next draining task in the peak window.
        let energy = Analytics.energyCounts(tasks: input.tasks)
        for goal in input.goals where !goal.isDeleted && !goal.archived && !goal.isCompleted {
            guard let e = energy[goal.id], e.draining > e.energizing, e.draining >= 2,
                  let task = openTasks.first(where: { $0.goalId == goal.id && $0.energy == .draining }),
                  let (cs, start) = schedule(task) else { continue }
            var rec = Recommendation(kind: .rest, title: early(start) ? "Do \(task.title) in the morning" : "Book \(task.title)",
                             detail: "Free \(label(start)).",
                             actionTitle: "Schedule", goalId: goal.id, changeSet: cs)
            rec.touchesPrivate = isPrivate(goal: goal.id, task: task.id)
            out.append(rec)
            break
        }
        return Array(out.prefix(limit))
    }
}

extension TaskItem {
    static let placeholderTag = "insights-placeholder"
    var isPlaceholder: Bool { tags.contains(TaskItem.placeholderTag) }
}
