import Foundation
import DoBearCore

// Goal kinds: status, readiness, revision planning, after-exam clean-up and study efficiency. Pure and deterministic
// (AI-off parity); callers pass the clock. Standard goals never reach this file (see `Analytics.trajectory`).

// MARK: - Readiness (outcome topics)

/// Topic confidence with a gentle fade, and the goal's readiness. Derived, never stored.
public enum Readiness {
    /// A topic loses one point of confidence for every this many days without revision (never below 1).
    public static let fadeDays = 14
    /// Readiness the status curve expects by the start of the taper: every topic at 4 of 5.
    public static let goal = 0.75

    /// The last time a topic was worked on: rated by hand, a linked task finished, or a focus session on a linked task.
    public static func lastTouched(_ m: Milestone, tasks: [TaskItem], sessions: [FocusSession]) -> Date? {
        let linked = tasks.filter { !$0.isDeleted && $0.milestoneId == m.id }
        let ids = Set(linked.map(\.id))
        let done = linked.compactMap(\.completedAt).max()
        let focused = sessions.filter { !$0.isDeleted && $0.taskId.map(ids.contains) == true }.compactMap(\.end).max()
        return [m.lastReviewedAt, done, focused].compactMap { $0 }.max()
    }

    public static func effective(_ m: Milestone, lastTouched: Date?, now: Date, calendar: Calendar = AppCalendar.current) -> Int? {
        m.confidence.map { min(5, max(1, $0)) }
    }

    public static func needsCheck(_ m: Milestone, lastTouched: Date?, now: Date, calendar: Calendar) -> Bool {
        guard m.confidence != nil, let last = lastTouched else { return false }
        return (calendar.dateComponents([.day], from: calendar.startOfDay(for: last), to: calendar.startOfDay(for: now)).day ?? 0) >= fadeDays
    }

    /// Weighted readiness 0...1 over the topics (unrated topics count as 1 of 5). nil when there are no topics.
    public static func value(topics: [Milestone], tasks: [TaskItem], sessions: [FocusSession], now: Date,
                             calendar: Calendar = AppCalendar.current) -> Double? {
        let live = topics.filter { !$0.isDeleted }
        guard !live.isEmpty else { return nil }
        let weights = MilestoneRules.effectiveWeights(live)
        let total = live.reduce(0) { $0 + (weights[$1.id] ?? 0) }
        func score(_ m: Milestone) -> Double {
            let e = effective(m, lastTouched: lastTouched(m, tasks: tasks, sessions: sessions), now: now, calendar: calendar) ?? 1
            return Double(e - 1) / 4
        }
        guard total > 0 else { return live.reduce(0) { $0 + score($1) } / Double(live.count) }
        return live.reduce(0) { $0 + score($1) * (weights[$1.id] ?? 0) } / total
    }

    /// Practice scores (percent) for a goal, oldest first.
    public static func scores(goal: UUID, log: [GoalLogEntry]) -> [GoalLogEntry] {
        log.filter { !$0.isDeleted && $0.goalId == goal && $0.kind == .score && $0.value != nil }.sorted { $0.date < $1.date }
    }

    /// The average of the latest three scores when at least two were logged in the last 30 days; else nil.
    public static func mockAverage(goal: UUID, log: [GoalLogEntry], now: Date) -> Double? {
        let all = scores(goal: goal, log: log)
        let recent = all.filter { $0.date >= now.addingTimeInterval(-30 * 86400) && $0.date <= now.addingTimeInterval(86400) }
        guard recent.count >= 2 else { return nil }
        let last = recent.suffix(3).compactMap(\.value)
        return last.reduce(0, +) / Double(last.count)
    }
}

// MARK: - Status per kind

public enum GoalKindRules {
    /// Status and headline for a non-standard goal. Same `Trajectory` shape as standard goals, so every screen
    /// (goal page, list, Insights, coach) reads it the same way.
    public static func trajectory(goal: Goal, season: Season, milestones: [Milestone], blocks: [Block],
                                  week: DateInterval, today: Date, calendar: Calendar, sessions: [FocusSession],
                                  tasks: [TaskItem], log: [GoalLogEntry]) -> Trajectory {
        let (planned, done) = weekHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks, week: week)
        let total = Analytics.goalHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks)
        var t: Trajectory
        switch goal.goalKind {
        case .standard, .outcome:
            t = outcome(goal: goal, season: season, milestones: milestones, tasks: tasks, sessions: sessions, log: log,
                        today: today, calendar: calendar, planned: planned, done: done)
        case .project:
            t = project(goal: goal, season: season, milestones: milestones, blocks: blocks, sessions: sessions, tasks: tasks,
                        log: log, today: today, calendar: calendar, planned: planned, done: done, total: total)
        case .stretch:
            t = stretch(goal: goal, milestones: milestones, log: log, today: today, planned: planned, done: done)
        case .keepUp:
            t = keepUp(goal: goal, log: log, planned: planned, done: done)
        }
        t.totalHours = total
        t.pace = planned > 0 ? done / planned : nil
        if goal.isPaused && !t.isDone {
            t = Trajectory(progressFraction: t.progressFraction, expectedFraction: t.progressFraction, plannedHours: planned,
                           doneHours: done, status: .notStarted, explanation: "Paused.")
            t.labelOverride = "Paused"
            t.headline = "Paused"
            t.totalHours = total
            t.showsPace = false
        } else if goal.isCompleted && !t.isDone {
            t = Trajectory(progressFraction: 1, expectedFraction: 1, plannedHours: planned, doneHours: done, status: .onPace,
                           explanation: "Done.")
            t.isDone = true
            t.labelOverride = "Finished"
            t.headline = t.labelOverride
            t.totalHours = total
            t.showsPace = false
        }
        return t
    }

    static func weekHours(goal: UUID, blocks: [Block], sessions: [FocusSession], tasks: [TaskItem], week: DateInterval) -> (Double, Double) {
        (Figures.plannedHours(blocks, goal: goal, in: week), Analytics.goalHours(goal: goal, blocks: blocks, sessions: sessions, tasks: tasks, in: week))
    }

    public enum WeeklyAmount: Equatable, Sendable { case hours(Double), attempts(Double) }

    /// Set when the goal's progress is this week's share of a weekly amount, so it starts again every week: a project
    /// with weekly hours but no budget or dated milestones, or a stretch goal with a weekly target and no steps.
    public static func weeklyAmount(goal: Goal, milestones: [Milestone]) -> WeeklyAmount? {
        let marks = milestones.filter { !$0.isDeleted && $0.goalId == goal.id }
        switch goal.goalKind {
        case .project:
            guard let hours = goal.weeklyHours, hours > 0, (goal.targetHours ?? 0) <= 0, !marks.contains(where: { $0.dueDate != nil }) else { return nil }
            return .hours(hours)
        case .stretch:
            guard let target = goal.targetValue, target > 0, marks.isEmpty else { return nil }
            return .attempts(target)
        case .standard, .outcome, .keepUp: return nil
        }
    }

    static func days(_ a: Date, _ b: Date, _ cal: Calendar) -> Int {
        cal.dateComponents([.day], from: cal.startOfDay(for: a), to: cal.startOfDay(for: b)).day ?? 0
    }

    static func shortDay(_ d: Date) -> String { TimeFormat.date(d) }

    static func dayWord(_ n: Int) -> String { n == 0 ? "today" : n == 1 ? "1 day" : "\(n) days" }

    // Outcome: readiness (or recent practice scores) against a curve that reaches the aim by the start of the taper.
    static func outcome(goal: Goal, season: Season, milestones: [Milestone], tasks: [TaskItem], sessions: [FocusSession],
                        log: [GoalLogEntry], today: Date, calendar cal: Calendar, planned: Double, done: Double) -> Trajectory {
        let phase = OutcomeTimeline.phase(goal: goal, milestones: milestones, now: today, calendar: cal)
        if phase == .resolved, let r = goal.result {
            var t = Trajectory(progressFraction: 1, expectedFraction: 1, plannedHours: planned, doneHours: done,
                               status: .onPace, explanation: "Result logged.")
            t.isDone = true
            t.missed = r.hit == false
            t.labelOverride = r.noResult == true ? "No result" : r.verdict + (r.text.isEmpty ? "" : ", " + r.text)
            let aims = [goal.targetText.map { "Target " + $0 }, goal.prediction.map { "expected " + $0 }].compactMap { $0 }
            t.headline = aims.isEmpty ? "Result logged " + shortDay(r.date) : aims.joined(separator: ", ")
            t.showsPace = false
            return t
        }
        if phase == .awaitingResult {
            var t = Trajectory(progressFraction: 1, expectedFraction: 1, plannedHours: planned, doneHours: done,
                               status: .notStarted, explanation: "Waiting for the result.")
            t.labelOverride = "Awaiting result"
            t.headline = "Exams done" + (goal.resultDue.map { ". Result due " + shortDay($0) } ?? "")
            t.showsPace = false
            return t
        }
        let topics = OutcomeTimeline.topics(goal: goal.id, milestones: milestones)
        let ready = Readiness.value(topics: topics, tasks: tasks, sessions: sessions, now: today, calendar: cal)
        let mocks = Readiness.mockAverage(goal: goal.id, log: log, now: today)
        let target = ScoreText.parse(goal.targetText ?? "").percent
        let start = cal.startOfDay(for: goal.startDate ?? min(goal.createdAt, today))
        let event = OutcomeTimeline.nextEvent(goal: goal, milestones: milestones, now: today, calendar: cal)
        let end = event ?? (goal.endDate ?? season.end)
        var taper = cal.date(byAdding: .day, value: -2, to: cal.startOfDay(for: end))!
        if taper <= start { taper = max(cal.date(byAdding: .day, value: 1, to: start)!, cal.startOfDay(for: end)) }
        let elapsed = taper > start ? min(1, max(0, today.timeIntervalSince(start) / taper.timeIntervalSince(start))) : 1
        let progress: Double, expected: Double, head: String
        if let mocks {
            let aim = max(1, target ?? 100)
            progress = min(1, max(0, mocks / aim))
            expected = elapsed * elapsed
            head = "Mocks " + ScoreText.percentText(mocks) + (target.map { " of " + ScoreText.percentText($0) } ?? "")
        } else {
            progress = ready ?? 0
            expected = Readiness.goal * elapsed * elapsed
            head = ready == nil ? "No topics yet" : "Ready " + ScoreText.percentText((ready ?? 0) * 100)
        }
        let started = ready.map { $0 > 0 } ?? false || mocks != nil || done > 0
        let state: GoalStatus = started ? Analytics.status(progress: progress, expected: expected, pace: nil, weekElapsed: 0).status : .notStarted
        let left = event.map { days(today, $0, cal) }
        let untouched = topics.filter { $0.confidence == nil && Readiness.lastTouched($0, tasks: tasks, sessions: sessions) == nil }.count
        // One reason only, the most useful: what is untouched, then what needs a check, then the readiness itself.
        var reason = head
        if today >= start.addingTimeInterval(end.timeIntervalSince(start) / 2), untouched > 0 {
            reason = "\(untouched) topic" + (untouched == 1 ? "" : "s") + " not started"
        } else if let stale = topics.first(where: { Readiness.needsCheck($0, lastTouched: Readiness.lastTouched($0, tasks: tasks, sessions: sessions), now: today, calendar: cal) }) {
            reason = "\(stale.title) needs a check"
        }
        var t = Trajectory(progressFraction: progress, expectedFraction: expected, plannedHours: planned, doneHours: done,
                           status: state, explanation: reason + (left.map { ", " + dayWord($0) + " to go." } ?? "."))
        t.headline = reason
        t.readiness = ready
        t.mockAverage = mocks
        return t
    }

    // Project: hours against the weekly budget (3-week rolling), never "behind" for growing scope.
    static func project(goal: Goal, season: Season, milestones: [Milestone], blocks: [Block], sessions: [FocusSession],
                        tasks: [TaskItem], log: [GoalLogEntry], today: Date, calendar cal: Calendar,
                        planned: Double, done: Double, total: Double) -> Trajectory {
        let shipped = log.filter { !$0.isDeleted && $0.goalId == goal.id && $0.kind == .shipped }.count
        let weekly = goal.weeklyHours ?? 0
        let ageDays = max(1, days(goal.startDate ?? goal.createdAt, today, cal) + 1)
        let span = Double(min(21, ageDays))
        let recent = Analytics.goalHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks,
                                         in: DateInterval(start: today.addingTimeInterval(-span * 86400), end: .distantFuture))  // with blocks ticked before their time
        let status: GoalStatus
        if weekly > 0 {
            let ratio = recent / (weekly * span / 7)
            status = recent == 0 && ageDays < 7 ? .notStarted : ratio >= 1.25 ? .ahead : ratio >= 0.85 ? .onPace : ratio >= 0.5 ? .behind : .offTrack
        } else {
            status = total > 0 ? .onPace : .notStarted
        }
        let budget = goal.targetHours ?? 0
        let progress = budget > 0 ? min(1, total / budget) : weekly > 0 ? min(1, done / weekly) : 0
        var parts = [String]()
        if shipped > 0 { parts.append("\(shipped) shipped") }
        let hours = (weekly > 0 ? TimeFormat.progress(doneHours: done, plannedHours: weekly) + (done > weekly ? "" : " this week") : "\(TimeFormat.duration(hours: done)) this week")
        parts.append(hours)
        if budget > 0 && total >= budget { parts.append("budget used") }
        let dated = milestones.filter { !$0.isDeleted && $0.goalId == goal.id && $0.dueDate != nil }
        // Judged on the dated milestones, by weight, like any goal. One due today isn't late yet.
        let due = dated.filter { cal.startOfDay(for: $0.dueDate!) < cal.startOfDay(for: today) }
        let weights = MilestoneRules.effectiveWeights(milestones.filter { $0.goalId == goal.id })
        let whole = dated.reduce(0) { $0 + (weights[$1.id] ?? 0) }
        func share(_ list: [Milestone]) -> Double {
            whole > 0 ? list.reduce(0) { $0 + (weights[$1.id] ?? 0) } / whole : Double(list.count) / Double(max(1, dated.count))
        }
        let actual = dated.isEmpty ? progress : share(dated.filter(\.isDone))
        let target = dated.isEmpty ? progress : share(due)
        // Without dated milestones the status goes by the last three weeks, so say what they came to.
        if weekly > 0 && dated.isEmpty && ageDays > 7 {
            parts.append("\(TimeFormat.duration(hours: recent)) of \(TimeFormat.duration(hours: weekly * span / 7)) in \(ageDays >= 21 ? "3 weeks" : "\(ageDays) days")")
        }
        if !due.isEmpty { parts.insert("\(due.filter(\.isDone).count) of \(due.count) " + (due.count == 1 ? "milestone due by now is done" : "milestones due by now are done"), at: 0) }
        let band = dated.isEmpty ? status : Analytics.status(progress: actual, expected: target, pace: nil, weekElapsed: 0).status
        var t = Trajectory(progressFraction: actual, expectedFraction: target, plannedHours: planned, doneHours: done,
                           status: band, explanation: parts.joined(separator: ", ") + ".")
        t.headline = parts.joined(separator: ", ")
        t.headlineRepeatsHours = true
        let rest = parts.filter { $0 != hours }
        t.headlineWithoutHours = rest.isEmpty ? nil : rest.joined(separator: ", ")
        t.pacedByMilestones = !dated.isEmpty
        t.showsPace = false
        t.budgetUsed = budget > 0 && total >= budget
        return t
    }

    // Stretch: attempts per week; the ladder shows how far you've climbed.
    static func stretch(goal: Goal, milestones: [Milestone], log: [GoalLogEntry], today: Date, planned: Double, done: Double) -> Trajectory {
        let attempts = log.filter { !$0.isDeleted && $0.goalId == goal.id && $0.kind == .attempt }
        let week = attempts.filter { $0.date > today.addingTimeInterval(-7 * 86400) && $0.date <= today.addingTimeInterval(86400) }.count
        let fortnight = attempts.filter { $0.date > today.addingTimeInterval(-14 * 86400) }.count
        let steps = MilestoneRules.ordered(milestones, goal: goal.id)
        let climbed = steps.filter(\.isDone).count
        let target = goal.targetValue ?? 0
        let status: GoalStatus
        if attempts.isEmpty { status = .notStarted }
        else if target > 0 { let r = Double(week) / target; status = r >= 1 ? .onPace : r >= 0.5 ? .behind : .offTrack }
        else { status = fortnight > 0 ? .onPace : .behind }
        let progress = steps.isEmpty ? (target > 0 ? min(1, Double(week) / target) : 0) : Double(climbed) / Double(steps.count)
        var parts = ["\(attempts.count) attempt\(attempts.count == 1 ? "" : "s")"]
        if !steps.isEmpty { parts.append("step \(min(steps.count, climbed + 1)) of \(steps.count)") }
        if target > 0 { parts.append("\(week) of \(Int(target)) this week") }
        var t = Trajectory(progressFraction: progress, expectedFraction: progress, plannedHours: planned, doneHours: done,
                           status: status, explanation: parts.joined(separator: ", ") + ".")
        t.headline = parts.joined(separator: ", ")
        t.showsPace = false
        return t
    }

    /// True when `v` is inside the goal's band (an open end always passes).
    public static func inBand(_ v: Double, goal: Goal) -> Bool {
        // Typed the wrong way round ("8 to 7"), it is still the same range.
        if let a = goal.bandMin, let b = goal.bandMax { return v >= min(a, b) && v <= max(a, b) }
        return (goal.bandMin.map { v >= $0 } ?? true) && (goal.bandMax.map { v <= $0 } ?? true)
    }

    /// Check-ins for a keep-up goal, oldest first.
    public static func checkIns(goal: UUID, log: [GoalLogEntry]) -> [GoalLogEntry] {
        log.filter { !$0.isDeleted && $0.goalId == goal && $0.kind == .checkIn && $0.value != nil }.sorted { $0.date < $1.date }
    }

    // Keep-up: the latest check-in against the band; two misses in a row is at risk.
    static func keepUp(goal: Goal, log: [GoalLogEntry], planned: Double, done: Double) -> Trajectory {
        let checks = checkIns(goal: goal.id, log: log)
        let last8 = checks.suffix(8)
        let inside = last8.filter { inBand($0.value!, goal: goal) }.count
        let status: GoalStatus
        if let last = checks.last {
            if inBand(last.value!, goal: goal) { status = .onPace }
            else if checks.count >= 2, !inBand(checks[checks.count - 2].value!, goal: goal) { status = .offTrack }
            else { status = .behind }
        } else { status = .notStarted }
        let progress = last8.isEmpty ? 0 : Double(inside) / Double(last8.count)
        let unit = goal.unit.map { " " + $0 } ?? ""
        let head = checks.last.map { "Latest " + number($0.value!) + unit + ", in range \(inside) of \(last8.count)" } ?? "No check-ins yet"
        var t = Trajectory(progressFraction: progress, expectedFraction: progress, plannedHours: planned, doneHours: done,
                           status: status, explanation: head + ".")
        t.headline = head
        t.showsPace = false
        t.judgedByRange = goal.bandMin != nil || goal.bandMax != nil
        return t
    }

    public static func number(_ v: Double) -> String { Amount.text(v) }

    // MARK: Prompts

    /// Outcome: "Got your result?" is due once the result-due date (or a week after the last exam) has passed,
    /// until dismissed. After six more weeks the ask offers "No result" as well.
    public static func resultAskDue(goal: Goal, milestones: [Milestone], now: Date, calendar: Calendar = AppCalendar.current) -> Bool {
        guard goal.goalKind == .outcome, goal.result == nil, goal.resultAskDismissedAt == nil,
              OutcomeTimeline.phase(goal: goal, milestones: milestones, now: now, calendar: calendar) == .awaitingResult,
              let last = OutcomeTimeline.lastEvent(goal: goal, milestones: milestones) else { return false }
        let due = goal.resultDue ?? calendar.date(byAdding: .day, value: 7, to: last)!
        return now >= calendar.startOfDay(for: due)
    }

    /// Project: no focus or completed work for three weeks (and the goal is older than that) → offer pause / wrap up.
    public static func projectStalled(goal: Goal, blocks: [Block], sessions: [FocusSession], tasks: [TaskItem], now: Date) -> Bool {
        guard goal.goalKind == .project, !goal.isPaused, !goal.isCompleted,
              (goal.startDate ?? goal.createdAt) < now.addingTimeInterval(-21 * 86400) else { return false }
        let recent = Analytics.goalHours(goal: goal.id, blocks: blocks, sessions: sessions, tasks: tasks,
                                         in: DateInterval(start: now.addingTimeInterval(-21 * 86400), end: .distantFuture))
        return recent == 0
    }

    /// Project: a milestone added more than a week after the project started counts as discovered.
    public static func isDiscovered(goal: Goal, now: Date) -> Bool {
        goal.goalKind == .project && now > (goal.startDate ?? goal.createdAt).addingTimeInterval(7 * 86400)
    }

    /// Stretch: the average of (expected − actual) discomfort over attempts that recorded both; positive = easier
    /// than feared. nil when none did.
    public static func discomfortGap(goal: UUID, log: [GoalLogEntry]) -> Double? {
        let pairs = log.filter { !$0.isDeleted && $0.goalId == goal && $0.kind == .attempt }
            .compactMap { e -> Double? in guard let b = e.before, let a = e.after else { return nil }; return Double(b - a) }
        return pairs.isEmpty ? nil : pairs.reduce(0, +) / Double(pairs.count)
    }
}

// MARK: - Revision plan (outcome)

/// Turns an outcome goal's topics into ordinary revision tasks with due dates before the exam. The normal planner
/// schedules them like any other task. Always shown for review before anything is created.
public enum RevisionPlanner {
    /// Spaced revisits after a topic's first session (days).
    public static let spacing = [0, 1, 3, 7, 14]

    public struct Draft: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var title: String
        public var milestoneId: UUID?
        public var minutes: Int
        public var due: Date
        public var reason: String
        public init(id: UUID = UUID(), title: String, milestoneId: UUID?, minutes: Int, due: Date, reason: String) {
            self.id = id; self.title = title; self.milestoneId = milestoneId; self.minutes = minutes; self.due = due; self.reason = reason
        }
    }

    /// Drafts for the next exam: weakest, heaviest topics get more sessions, revisits are spaced (+1, +3, +7, +14 days),
    /// the last two days are a past paper and a light final review, and nothing is due on exam day. The budget is the
    /// goal's weekly hours (5 when unset) up to the taper; open tasks already linked to a topic count towards it.
    public static func propose(goal: Goal, milestones: [Milestone], tasks: [TaskItem], sessions: [FocusSession],
                               now: Date, calendar cal: Calendar = AppCalendar.current, sessionMinutes: Int = 60) -> [Draft] {
        guard goal.goalKind == .outcome,
              let event = OutcomeTimeline.nextEvent(goal: goal, milestones: milestones, now: now, calendar: cal) else { return [] }
        let today = cal.startOfDay(for: now)
        let eventDay = cal.startOfDay(for: event)
        let taper = cal.date(byAdding: .day, value: -2, to: eventDay)!
        let lastStudy = cal.date(byAdding: .day, value: -1, to: taper)!
        let openTitles = Set(tasks.filter { !$0.isDeleted && !$0.isDone && $0.goalId == goal.id }.map { $0.title.lowercased() })
        var out = [Draft]()

        let topics = OutcomeTimeline.topics(goal: goal.id, milestones: milestones)
        if lastStudy >= today, !topics.isEmpty {
            let days = (cal.dateComponents([.day], from: today, to: lastStudy).day ?? 0) + 1
            let budget = Double(max(1, Int(((goal.weeklyHours ?? 5) * 60 * Double(days) / 7).rounded())))
            let weights = MilestoneRules.effectiveWeights(topics)
            func eff(_ m: Milestone) -> Int {
                Readiness.effective(m, lastTouched: Readiness.lastTouched(m, tasks: tasks, sessions: sessions), now: now, calendar: cal) ?? 1
            }
            let scored = topics.map { m -> (m: Milestone, p: Double, e: Int) in
                let e = eff(m)
                return (m, max(1, weights[m.id] ?? 1) * Double(6 - e), e)
            }
            .sorted { ($0.p, $1.m.order) > ($1.p, $0.m.order) }
            let sum = scored.reduce(0) { $0 + $1.p }
            let stride = max(0, days / 2) / max(1, scored.count)
            for (rank, item) in scored.enumerated() {
                let open = tasks.filter { !$0.isDeleted && !$0.isDone && $0.milestoneId == item.m.id }
                let openMinutes = open.reduce(0) { $0 + TaskRules.remainingMinutes($1) }
                let share = sum > 0 ? budget * item.p / sum : 0
                var count = Int(((share - Double(openMinutes)) / Double(sessionMinutes)).rounded())
                count = min(spacing.count, max(0, count))
                if count == 0 && open.isEmpty && item.e <= 3 { count = 1 }
                guard count > 0 else { continue }
                let first = cal.date(byAdding: .day, value: min(days - 1, rank * stride), to: today)!
                var lastDue = first
                for k in 0..<count {
                    var due = cal.date(byAdding: .day, value: spacing[k], to: first)!
                    if due > lastStudy { due = lastStudy }
                    if k > 0 && due <= lastDue && lastDue < lastStudy { due = cal.date(byAdding: .day, value: 1, to: lastDue)! }
                    lastDue = due
                    let title = k == 0 ? "Revise \(item.m.title)" : "Revisit \(item.m.title) · \(k + 1)"
                    guard !openTitles.contains(title.lowercased()) else { continue }
                    let why = item.m.confidence == nil ? "unrated" : "rated \(item.e) of 5"
                    out.append(Draft(title: title, milestoneId: item.m.id, minutes: sessionMinutes, due: due,
                                     reason: k == 0 ? why : "revisit \(k + 1) of \(count)"))
                }
            }
        }
        // Taper: a past paper two days out, a light review the day before. Nothing on exam day.
        let pastPaper = "Past paper · \(goal.title)", review = "Final review · \(goal.title)"
        if taper >= today && !openTitles.contains(pastPaper.lowercased()) {
            out.append(Draft(title: pastPaper, milestoneId: nil, minutes: 90, due: taper, reason: "under exam conditions"))
        }
        let dayBefore = cal.date(byAdding: .day, value: -1, to: eventDay)!
        if dayBefore >= today && !openTitles.contains(review.lowercased()) {
            out.append(Draft(title: review, milestoneId: nil, minutes: 45, due: dayBefore, reason: "light, no new material"))
        }
        return out.sorted { ($0.due, $0.title) < ($1.due, $1.title) }
    }

    /// Ordinary tasks from accepted drafts.
    public static func tasks(_ drafts: [Draft], goal: Goal, now: Date) -> [TaskItem] {
        drafts.map { d in
            TaskItem(title: d.title, goalId: goal.id, milestoneId: d.milestoneId, estimateMinutes: d.minutes, dueDate: d.due, now: now)
        }
    }
}

// MARK: - After the exam (outcome)

/// What the one-time clean-up prompt offers once an outcome goal's exams are over. Nothing happens without a tick.
public struct OutcomeCleanup: Equatable, Sendable {
    /// Future, not-done task blocks for the goal.
    public var futureBlocks: [UUID]
    /// Open tasks under the goal (not habit tasks).
    public var openTasks: [UUID]
    /// Future protected windows scoped to the goal.
    public var protectedWindows: [UUID]
    /// Habits linked to the goal.
    public var habits: [UUID]
    public var isEmpty: Bool { futureBlocks.isEmpty && openTasks.isEmpty && protectedWindows.isEmpty && habits.isEmpty }

    public static func plan(goal: Goal, data: AppData, now: Date) -> OutcomeCleanup {
        let goalTasks = Set(data.tasks.filter { !$0.isDeleted && $0.goalId == goal.id }.map(\.id))
        let future = data.blocks.filter { !$0.isDeleted && $0.completedAt == nil && $0.start >= now }
        return OutcomeCleanup(
            futureBlocks: future.filter { !$0.kind.isReservation && ($0.goalId == goal.id || $0.taskId.map(goalTasks.contains) == true) }.map(\.id),
            openTasks: data.tasks.filter { !$0.isDeleted && !$0.isDone && $0.goalId == goal.id && $0.habitId == nil }.map(\.id),
            protectedWindows: future.filter { $0.kind == .protected && $0.protectedGoalId == goal.id }.map(\.id),
            habits: (data.habits ?? []).filter { !$0.isDeleted && !$0.archived && $0.goalId == goal.id }.map(\.id))
    }

    /// Applies the ticked parts and marks the prompt answered. Tasks and blocks are tombstoned (undoable as one step).
    public static func apply(_ plan: OutcomeCleanup, goal: UUID, removeBlocks: Bool, deleteTasks: Bool,
                             releaseWindows: Bool, archiveHabits: Bool, to d: inout AppData, now: Date) {
        var blockIds = Set<UUID>()
        if removeBlocks { blockIds.formUnion(plan.futureBlocks) }
        if releaseWindows {
            blockIds.formUnion(plan.protectedWindows)
            if var rules = d.protectedRules {
                for i in rules.indices where !rules[i].isDeleted && rules[i].protectedGoalId == goal {
                    rules[i].deletedAt = now
                    rules[i].updatedAt = now
                }
                d.protectedRules = rules
            }
        }
        let taskIds = deleteTasks ? Set(plan.openTasks) : []
        for i in d.blocks.indices where blockIds.contains(d.blocks[i].id) || (d.blocks[i].taskId.map(taskIds.contains) == true
                                                                             && d.blocks[i].completedAt == nil && d.blocks[i].start >= now) {
            d.blocks[i].deletedAt = now; d.blocks[i].updatedAt = now
        }
        for i in d.tasks.indices where taskIds.contains(d.tasks[i].id) { d.tasks[i].deletedAt = now; d.tasks[i].updatedAt = now }
        if archiveHabits, var habits = d.habits {
            for i in habits.indices where plan.habits.contains(habits[i].id) { habits[i].archived = true; habits[i].updatedAt = now }
            d.habits = habits
        }
        if let i = d.goals.firstIndex(where: { $0.id == goal }) { d.goals[i].cleanupHandledAt = now; d.goals[i].updatedAt = now }
    }
}

// MARK: - Study efficiency (outcome)

/// Active vs passive study hours and how practice scores moved per hour. Shown only with enough data; says
/// "went with", never "caused".
public struct StudyEfficiency: Equatable, Sendable {
    public var activeHours: Double
    public var passiveHours: Double
    public var untaggedHours: Double
    public var taggedSessions: Int
    public var scoreCount: Int
    /// Points of score change per study hour between consecutive scores, in active-heavy and passive-heavy stretches.
    public var perHourActive: Double?
    public var perHourPassive: Double?
    public static let minScores = 3
    public static let minTagged = 10
    public var hasEnoughData: Bool { scoreCount >= Self.minScores && taggedSessions >= Self.minTagged }

    public static func compute(goal: UUID, sessions: [FocusSession], tasks: [TaskItem], log: [GoalLogEntry]) -> StudyEfficiency {
        let taskGoal = Dictionary(tasks.map { ($0.id, $0.goalId) }, uniquingKeysWith: { a, _ in a })
        let mine = sessions.filter { s in
            !s.isDeleted && s.end != nil && (s.goalId ?? s.taskId.flatMap { taskGoal[$0] ?? nil }) == goal
        }
        func hours(_ s: FocusSession) -> Double { TimeCredit.workSeconds(s) / 3600 }
        var out = StudyEfficiency(activeHours: 0, passiveHours: 0, untaggedHours: 0, taggedSessions: 0, scoreCount: 0)
        for s in mine {
            switch s.studyMode {
            case .active?: out.activeHours += hours(s); out.taggedSessions += 1
            case .passive?: out.passiveHours += hours(s); out.taggedSessions += 1
            case nil: out.untaggedHours += hours(s)
            }
        }
        let scores = Readiness.scores(goal: goal, log: log)
        out.scoreCount = scores.count
        var gain = (active: 0.0, passive: 0.0), spent = (active: 0.0, passive: 0.0)
        for (a, b) in zip(scores, scores.dropFirst()) {
            let between = mine.filter { $0.start >= a.date && $0.start < b.date }
            let act = between.filter { $0.studyMode == .active }.reduce(0) { $0 + hours($1) }
            let pas = between.filter { $0.studyMode == .passive }.reduce(0) { $0 + hours($1) }
            guard act + pas > 0 else { continue }
            let delta = (b.value ?? 0) - (a.value ?? 0)
            if act >= pas { gain.active += delta; spent.active += act + pas } else { gain.passive += delta; spent.passive += act + pas }
        }
        out.perHourActive = spent.active > 0 ? gain.active / spent.active : nil
        out.perHourPassive = spent.passive > 0 ? gain.passive / spent.passive : nil
        return out
    }
}

// MARK: - Planning cap

extension PlanningInput {
    /// Weekly practice runs to the end of its goal's last day or its season, whichever is first.
    func practiceEnd(_ goal: Goal) -> Date {
        let last = goal.endDate.map { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0))! } ?? .distantFuture
        return min(last, seasons.first { $0.id == goal.seasonId && !$0.isDeleted }?.end ?? .distantFuture)
    }

    /// A late essay still has value. Preparation after its fixed event does not.
    func hardStop(for task: TaskItem) -> Date {
        if TaskRules.hasHappened(task, now: now, calendar: calendar, leavePastEventsAlone: preferences.leavePastEventsAlone) { return .distantPast }
        var stop = Date.distantFuture
        if let id = task.goalId, let goal = goals.first(where: { $0.id == id && $0.goalKind == .outcome }) {
            if OutcomeTimeline.blocksPlanning(goal: goal, milestones: milestones, now: now, calendar: calendar) { return .distantPast }
            stop = OutcomeTimeline.workDeadline(goal: goal, milestones: milestones, now: now, calendar: calendar) ?? stop
        }
        if task.routine != nil, task.habitId == nil, let goal = goals.first(where: { $0.id == task.goalId }) { stop = min(stop, practiceEnd(goal)) }
        for b in blocks where b.isPinned && !b.isDeleted && !b.kind.isReservation && b.completedAt == nil && b.end > now {
            if let id = b.taskId, tasks.contains(where: { $0.id == id && !$0.isDone && !$0.isDeleted && $0.dependsOn?.contains(task.id) == true }) {
                stop = min(stop, b.start)
            }
        }
        return stop
    }

    /// The task's deadline, capped for outcome goals at the start of the next exam day: study is planned before the
    /// exam, never on or after it.
    public func deadline(for task: TaskItem) -> Date {
        let base = DoBearPlanner.deadline(task, calendar)
        guard let g = task.goalId, let goal = goals.first(where: { $0.id == g }), goal.goalKind == .outcome,
              let cap = OutcomeTimeline.workDeadline(goal: goal, milestones: milestones, now: now, calendar: calendar)
        else { return base }
        return min(base, cap)
    }
}
