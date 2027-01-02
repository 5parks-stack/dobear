import Foundation
import DoBearCore

/// Daily totals in elapsed minutes. Overbooked minutes are planned work that doesn’t fit (see `Analytics.capacity`).
public struct Capacity {
    public let freeMinutes, plannedMinutes, doneMinutes, overbookedMinutes: Int
}

/// Goal progress and block hours during the requested reporting week.
public struct Trajectory {
    public let progressFraction, expectedFraction, plannedHours, doneHours: Double
    public internal(set) var status: GoalStatus
    public var reason: String {
        // The words follow the status: a goal inside the "On track" band says so instead of "6% behind plan".
        if let headline { return headline }
        return status == .onPace && !isDone ? label : Analytics.paceText(progress: progressFraction, expected: expectedFraction)
    }
    public mutating func stabilise(after previous: GoalStatus) {
        guard !isDone, labelOverride == nil, (showsPace || budgetUsed || pacedByMilestones), status != .notStarted, previous != .notStarted else { return }
        status = Analytics.status(progress: progressFraction, expected: expectedFraction, pace: pace,
                                  weekElapsed: 0, previousStatus: previous).status
    }
    public let explanation: String
    /// Done ÷ planned goal hours this week; nil when nothing is planned (round 7a).
    public var pace: Double? = nil
    /// Pace qualifier on top of the main status (round 7a).
    public var qualifier: Qualifier? = nil
    /// Total done hours for the goal (hours measure; completed blocks plus focus time outside them).
    public var totalHours: Double = 0
    /// The goal is completed (`Goal.completedAt`): shows "Done", never behind.
    public var isDone = false
    public enum Qualifier: Sendable, Equatable { case catchingUp, slipping }
    // Goal kinds (see GoalKindRules).
    /// Replaces the status word: "Awaiting result", "Hit · 82%", "Paused", "Wrapped up".
    public var labelOverride: String? = nil
    /// The kind's one-line headline: "Ready 62% · 18 days", "3 shipped · 4h of 5h this week". nil for standard goals.
    public var headline: String? = nil
    /// Show the "Pace" marker (standard goals and outcomes still preparing).
    public var showsPace = true
    /// Outcome resolved as missed.
    public var missed = false
    /// Outcome: topic readiness 0...1 and the recent practice-score average (percent), when known.
    public var readiness: Double? = nil
    public var mockAverage: Double? = nil
    /// Project: the total hours budget is used up.
    public var budgetUsed = false
    /// Project with dated milestones: progress and pace compare the milestones done with those due by now.
    public var pacedByMilestones = false
    /// Where the season pace marker goes; nil when the status doesn't come from that pace. A goal with habits is judged
    /// by how often they were done, so a marker beside "At risk" would contradict it.
    public var paceMarker: Double? { showsPace || pacedByMilestones ? expectedFraction : nil }
    /// The goal's status comes from its habits; `headline` says how often they were done.
    public var pacedByHabits = false
    /// The headline for a page that shows the week's hours somewhere else; nil when the headline is only those hours.
    public var pageHeadline: String? { headlineRepeatsHours ? headlineWithoutHours : headline }
    var headlineRepeatsHours = false
    var headlineWithoutHours: String? = nil
    /// Keep-up goals: the latest check-in is either inside the goal's range or not, so the label says that.
    public var judgedByRange = false
    /// Behind or At risk, by the status every screen shows.
    public var isBehind: Bool { !isDone && labelOverride == nil && (status == .behind || status == .offTrack) }
    /// "is 12% behind plan" after a goal's title, or its own status when it isn't judged by the season's pace.
    public var sentence: String {
        showsPace || pacedByMilestones ? "is " + Analytics.paceText(progress: progressFraction, expected: expectedFraction, inSentence: true)
            : "is " + label.prefix(1).lowercased() + label.dropFirst()
    }
    /// "Behind, gaining", "On track, losing ground", or the plain status.
    public var label: String {
        if let labelOverride { return labelOverride }
        if isDone { return "Done" }
        if judgedByRange && status != .notStarted { return status == .onPace || status == .ahead ? "In range" : "Out of range" }
        let base = status.word
        switch qualifier {
        case .catchingUp: return base + ", gaining"
        case .slipping: return base + ", losing ground"
        case nil: return base
        }
    }
    /// Percentage points ahead (+) or behind (−) the season pace.
    public var gapPoints: Int { Analytics.paceGap(progress: progressFraction, expected: expectedFraction) }

    /// The goal Today asks you to review ("Review the plan for …"): the one furthest below its expected pace, among
    /// goals whose status is Behind or At risk. A goal a point under the curve on day one is still on track, and a
    /// paused, done, awaiting-result or not-started goal is never flagged.
    public static func needingReview<ID>(_ items: [(ID, Trajectory)]) -> (ID, Trajectory)? {
        items.filter { !$0.1.isDone && ($0.1.status == .behind || $0.1.status == .offTrack) && $0.1.progressFraction < $0.1.expectedFraction }
            .min { ($0.1.progressFraction - $0.1.expectedFraction) < ($1.1.progressFraction - $1.1.expectedFraction) }
    }
}

/// Structured counts and display copy for a review.
public struct Insight {
    public enum Kind { case moved, overbooked, completion, overdue }
    public let kind: Kind
    public let text: String
    public let recordID: UUID?
    public let values: [Int]
}

/// Season statistics; heatmap rows begin on the season's first local day.
public struct Recap {
    public let focusedHours, beforeNoonPercent: Double
    public let averageScore: Double?
    public let minutesByHour: [Double]
    public let bestStreak: Int
    public let heatmap: [[Double]]
    public let minutesByGoal: [UUID: Double]
    public let topInsight: String
}

/// Offline planning statistics. Intervals and counts ignore deleted records.
public enum Analytics {
    /// Measures available, occupied, completed and conflicting minutes across the work day that starts on
    /// `day`'s calendar date. Normally the calendar day; with overnight hours and
    /// `lateHoursCountForPreviousDay` on, shifted by the spill so tonight's after-midnight hours count for today
    /// and not again tomorrow.
    ///
    /// Overbooked = planned work that doesn't fit: minutes that clash with another block or an event, plus work outside
    /// the work hours that the day's free time couldn't take. An early gym session or evening reading on a day with
    /// room is not over; habits and routines outside work hours never are, and nor is work on a day without work hours.
    public static func capacity(day: Date, input: PlanningInput) -> Capacity {
        let range = input.preferences.workDay(for: day, calendar: input.calendar)
        var snapshot = input
        snapshot.interval = range
        snapshot.now = range.start
        snapshot.preferences.freezeHorizonMinutes = 0
        let blocks = input.blocks.filter { !$0.isDeleted && $0.end > $0.start && $0.end > range.start && $0.start < range.end }
        func seconds(_ block: Block) -> Double { overlap(range,.init(start: block.start,end: block.end)) }
        let planned = blocks.reduce(0) { $0 + seconds($1) }
        let done = blocks.filter { $0.completedAt != nil }.reduce(0) { $0 + seconds($1) }
        let free = FreeTime.intervals(input: snapshot).reduce(0) { $0 + $1.duration }
        func clipped(_ list: [Block]) -> [DateInterval] { list.map { .init(start: max($0.start, range.start), end: min($0.end, range.end)) } }
        func total(_ list: [DateInterval], outside cover: [DateInterval]) -> Double {
            Figures.union(list).reduce(0) { $0 + Figures.pieces(of: $1, outside: cover).reduce(0) { $0 + $1.duration } }
        }
        let work = blocks.filter { !$0.kind.isReservation }
        let events = Figures.union(input.events.filter { $0.occupiesTime && $0.end > $0.start }.map { .init(start: $0.start, end: $0.end) })
        let clash = work.reduce(0) { $0 + seconds($1) } - total(clipped(work), outside: events)
        snapshot.blocks = []
        snapshot.events = []
        let hours = FreeTime.intervals(input: snapshot)
        let habits = Set(input.tasks.filter { $0.habitId != nil }.map(\.id))
        let movable = work.filter { $0.kind != .routine && !($0.taskId.map(habits.contains) ?? false) }
        let outside = hours.isEmpty ? 0 : total(clipped(movable), outside: Figures.union(events + hours))
        return .init(freeMinutes: Int(free/60), plannedMinutes: Int(planned/60), doneMinutes: Int(done/60),
                     overbookedMinutes: Int((max(0, clash) + max(0, outside - free))/60))
    }

    /// Compares progress (by the goal's measure) to the elapsed part of the goal's window (its own start/end inside
    /// the season, or the season), then qualifies the status with this week's pace.
    /// - Milestones: sum of the weights of done milestones (`MilestoneRules`).
    /// - Count: `progressValue / targetValue`, the count the goal shows ("39 of 60 nights" is 65%). Until something is
    ///   counted, milestone (or task) progress stands in, so ticking them still moves a goal nobody counts by hand.
    /// - Hours: completed goal blocks plus focus-session work time outside completed goal blocks, counted once
    ///   (Pomodoro sessions count work phases only), divided by `targetHours`.
    public static func trajectory(goal: Goal, season: Season, milestones: [Milestone], blocks: [Block],
                                  week: DateInterval, today: Date, calendar: Calendar = AppCalendar.current,
                                  sessions: [FocusSession] = [], tasks: [TaskItem] = [], restDays: Set<Date> = [],
                                  log: [GoalLogEntry] = [], habits: [Habit] = []) -> Trajectory {
        var result = measuredTrajectory(goal: goal, season: season, milestones: milestones, blocks: blocks,
                                        week: week, today: today, calendar: calendar, sessions: sessions,
                                        tasks: tasks, restDays: restDays, log: log)
        if goal.goalKind == .standard && !result.isDone {
            let routines = habits.filter { !$0.isDeleted && !$0.archived && $0.goalId == goal.id }
            if !routines.isEmpty {
                let anchor = calendar.startOfDay(for: today)
                var hits = [0, 0], due = [0, 0]
                for raw in routines {
                    let auto = HabitStats.autoValues(habit: raw, goals: [goal], tasks: tasks, blocks: blocks, sessions: sessions, calendar: calendar)
                    let first = HabitStats.firstDay(raw, auto: auto, calendar: calendar)
                    let h = HabitStats.withRest(raw, restDays, calendar: calendar)
                    for w in 0...1 {
                        var met = 0, required = 0, skips = 0
                        for offset in 1...7 {
                            let day = calendar.date(byAdding: .day, value: -(offset + 7 * w), to: anchor)!
                            guard day >= first, HabitStats.isDue(h, on: day, calendar: calendar) else { continue }
                            if h.skips.contains(day) { skips += 1; continue }
                            required += 1
                            if HabitStats.isMet(h, value: HabitStats.value(h, on: day, auto: auto)) { met += 1 }
                        }
                        if h.schedule == .timesPerWeek { required = min(required, max(0, h.timesPerWeek - skips)) }
                        hits[w] += min(required, met)
                        due[w] += required
                    }
                }
                let n = due.reduce(0, +), done = hits.reduce(0, +)
                if n > 0 {
                    let ratio = Double(done) / Double(n)
                    result.status = status(progress: ratio, expected: 1, pace: nil, weekElapsed: 0).status
                    if result.status != .onPace && (hits[0] == due[0] || hits[1] == due[1]) {
                        result.status = .behind
                        result.labelOverride = "Slipping"
                    }
                    result.headline = "Done \(done) of \(n) times in 2 weeks"
                    result.pacedByHabits = true
                    result.showsPace = false
                    return result
                }
            }
        }
        // A future plan alone says nothing about pace. Preserve explicit lifecycle labels and logged work.
        if result.expectedFraction > 0 && (goal.goalKind == .standard || goal.goalKind == .project)
            && milestones.contains(where: { !$0.isDeleted && $0.goalId == goal.id && $0.dueDate != nil }) { return result }
        guard !result.isDone, result.labelOverride == nil, result.progressFraction == 0, goal.progressValue <= 0,
              !blocks.contains(where: { !$0.isDeleted && $0.goalId == goal.id && $0.end > $0.start && $0.end <= today }),
              !tasks.contains(where: { !$0.isDeleted && $0.goalId == goal.id && $0.isDone && $0.skippedFor == nil }),
              !habits.contains(where: { !$0.isDeleted && $0.goalId == goal.id && $0.completions.values.contains { $0 > 0 } }),
              !log.contains(where: { !$0.isDeleted && $0.goalId == goal.id && $0.date <= today })
        else { return result }
        result.status = .notStarted
        result.qualifier = nil
        return result
    }

    /// The records as they stood at `asOf`: later ticks undone, later blocks and sessions left out.
    /// Partly done shares and typed counts carry no date, so they stay as they are.
    static func rewound(milestones: [Milestone], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession], to asOf: Date)
        -> (milestones: [Milestone], tasks: [TaskItem], blocks: [Block], sessions: [FocusSession]) {
        let past = rewindMemo.value(Records(blocks: blocks, sessions: sessions, tasks: tasks, asOf: asOf)) {
            Records(blocks: blocks.filter { $0.end <= asOf }.map { b in
                var b = b
                if let c = b.completedAt, c > asOf { b.completedAt = nil }
                return b
            }, sessions: sessions.filter { ($0.end ?? $0.start) <= asOf }, tasks: tasks.map { t in
                var t = t
                if let c = t.completedAt, c > asOf { t.completedAt = nil }
                return t
            })
        }
        return (milestones.map { m in
            var m = m
            if (m.doneDate ?? .distantPast) > asOf { m.isDone = false }
            return m
        }, past.tasks, past.blocks, past.sessions)
    }
    private static let rewindMemo = RecentAnswers<Records, Records>(limit: 1)

    private static func measuredTrajectory(goal: Goal, season: Season, milestones: [Milestone], blocks: [Block],
                                            week: DateInterval, today: Date, calendar: Calendar, sessions: [FocusSession],
                                            tasks: [TaskItem], restDays: Set<Date>, log: [GoalLogEntry]) -> Trajectory {
        if goal.goalKind != .standard {
            return GoalKindRules.trajectory(goal: goal, season: season, milestones: milestones, blocks: blocks, week: week,
                                            today: today, calendar: calendar, sessions: sessions, tasks: tasks, log: log)
        }
        // Progress as of `asOf` (nil = now). Earlier dates rewind ticks, done milestones, blocks and sessions after them;
        // counts typed by hand can't be rewound, so they are kept (that never makes an old gap look smaller).
        func progressAt(_ asOf: Date?) -> (progress: Double, total: Double) {
            let past = asOf.map { rewound(milestones: milestones, tasks: tasks, blocks: blocks, sessions: sessions, to: $0) }
                ?? (milestones: milestones, tasks: tasks, blocks: blocks, sessions: sessions)
            let marks = past.milestones.filter { !$0.isDeleted && $0.goalId == goal.id }
            let goalTasks = past.tasks.filter { !$0.isDeleted && $0.goalId == goal.id && $0.skippedFor == nil }
            let allTasks = past.tasks, liveBlocks = past.blocks, liveSessions = past.sessions
            // A goal with no milestones measures by its tasks, so checking tasks off moves progress.
            // Partly done tasks earn partial credit here (a task's share, not a whole task). The count measure gets no
            // partial credit: it counts finished units (`progressValue`). Hours come from time spent, not task progress.
            let byMilestones = marks.isEmpty && !goalTasks.isEmpty
                ? goalTasks.reduce(0) { $0 + (1 - TaskRules.remainingFraction($1)) } / Double(goalTasks.count)
                : MilestoneRules.progress(marks)
            let total = goalHours(goal: goal.id, blocks: liveBlocks, sessions: liveSessions, tasks: allTasks)
            let raw: Double
            switch goal.measure {
            case .milestones: raw = byMilestones
            case .count: raw = goal.progressValue > 0 ? goal.targetValue.flatMap { $0 > 0 ? goal.progressValue / $0 : nil } ?? byMilestones : byMilestones
            case .hours: raw = goal.targetHours.flatMap { $0 > 0 ? total / $0 : nil } ?? byMilestones
            }
            return (min(1, max(0, raw)), total)
        }
        let (progress, total) = progressAt(nil)
        let windowStart = max(season.start, goal.startDate ?? season.start)
        let windowEnd = min(season.end, goal.endDate ?? season.end)
        let (start, end) = windowEnd > windowStart ? (windowStart, windowEnd) : (season.start, season.end)
        func days(_ date: Date) -> Int {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: date)).day ?? 0
        }
        // Rest days are neutral: they count neither as elapsed nor as available days.
        let rests = restDays.map { calendar.startOfDay(for: $0) }.filter { $0 >= calendar.startOfDay(for: start) && $0 < end }
        let marks = milestones.filter { !$0.isDeleted && $0.goalId == goal.id }
        // Expected progress is measured the way progress is: milestone dates only pace a goal whose progress is its
        // milestones. A count or hours goal goes by the share of its time gone.
        let byMarks: Bool = switch goal.measure {
        case .milestones: true
        case .count: goal.progressValue <= 0 || (goal.targetValue ?? 0) <= 0
        case .hours: (goal.targetHours ?? 0) <= 0
        }
        func expectedAt(_ day: Date) -> Double {
            let restElapsed = rests.filter { $0 <= calendar.startOfDay(for: day) }.count
            let elapsed = day < calendar.startOfDay(for: start) ? 0
                : min(1, max(0, Double(days(day) + 1 - restElapsed) / Double(max(1, days(end) - rests.count))))
            guard byMarks, marks.contains(where: { $0.dueDate != nil }) else { return elapsed }
            // The season is over: everything was due.
            return day >= end ? 1 : MilestoneRules.expected(marks, on: day, elapsed: elapsed, calendar: calendar)
        }
        let expected = expectedAt(today)
        // Q22: the gap a week ago, so "catching up" only shows when the gap really shrank.
        // To the minute, so goals asked about one after another look back at the same moment.
        let weekAgo = Date(timeIntervalSinceReferenceDate: (today.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 - 7 * 86_400)
        let previousGap: Double? = weekAgo >= calendar.startOfDay(for: start) && progress - expected < -0.10
            ? progressAt(weekAgo).progress - expectedAt(weekAgo) : nil
        let planned = Figures.plannedHours(blocks, goal: goal.id, in: week)
        let done = goalHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks, in: week)
        let weekElapsed = week.duration > 0 ? min(1, max(0, today.timeIntervalSince(week.start) / week.duration)) : 0
        // Sessions still to come this week can close the gap, so only missed time counts as losing ground.
        let toCome = today < week.end ? Figures.plannedHours(blocks, goal: goal.id, in: .init(start: max(today, week.start), end: week.end)) : 0
        let state = status(progress: progress, expected: expected, pace: planned > 0 ? (done + toCome) / planned : nil, weekElapsed: weekElapsed,
                           previousGap: previousGap)
        var t = Trajectory(progressFraction: progress, expectedFraction: expected, plannedHours: planned, doneHours: done,
                           status: state.status, explanation: explanation(progress: progress, expected: expected, done: done, planned: planned))
        t.pace = planned > 0 ? done / planned : nil
        t.qualifier = state.qualifier
        t.totalHours = total
        if goal.isCompleted {
            t = Trajectory(progressFraction: 1, expectedFraction: expected, plannedHours: planned, doneHours: done,
                           status: .onPace, explanation: "Done.")
            t.pace = planned > 0 ? done / planned : nil
            t.totalHours = total
            t.isDone = true
        }
        return t
    }

    /// Main status from progress vs. elapsed, plus a qualifier:
    /// - behind/at risk → "catching up" only when the gap to expected pace shrank since a week ago (`previousGap`,
    ///   progress − expected then). No earlier reading, or a gap that held or grew, means no qualifier (Q22).
    /// - on track with pace < 0.5 after half the week → slipping.
    public static func status(progress: Double, expected: Double, pace: Double?, weekElapsed: Double,
                              previousGap: Double? = nil, previousStatus: GoalStatus? = nil) -> (status: GoalStatus, qualifier: Trajectory.Qualifier?) {
        let gap = progress - expected
        let ahead = previousStatus == nil || previousStatus == .ahead ? gap > 0.10 : gap >= 0.12 - 1e-10
        let paceFloor = previousStatus == .behind || previousStatus == .offTrack ? -0.08 : -0.10
        let behind = previousStatus == .offTrack ? -0.23 : -0.25
        let status: GoalStatus = ahead ? .ahead : gap >= paceFloor - 1e-10 ? .onPace : gap >= behind - 1e-10 ? .behind : .offTrack
        var qualifier: Trajectory.Qualifier?
        if status == .behind || status == .offTrack {
            if let previousGap, gap > previousGap + 0.005 { qualifier = .catchingUp }
        } else if let pace, status == .onPace && pace < 0.5 && weekElapsed > 0.5 {
            qualifier = .slipping
        }
        return (status, qualifier)
    }

    /// One number for pace, rounded to a whole percent: "12% behind plan", "On plan" or "10% ahead of plan".
    /// `inSentence` lowers the first letter ("Physics is on plan").
    public static func paceText(progress: Double, expected: Double, inSentence: Bool = false) -> String {
        let gap = paceGap(progress: progress, expected: expected)
        if gap == 0 { return inSentence ? "on plan" : "On plan" }
        return gap < 0 ? "\(-gap)% behind plan" : "\(gap)% ahead of plan"
    }

    /// "12% behind plan", or nil when the goal is level or ahead, so no caller can print a negative gap.
    public static func behindText(progress: Double, expected: Double) -> String? {
        paceGap(progress: progress, expected: expected) < 0 ? paceText(progress: progress, expected: expected) : nil
    }

    /// Whole percentage points ahead (+) or behind (−): the difference between the two percentages as shown, so
    /// "65%" against "Plan 62%" is always 3%.
    public static func paceGap(progress: Double, expected: Double) -> Int { Percent.whole(progress) - Percent.whole(expected) }

    /// "12% behind plan. 6 h of 8 h done this week."
    public static func explanation(progress: Double, expected: Double, done: Double, planned: Double) -> String {
        paceText(progress: progress, expected: expected) + ". "
            + (planned > 0 ? TimeFormat.progress(doneHours: done, plannedHours: planned) + (done > planned ? "." : " done this week.") : "Nothing planned this week.")
    }

    /// Hours credited to a goal (Round 2 time rule, see `TimeCredit`). With `tasks`, each live task of the goal credits
    /// its allocated time when done (ticked or auto-done), its focused time while open, and nothing before any work; its
    /// blocks and sessions are counted only through it, so several blocks or sessions never double count.
    /// Blocks and sessions not linked to a live task count too, and overlapping time counts once: see
    /// `Figures.creditedSpans`. Always pass every block, session and task: leaving some out changes what overlaps.
    public static func goalHours(goal: UUID, blocks: [Block], sessions: [FocusSession], tasks: [TaskItem] = [],
                                 in range: DateInterval? = nil) -> Double {
        creditedHours(goal: goal, blocks: blocks, sessions: sessions, tasks: tasks, in: range)
    }

    /// Credited hours for one goal, or for all work when `goal` is nil (weekly review "done").
    public static func creditedHours(goal: UUID?, blocks: [Block], sessions: [FocusSession], tasks: [TaskItem],
                                     in range: DateInterval? = nil) -> Double {
        creditedHours(goal: goal, blocks: blocks, sessions: sessions, tasks: tasks, ranges: [range])[0]
    }

    /// The same, for several ranges at once (nil = all time): the records are read once, not once per range.
    public static func creditedHours(goal: UUID?, blocks: [Block], sessions: [FocusSession], tasks: [TaskItem],
                                     ranges: [DateInterval?]) -> [Double] {
        let spans = Figures.creditedSpans(blocks: blocks, sessions: sessions, tasks: tasks).filter { goal == nil || $0.goalId == goal }
        return ranges.map { range in spans.reduce(0) { $0 + $1.seconds(in: range) } / 3600 }
    }

    /// Scores classified nonprivate activity when duration and coverage thresholds are met.
    public static func focusScore(spans: [ActivitySpan]) -> FocusScore {
        var on = 0.0, off = 0.0, idle = 0.0, unknown = 0.0
        var good = [String: Double](), bad = [String: Double]()
        for span in spans where span.seconds > 0 {
            let name = span.appName ?? span.bundleId
            switch span.category {
            case .onPlan: on += span.seconds; if let name { good[name, default: 0] += span.seconds }
            case .offPlan: off += span.seconds; if let name { bad[name, default: 0] += span.seconds }
            case .idle: idle += span.seconds
            case .neutral: unknown += span.seconds
            case .privateApp: break
            }
        }
        func top(_ apps: [String: Double]) -> [String] {
            apps.keys.sorted { apps[$0] == apps[$1] ? $0 < $1 : apps[$0]! > apps[$1]! }.prefix(3).map { $0 }
        }
        let classified = on + off + idle
        let score = Defaults.showFocusScore && classified >= 600 && classified >= 0.6*(classified+unknown) ? Int((100*on/classified).rounded()) : nil
        return .init(score: score,onPlanSeconds: on,offPlanSeconds: off,idleSeconds: idle,unknownSeconds: unknown,onPlanApps: top(good),offPlanApps: top(bad))
    }

    /// The manual deep-work window configured by the user.
    public static func peakHours(preferences: PlannerPreferences) -> WorkHours {
        .init(startMinute: preferences.deepWorkStartMinute, endMinute: preferences.deepWorkEndMinute)
    }

    /// Counts explicit task energy labels by goal.
    public static func energyCounts(tasks: [TaskItem]) -> [UUID: (energizing: Int, draining: Int)] {
        var result = [UUID: (energizing: Int, draining: Int)]()
        for t in tasks where !t.isDeleted {
            guard let id = t.goalId else { continue }
            if t.energy == .draining { result[id,default:(0,0)].draining += 1 }
            if t.energy == .energizing { result[id,default:(0,0)].energizing += 1 }
        }
        return result
    }

    /// Summarizes scheduling and completion evidence from the reporting interval.
    public static func insights(input: PlanningInput, moveCounts: [UUID: Int] = [:]) -> [Insight] {
        var result = [Insight]()
        let cal = input.calendar
        let blocks = input.blocks.filter { !$0.isDeleted && $0.start >= input.interval.start && $0.start < input.interval.end }
        for goal in input.goals where !goal.isDeleted {
            let n = blocks.filter { $0.goalId == goal.id }.reduce(0) { $0 + (moveCounts[$1.id] ?? 0) }
            if n > 0 { result.append(.init(kind:.moved,text:"\(goal.title)’s blocks moved \(n) time\(n == 1 ? "" : "s") this week.",recordID:goal.id,values:[n])) }
        }
        var day = cal.startOfDay(for: input.interval.start)
        while day < input.interval.end {
            let n = capacity(day:day,input:input).overbookedMinutes
            if n > 0 { result.append(.init(kind:.overbooked,text:"\(cal.weekdaySymbols[cal.component(.weekday,from:day)-1]) is \(TimeFormat.duration(minutes: n)) over.",recordID:nil,values:[n])) }
            day = clock(1440,day:day,calendar:cal)
        }
        let past = blocks.filter { WeeklyReview.countsTowardCompletion($0, now: input.now) }
        func rate(_ group: [Block]) -> Int? { WeeklyReview.completion(group, now: input.now).fraction.map(Percent.whole) }
        if let morning = rate(past.filter { cal.component(.hour,from:$0.start)<12 }),
           let late = rate(past.filter { cal.component(.hour,from:$0.start)>=15 }) {
            result.append(.init(kind:.completion,text:completionText(morning: morning, late: late),recordID:nil,values:[morning,late]))
        }
        // Overdue as everywhere else (due before today), and never habits or work still planned for today.
        let today = input.preferences.anchorDay(containing: input.now, calendar: cal)
        let planned = WeeklyReview.plannedLaterToday(input.blocks, now: input.now, calendar: cal)
        for t in input.tasks where !t.isDeleted && !t.isDone && t.habitId == nil && !planned.contains(t.id)
            && TaskRules.isOverdue(t, workDay: today, calendar: cal) {
            result.append(.init(kind:.overdue,text:"\(t.title) is overdue.",recordID:t.id,values:[]))
        }
        return result
    }

    /// Says which part of the day goes better, and "twice as many" only when it is true.
    static func completionText(morning: Int, late: Int) -> String {
        if morning == late { return "You finish as much in the morning as in the afternoon." }
        let afternoon = "after " + TimeFormat.hourLabel(15)
        let (high, low, when) = morning > late ? (morning, late, "in the morning than " + afternoon) : (late, morning, afternoon + " than in the morning")
        let twice = low > 0 && high >= 2 * low
        return twice ? "You finish at least twice as often " + when.replacingOccurrences(of: " than ", with: " as ") + "."
            : "You finish more of your blocks " + when + "."
    }

    /// Season recap. Focus figures count real focus (`TimeCredit.workSeconds`), spread evenly over each session;
    /// hours by goal are the goal page's season hours (`GoalPage.seasonHours`), blocks and tasks included.
    public static func recap(season: Season, sessions: [FocusSession], goals seasonGoals: [Goal] = [], blocks: [Block] = [],
                             tasks: [TaskItem] = [], calendar: Calendar = AppCalendar.current) -> Recap {
        let first = calendar.startOfDay(for: season.start)
        // One row for each week of the season, the same count as "Week 4 of 4".
        let days = (calendar.dateComponents([.day], from: first, to: calendar.startOfDay(for: season.lastDay)).day ?? 0) + 1
        var hours = Array(repeating:0.0,count:24), heat = Array(repeating:Array(repeating:0.0,count:7),count:max(1, (days + 6) / 7))
        var scores = [Int]()
        let span = DateInterval(start: season.start, end: max(season.start, season.end))
        TimeCredit.forEachFocusSpan(sessions, in: span) { s, from, stop, work, duration in
            var cursor = from
            let fraction = work / duration
            if Defaults.showFocusScore, let score = s.score?.score { scores.append(score) }
            while cursor < stop {
                let next = min(stop,calendar.dateInterval(of:.hour,for:cursor)!.end)
                let minutes = next.timeIntervalSince(cursor)*fraction/60
                hours[calendar.component(.hour,from:cursor)] += minutes
                let day = calendar.startOfDay(for:cursor), index = calendar.dateComponents([.day],from:first,to:day).day ?? -1
                if (0..<heat.count * 7).contains(index) { heat[index/7][index%7] += minutes }
                cursor = next
            }
        }
        let best = InsightStats.focusStreak(sessions: sessions.filter { $0.credited != true && span.includes($0.start) },
                                            today: season.lastDay, calendar: calendar).best
        // A goal known only by its sessions counts over the whole season.
        let listed = Dictionary(seasonGoals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let spans = Figures.creditedSpans(blocks: blocks, sessions: sessions, tasks: tasks)
        var goals = [UUID: Double]()
        for id in Set(listed.keys).union(sessions.compactMap(\.goalId)) {
            let window = listed[id].map { GoalPage.window(goal: $0, season: season, calendar: calendar) } ?? span
            goals[id] = spans.reduce(0) { $0 + ($1.goalId == id ? $1.seconds(in: window) : 0) } / 60
        }
        let total = hours.reduce(0,+), morning = total > 0 ? 100*hours.prefix(12).reduce(0,+)/total : 0
        let caption = "Focus by time of day"
        return .init(focusedHours:TimeCredit.focusHours(sessions, in: span),beforeNoonPercent:morning,averageScore:scores.isEmpty ? nil : Double(scores.reduce(0,+))/Double(scores.count),
                     minutesByHour:hours,bestStreak:best,heatmap:heat,minutesByGoal:goals,topInsight:caption)
    }
}
