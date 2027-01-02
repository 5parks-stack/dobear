import Foundation

// Goal kinds: one optional `Goal.kind` changes what progress means, what "on track" means and when a goal is
// finished. Everything else (milestones, tasks, blocks, focus, reviews) stays as it is. Additive: older stores decode
// and a missing kind is a standard goal. Status maths lives in DoBearPlanner (`GoalKindRules`).

/// What sort of goal this is.
public enum GoalKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Hours, a count or milestones against time (the original goal).
    case standard
    /// Prepare for something with a result you only learn later: an exam, test, interview, application.
    case outcome
    /// Learn or build something whose scope grows as you go.
    case project
    /// Step outside your comfort zone: attempts count, whatever happens.
    case stretch
    /// Keep a number inside a range, with no finish line.
    case keepUp
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: "Goal"
        case .outcome: "Outcome"
        case .project: "Project"
        case .stretch: "Stretch"
        case .keepUp: "Keep up"
        }
    }

    /// Default SF Symbol when the owner hasn't picked one and the title gives no hint.
    public var symbol: String {
        switch self {
        case .standard: "target"
        case .outcome: "graduationcap"
        case .project: "hammer"
        case .stretch: "figure.climbing"
        case .keepUp: "gauge.medium"
        }
    }

    /// What the goal's milestones are called on its page and in the editor.
    public var milestoneLabel: String {
        switch self {
        case .standard, .project: "Milestones"
        case .outcome: "Topics"
        case .stretch: "Steps"
        case .keepUp: "Milestones"
        }
    }

    /// Whether the task → milestone → goal auto-complete cascade applies.
    public var usesCascade: Bool { self == .standard }
}

/// A result as typed ("82%", "72/90", "A"), with its percentage when it has one and hit/missed against the target.
public struct GoalResult: Codable, Hashable, Sendable {
    public var text: String
    public var percent: Double?
    /// nil = no target to compare against (or not decided yet).
    public var hit: Bool?
    /// True when the owner recorded "No result" (withdrawn, cancelled, never published).
    public var noResult: Bool?
    public var date: Date
    public var note: String?
    public init(text: String, percent: Double? = nil, hit: Bool? = nil, noResult: Bool? = nil, date: Date, note: String? = nil) {
        self.text = text; self.percent = percent; self.hit = hit; self.noResult = noResult; self.date = date; self.note = note
    }

    /// "Hit", "Missed", "No result" or "Done".
    public var verdict: String {
        if noResult == true { return "No result" }
        switch hit { case true?: return "Hit"; case false?: return "Missed"; case nil: return "Done" }
    }
}

/// Free-text scores: "72/90" → 80%, "76%" or "76" → 76%, anything else is a grade label ("A", "Merit").
public enum ScoreText {
    public struct Parsed: Equatable, Sendable {
        public var percent: Double?
        public var label: String?
        public var isEmpty: Bool { percent == nil && label == nil }
    }

    public static func parse(_ raw: String, locale: Locale = .autoupdatingCurrent) -> Parsed {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .init() }
        let compact = s.lowercased().replacingOccurrences(of: " ", with: "")
        if let slash = compact.firstIndex(of: "/") ?? compact.range(of: "outof")?.lowerBound {
            let a = Amount.typed(String(compact[..<slash]), locale: locale)
            let rest = compact[slash...].drop { !$0.isNumber }
            if let a, let b = Amount.typed(String(rest), locale: locale), b > 0 {
                return .init(percent: min(1000, max(0, a / b * 100)), label: nil)
            }
        }
        let number = compact.hasSuffix("%") ? String(compact.dropLast()) : compact
        if let n = Amount.typed(number, locale: locale), n >= 0 { return .init(percent: n, label: nil) }
        return .init(percent: nil, label: s)
    }

    /// Hit/missed when both sides have a percentage, or both are the same label; nil when it can't be told.
    public static func hit(result: Parsed, target: Parsed) -> Bool? {
        if let r = result.percent, let t = target.percent { return r + 0.0001 >= t }
        if let r = result.label, let t = target.label, r.caseInsensitiveCompare(t) == .orderedSame { return true }
        return nil
    }

    /// A result record from typed text, deciding hit/missed when it can.
    public static func result(_ text: String, target: String?, date: Date, hit chosen: Bool? = nil) -> GoalResult {
        let parsed = parse(text)
        let auto = target.map { hit(result: parsed, target: parse($0)) } ?? nil
        return GoalResult(text: text.trimmingCharacters(in: .whitespacesAndNewlines), percent: parsed.percent,
                          hit: auto ?? chosen, date: date)
    }

    /// "80%" with no trailing ".0".
    public static func percentText(_ p: Double) -> String {
        let r = (p * 10).rounded() / 10
        return r == r.rounded() ? "\(Int(r))%" : String(format: "%.1f%%", r)
    }
}

/// What a log entry records.
public enum GoalLogKind: String, Codable, Sendable, CaseIterable {
    /// Outcome: a mock, past paper or quiz score.
    case score
    /// Stretch: one attempt.
    case attempt
    /// Project: something finished and shown.
    case shipped
    /// Keep-up: a value for the period.
    case checkIn
}

/// Stretch attempt outcome.
public enum AttemptOutcome: String, Codable, Sendable, CaseIterable {
    case yes, partly, no
    public var label: String { switch self { case .yes: "Did it"; case .partly: "Partly"; case .no: "Not yet" } }
}

/// Study style for a focus session on an outcome goal.
public enum StudyMode: String, Codable, Sendable, CaseIterable {
    case active, passive
    public var label: String { self == .active ? "Active" : "Passive" }
}

/// One dated entry in a goal's log. One generic record for every kind; unused fields stay nil.
public struct GoalLogEntry: Record {
    public var id: UUID
    public var goalId: UUID
    /// The topic (score), step (attempt) or nil.
    public var milestoneId: UUID?
    public var kind: GoalLogKind
    public var date: Date
    /// Score text as typed ("72/90"), what was shipped, or a note.
    public var text: String
    /// Score: normalised percentage. Check-in: the value.
    public var value: Double?
    /// Attempt: how it went, expected and actual discomfort (1–5).
    public var outcome: AttemptOutcome?
    public var before: Int?
    public var after: Int?
    public var note: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), goalId: UUID, milestoneId: UUID? = nil, kind: GoalLogKind, date: Date, text: String = "",
                value: Double? = nil, outcome: AttemptOutcome? = nil, before: Int? = nil, after: Int? = nil,
                note: String? = nil, now: Date = Date()) {
        self.id = id; self.goalId = goalId; self.milestoneId = milestoneId; self.kind = kind; self.date = date
        self.text = text; self.value = value; self.outcome = outcome; self.before = before; self.after = after
        self.note = note; self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }

    /// A score entry from typed text ("72/90", "81%"); nil when the text has no percentage.
    public static func score(_ text: String, goalId: UUID, milestoneId: UUID? = nil, date: Date, now: Date = Date()) -> GoalLogEntry? {
        guard let p = ScoreText.parse(text).percent else { return nil }
        return GoalLogEntry(goalId: goalId, milestoneId: milestoneId, kind: .score, date: date,
                            text: text.trimmingCharacters(in: .whitespacesAndNewlines), value: p, now: now)
    }
}

/// The phase of an outcome goal, derived from its dates and result (never stored).
public enum OutcomePhase: String, Sendable, Equatable {
    /// Before the (last) exam.
    case preparing
    /// The last exam has passed; the result isn't logged yet.
    case awaitingResult
    /// The result is logged.
    case resolved
}

/// Dates of an outcome goal: its exams are its pinned, dated milestones; with none, the goal's end date.
public enum OutcomeTimeline {
    /// Live pinned milestones with a due date, soonest first: the goal's exams (papers, tests, interviews).
    public static func exams(goal: UUID, milestones: [Milestone]) -> [Milestone] {
        milestones.filter { !$0.isDeleted && $0.goalId == goal && $0.isPinned && $0.dueDate != nil }
            .sorted { $0.dueDate! < $1.dueDate! }
    }

    public static func isTopic(_ milestone: Milestone) -> Bool {
        !milestone.isDeleted && !milestone.isPinned && milestone.isPreparation != true
            && milestone.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "first week done"
    }

    /// Live subject topics, excluding setup stages and the old placeholder.
    public static func topics(goal: UUID, milestones: [Milestone]) -> [Milestone] {
        milestones.filter { $0.goalId == goal && isTopic($0) }
            .sorted { ($0.order, $0.createdAt) < ($1.order, $1.createdAt) }
    }

    /// The first exam still ahead (today counts), else nil.
    public static func nextExam(goal: Goal, milestones: [Milestone], now: Date, calendar: Calendar = AppCalendar.current) -> Milestone? {
        let today = calendar.startOfDay(for: now)
        return exams(goal: goal.id, milestones: milestones).first { calendar.startOfDay(for: $0.dueDate!) >= today }
    }

    /// The last exam day (or the goal's end date when it has no exams).
    public static func lastEvent(goal: Goal, milestones: [Milestone]) -> Date? {
        exams(goal: goal.id, milestones: milestones).last?.dueDate ?? goal.endDate
    }

    /// The next event still ahead: the next exam, else the end date if it is today or later.
    public static func nextEvent(goal: Goal, milestones: [Milestone], now: Date, calendar: Calendar = AppCalendar.current) -> Date? {
        if let e = nextExam(goal: goal, milestones: milestones, now: now, calendar: calendar) { return e.dueDate }
        guard exams(goal: goal.id, milestones: milestones).isEmpty, let end = goal.endDate,
              calendar.startOfDay(for: end) >= calendar.startOfDay(for: now) else { return nil }
        return end
    }

    /// Preparing until the last event's day is over; then awaiting the result; resolved once it is logged.
    public static func phase(goal: Goal, milestones: [Milestone], now: Date, calendar: Calendar = AppCalendar.current) -> OutcomePhase {
        if goal.result != nil { return .resolved }
        guard let last = lastEvent(goal: goal, milestones: milestones) else { return .preparing }
        let dayAfter = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last))!
        return now >= dayAfter ? .awaitingResult : .preparing
    }

    /// The latest moment planned work for an outcome goal may end: the start of its next event's day (study is done
    /// before exam day). nil when the goal isn't an outcome or has nothing ahead.
    public static func workDeadline(goal: Goal, milestones: [Milestone], now: Date, calendar: Calendar = AppCalendar.current) -> Date? {
        guard goal.goalKind == .outcome, goal.result == nil,
              let next = nextEvent(goal: goal, milestones: milestones, now: now, calendar: calendar) else { return nil }
        return calendar.startOfDay(for: next)
    }

    /// True when new work for this goal should not be planned: an outcome whose events are all over, or any paused goal.
    public static func blocksPlanning(goal: Goal, milestones: [Milestone], now: Date, calendar: Calendar = AppCalendar.current) -> Bool {
        if goal.isPaused { return true }
        guard goal.goalKind == .outcome else { return false }
        return phase(goal: goal, milestones: milestones, now: now, calendar: calendar) != .preparing
    }
}
