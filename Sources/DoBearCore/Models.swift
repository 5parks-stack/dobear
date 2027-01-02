import Foundation

// MARK: - Shared conventions
// Every persisted record has a stable UUID, createdAt/updatedAt and an optional deletedAt tombstone,
// so a later Wi-Fi (v2) or CloudKit sync can merge by id + updatedAt without a schema change.

public protocol Record: Codable, Identifiable, Hashable, Sendable where ID == UUID {
    var id: UUID { get }
    var updatedAt: Date { get set }
    var deletedAt: Date? { get set }
}

public extension Record {
    var isDeleted: Bool { deletedAt != nil }
}

// MARK: - Season, goals, milestones

public struct Manifesto: Codable, Hashable, Sendable {
    public var title: String
    public var body: String
    public var signedName: String?
    public var signedAt: Date?
    public var draftedByCoach: Bool
    public init(title: String = "", body: String = "", signedName: String? = nil, signedAt: Date? = nil, draftedByCoach: Bool = false) {
        self.title = title; self.body = body; self.signedName = signedName; self.signedAt = signedAt; self.draftedByCoach = draftedByCoach
    }
    public var isSigned: Bool { signedAt != nil }
    /// Per-goal commitment: why it matters and the target in words. Milestones come from the goal.
    public var commitments: [ManifestoCommitment]?
    /// Protected time and rules the season will not bend on.
    public var nonNegotiables: [String]?
    /// "When I fall behind…" plan.
    public var whenBehind: String?
    /// One complete sentence: what the season is for. Shown in the manifesto panel and on the Goals card.
    /// Optional and additive; nil falls back to the body's first sentence.
    public var lead: String?
    // Identity letter (additive, optional so older stores decode).
    /// "I’m someone who…": who the owner is becoming this season.
    public var identity: String?
    /// A short note from the owner on the season's last day to themselves at the start.
    public var futureNote: String?
    /// The drawn signature as PNG data; nil when the name was typed.
    public var signatureImage: Data?
}

public struct ManifestoCommitment: Codable, Hashable, Sendable, Identifiable {
    public var goalId: UUID
    public var why: String
    public var target: String
    public var id: UUID { goalId }
    public init(goalId: UUID, why: String = "", target: String = "") { self.goalId = goalId; self.why = why; self.target = target }
}

public struct Season: Record {
    public var id: UUID
    public var title: String
    public var start: Date
    public var end: Date
    public var manifesto: Manifesto
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    /// What the owner has chosen not to do this season. Optional and additive; read it through `limits`.
    public var notDoing: [String]?
    public init(id: UUID = UUID(), title: String, start: Date, end: Date, manifesto: Manifesto = Manifesto(), now: Date = Date()) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.manifesto = manifesto
        self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
    /// "Not doing this season", without blanks. Older seasons kept theirs in the letter.
    public var limits: [String] { Self.limits(from: (notDoing ?? manifesto.nonNegotiables ?? []).joined(separator: "\n")) }
    /// One item per line, as typed in the "Not doing this season" box.
    public static func limits(from text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public var totalDays: Int { max(1, AppCalendar.current.dateComponents([.day], from: start, to: end).day ?? 1) }
    public func dayNumber(on date: Date = Date()) -> Int {
        guard date >= start else { return 0 }
        return min(totalDays, max(0, (AppCalendar.current.dateComponents([.day], from: start, to: date).day ?? 0) + 1))
    }
    public func fractionElapsed(on date: Date = Date()) -> Double { Double(dayNumber(on: date)) / Double(totalDays) }
}

public enum GoalPriority: String, Codable, Sendable, CaseIterable { case must, worth }
public enum GoalStatus: String, Codable, Sendable { case ahead, onPace = "onTrack", behind, offTrack, notStarted // legacy-name
    /// The word on every screen and in everything the Coach reads.
    public var word: String {
        switch self {
        case .ahead: "Ahead"
        case .onPace: "On track"
        case .behind: "Behind"
        case .offTrack: "At risk"
        case .notStarted: "Not started"
        }
    }
}

/// `colorIndex`: palette index into Theme.goalColors (0...7), or a custom colour (`GoalColour`).
public struct Goal: Record {
    public var id: UUID
    public var seasonId: UUID?
    public var title: String
    public var colorIndex: Int
    public var priority: GoalPriority
    /// Optional measurable target, e.g. 12 "videos", 200 "km". Nil = progress from milestones.
    public var targetValue: Double? { didSet { targetValue = targetValue.map { Amount.sane($0) } } }
    public var unit: String?
    public var progressValue: Double { didSet { progressValue = Amount.sane(progressValue) } }
    public var isPrivate: Bool
    public var isSupportArea: Bool
    public var archived: Bool
    public var notes: String
    /// Life area (`AppSettings.lifeAreas`) this goal belongs to. Items under the goal inherit it.
    public var areaId: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), seasonId: UUID? = nil, title: String, colorIndex: Int = 0, priority: GoalPriority = .must,
                targetValue: Double? = nil, unit: String? = nil, progressValue: Double = 0, isPrivate: Bool = false,
                isSupportArea: Bool = false, archived: Bool = false, notes: String = "", now: Date = Date()) {
        self.id = id; self.seasonId = seasonId; self.title = title; self.colorIndex = colorIndex; self.priority = priority
        self.targetValue = targetValue; self.unit = unit; self.progressValue = progressValue; self.isPrivate = isPrivate
        self.isSupportArea = isSupportArea; self.archived = archived; self.notes = notes
        self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
    // Round 7a (additive, optional so older stores decode).
    /// How progress is measured; nil = inferred (`measure`).
    public var progressMeasure: GoalMeasure?
    /// Target for the `hours` measure.
    public var targetHours: Double? { didSet { targetHours = targetHours.map { Amount.sane($0, 0...100_000) } } }
    /// Why it matters (onboarding stored this in `notes`; `whyText` falls back to it).
    public var why: String?
    /// What "done" looks like.
    public var doneDefinition: String?
    /// Weekly hours the user commits to this goal.
    public var weeklyHours: Double? { didSet { weeklyHours = weeklyHours.map { Amount.sane($0, 0...168) } } }
    /// How those hours are split ("3 × 45 min, Mon Wed Fri"); nil = flexible.
    public var weekRhythm: WeekRhythm?
    /// Minutes the goal asks for in a full week.
    public var weeklyMinutes: Int {
        if let r = weekRhythm, r.sessions > 0 { return r.sessions * r.minutes }
        return Int(((weeklyHours ?? 0) * 60).rounded())
    }
    /// Optional window inside the season.
    public var startDate: Date?
    public var endDate: Date?
    /// Obstacles with an "if X, then Y" plan.
    public var obstacles: [GoalObstacle]?
    /// Old goals: `count` when they have a target, otherwise `milestones`.
    public var measure: GoalMeasure { progressMeasure ?? ((targetValue ?? 0) > 0 ? .count : .milestones) }
    public var whyText: String { why ?? notes }
    // Goal completion (additive, optional so older stores decode).
    /// When the goal was completed; nil = open. Set by hand or by the milestone cascade (`GoalRules`).
    public var completedAt: Date?
    /// True when the cascade completed it; false = the user undid an auto-completion (the rule then leaves it alone).
    public var autoCompleted: Bool?
    public var isCompleted: Bool { completedAt != nil }
    // Goal icons (additive, optional so older stores decode).
    /// SF Symbol name picked in the goal editor; nil = `GoalSymbols.symbol(for:)` picks one from the title.
    public var symbol: String?
    /// The symbol to show: the picked one, else a default from the title keywords.
    public var displaySymbol: String { GoalSymbols.symbol(for: self) }
    // Goal kinds (additive, optional so older stores decode). See GoalKinds.swift.
    /// What sort of goal this is; nil = a standard goal.
    public var kind: GoalKind?
    /// Outcome: the aim as typed ("80%", "72/90", "A"); optional.
    public var targetText: String?
    /// Outcome: what the owner expects to get, as typed; optional.
    public var prediction: String?
    /// Outcome: the final result once it is known.
    public var result: GoalResult?
    /// Outcome: when the result is expected; optional.
    public var resultDue: Date?
    /// Keep-up: the band to stay inside (either end optional).
    public var bandMin: Double? { didSet { bandMin = bandMin.map { Amount.sane($0) } } }
    public var bandMax: Double? { didSet { bandMax = bandMax.map { Amount.sane($0) } } }
    /// Project (or any kind): paused goals drop out of status lists until resumed.
    public var pausedAt: Date?
    /// Outcome: when the after-exam clean-up prompt was answered, so it shows once.
    public var cleanupHandledAt: Date?
    /// Outcome: when the "Got your result?" ask was dismissed.
    public var resultAskDismissedAt: Date?
    /// The kind, defaulting to standard.
    public var goalKind: GoalKind { kind ?? .standard }
    public var isPaused: Bool { pausedAt != nil }
}

/// A goal's usual week, chosen in setup or the goal editor.
public struct WeekRhythm: Codable, Hashable, Sendable {
    /// Separate sessions a week; 0 = flexible.
    public var sessions: Int
    /// Length of each session.
    public var minutes: Int
    /// Weekdays allowed (1 = Sunday … 7 = Saturday); nil = any.
    public var days: Set<Int>?
    /// Preferred time of day (`FirstWeekPlanner.Timing`); nil = DoBear decides.
    public var time: String?
    public init(sessions: Int = 0, minutes: Int = 60, days: Set<Int>? = nil, time: String? = nil) {
        self.sessions = sessions; self.minutes = minutes; self.days = days; self.time = time
    }

    /// Says how the sessions use the picked days: the days are where sessions may go, not how many there are.
    /// `short` means there are too few usable days. Empty `picked` = any working day.
    public static func daysNote(sessions: Int, picked: Set<Int>, workDays: Set<Int>) -> (text: String, short: Bool) {
        let usable = picked.isEmpty ? workDays.count : picked.intersection(workDays).count
        if usable < sessions { return ("Choose more days to fit all \(sessions) sessions.", true) }
        let count = sessions == 1 ? "1 session" : "\(sessions) sessions"
        if picked.isEmpty { return ("\(count), on any of your working days.", false) }
        if usable == sessions { return (sessions == 1 ? "1 session, on this day." : "\(count), one on each day you picked.", false) }
        return (sessions == 1 ? "1 session, on one of these \(usable) days." : "\(count), spread across these \(usable) days.", false)
    }
}

public enum GoalMeasure: String, Codable, Sendable, CaseIterable { case milestones, count, hours }

public enum ObstacleTrigger: String, Codable, Sendable, CaseIterable {
    case missedBlock = "A scheduled block is missed"
    case overrun = "A focus session runs over"
    case manual = "Whenever I notice it"
}

public struct GoalObstacle: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// "If …"
    public var trigger: ObstacleTrigger?
    public var obstacle: String
    /// "… then I will …"
    public var plan: String
    public init(id: UUID = UUID(), obstacle: String = "", plan: String = "") { self.id = id; self.obstacle = obstacle; self.plan = plan }
}

public struct Milestone: Record {
    public var id: UUID
    public var goalId: UUID
    public var title: String
    public var dueDate: Date?
    /// Setting this stamps or clears `completedAt`, so every path that completes a milestone records when.
    public var isDone: Bool {
        didSet { if isDone != oldValue { completedAt = isDone ? Date() : nil } }
    }
    /// When the milestone was completed (additive; older stores fall back to `updatedAt` via `doneDate`).
    public var completedAt: Date?
    /// The completion date used by reviews and charts. Renaming, pinning or re-weighting later doesn't move it.
    public var doneDate: Date? { isDone ? (completedAt ?? updatedAt) : nil }
    public var isPinned: Bool
    public var order: Int
    /// Share of the goal, in percent. nil = an equal share of what the set weights leave (round 7a).
    public var weight: Double?
    /// True when the milestone was completed by the auto-complete rule; false = the user undid it (round 7a).
    public var autoCompleted: Bool?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), goalId: UUID, title: String, dueDate: Date? = nil, isDone: Bool = false, isPinned: Bool = false, order: Int = 0, now: Date = Date()) {
        self.id = id; self.goalId = goalId; self.title = title; self.dueDate = dueDate; self.isDone = isDone
        self.isPinned = isPinned; self.order = order; self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
        self.completedAt = isDone ? now : nil
    }
    // Goal kinds (additive, optional so older stores decode).
    /// Offline preparation stages are work, separate from the user’s subject topics.
    public var isPreparation: Bool?
    /// Outcome topics: confidence 1–5 as rated; nil = unrated.
    public var confidence: Int?
    /// Outcome topics: when it was last rated or revised by hand (focus and ticked tasks also count, derived).
    public var lastReviewedAt: Date?
    /// Project: added after the first week; shown, but never counted against progress.
    public var discovered: Bool?
    /// Outcome exams (pinned, dated milestones): this exam's own result.
    public var result: GoalResult?
}

// MARK: - Tasks and blocks

public enum EnergyTag: String, Codable, Sendable, CaseIterable {
    case energizing, neutral, draining
    public var displayName: String { self == .energizing ? "Energising" : rawValue.capitalized }
}

/// "3× a week, 45 min, mornings preferred" style routine.
public struct FlexibleRoutine: Codable, Hashable, Sendable {
    public var timesPerWeek: Int
    public var minutes: Int
    public var preferredStartHour: Int?
    public var preferredEndHour: Int?
    public init(timesPerWeek: Int, minutes: Int, preferredStartHour: Int? = nil, preferredEndHour: Int? = nil) {
        self.timesPerWeek = timesPerWeek; self.minutes = minutes
        self.preferredStartHour = preferredStartHour; self.preferredEndHour = preferredEndHour
    }
}

public struct Subtask: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var isDone: Bool
    public var estimateMinutes: Int?
    public var completedAt: Date?
    public var reminderId: String?
    public var progressRole: ProgressRole?
    var unbankedFocusSeconds: Double?
    var reminderSyncBase: ReminderSyncBase?
    var reminderEditedAt: Date?
    var reminderSuppressed: Bool?
    var reminderDeletedAt: Date?

    public enum ProgressRole: String, Codable, Sendable { case doneSoFar, remaining }

    public init(id: UUID = UUID(), title: String, isDone: Bool = false, estimateMinutes: Int? = nil,
                completedAt: Date? = nil) {
        self.id = id; self.title = title; self.isDone = isDone || completedAt != nil
        self.estimateMinutes = estimateMinutes; self.completedAt = completedAt
    }
}

/// A file or link opened automatically when a block starts ("Open at start").
public struct LaunchItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// Shown in the UI: the file name or the link.
    public var name: String
    /// file:// or https:// URL as last resolved.
    public var url: String
    /// Bookmark for files, so a renamed or moved file is still found. Nil for links.
    public var bookmark: Data?
    public init(id: UUID = UUID(), name: String, url: String, bookmark: Data? = nil) {
        self.id = id; self.name = name; self.url = url; self.bookmark = bookmark
    }
}

public enum TaskBlockingPeriod: String, Codable, CaseIterable, Sendable {
    case scheduled, untilDone
}

public struct TaskBlockingRule: Codable, Hashable, Sendable {
    public var presetID: UUID
    public var period: TaskBlockingPeriod
    public init(presetID: UUID, period: TaskBlockingPeriod) {
        self.presetID = presetID
        self.period = period
    }

    public static func activePresets(tasks: [TaskItem], blocks: [Block], presets: [BlockPreset], now: Date) -> [BlockPreset] {
        let scheduled = Set(blocks.compactMap { block -> UUID? in
            guard !block.isDeleted, block.completedAt == nil, block.start <= now, now < block.end else { return nil }
            return block.taskId
        })
        let enabled = Set(tasks.compactMap { task -> UUID? in
            guard !task.isDeleted, !task.isDone, let rule = task.blockingRule else { return nil }
            return rule.period == .untilDone || scheduled.contains(task.id) ? rule.presetID : nil
        })
        let windows = Set(blocks.compactMap { block -> UUID? in
            guard !block.isDeleted, block.kind == .protected, block.start <= now, now < block.end else { return nil }
            return block.blockingPresetID
        })
        return presets.filter { enabled.contains($0.id) || windows.contains($0.id) }
    }
}

public struct TaskItem: Record {
    public var blockingRule: TaskBlockingRule?
    public var id: UUID
    public var title: String {
        didSet { if oldValue != title, reminderId != nil { reminderEditTimes[.title] = Date() } }
    }
    public var goalId: UUID?
    public var milestoneId: UUID?
    public var notes: String {
        didSet { if oldValue != notes, reminderId != nil { reminderEditTimes[.notes] = Date() } }
    }
    public var subtasks: [Subtask]
    public var estimateMinutes: Int
    public var dueDate: Date? {
        didSet { if oldValue != dueDate, reminderId != nil { reminderEditTimes[.dueDate] = Date() } }
    }
    public var completedAt: Date? {
        didSet { if oldValue != completedAt, reminderId != nil { reminderEditTimes[.completedAt] = Date() } }
    }
    public var energy: EnergyTag?
    public var tags: [String]
    public var isPrivate: Bool
    public var startAutomatically: Bool?
    public var routine: FlexibleRoutine?
    /// Top Thing for this calendar day (start of day), if any.
    public var topThingDay: Date?
    /// EKReminder calendarItemIdentifier when synced with Apple Reminders.
    public var reminderId: String?
    /// Life area override; nil inherits from the goal.
    public var areaId: UUID?
    /// Round 7 (all optional). See `TaskRules`.
    /// nil = derived from `completedAt` (open/done). `.waiting` = blocked (it may also carry `progress`).
    public var status: TaskStatus?
    /// "Theo's review".
    public var waitingOn: String?
    /// When a waiting task resurfaces on its own.
    public var waitingUntil: Date?
    /// Either/or group: completing one member skips the rest.
    public var choiceGroupId: UUID?
    /// Set on a member auto-closed by its either/or sibling (the chosen task's id).
    public var skippedFor: UUID?
    /// If/then: locked until every one of these tasks is done.
    public var dependsOn: [UUID]?
    /// "if the client says yes".
    public var conditionNote: String?
    /// Custom list (`TaskList`); nil = Inbox.
    public var listId: UUID?
    /// Round 7c: set on tasks generated from a habit (see `HabitTasks`). Completing one checks the habit.
    public var habitId: UUID?
    /// True when the owner wants this task scheduled as a single piece.
    public var keepWhole: Bool?
    /// The answer to "Split into 2 parts?" (Q9), remembered per task; nil = not asked yet.
    public var splitChoice: SplitChoice?
    /// Files and links opened when a block for this task starts (additive, optional).
    public var openAtStart: [LaunchItem]?
    /// Partly done: share finished, 0–1, independent of `completedAt` (a partly done task is still open).
    /// nil = not started. See `TaskRules.remainingMinutes` / `setProgress`.
    public var progress: Double?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    /// Last values read and written by Reminders sync, and local per-field edit times.
    public var reminderSyncBase: ReminderSyncBase?
    var removedReminderParts: [Subtask]?
    var reminderFieldEdits: [ReminderField: Date]?
    var reminderEditTimes: [ReminderField: Date] {
        get { reminderFieldEdits ?? [:] }
        set { reminderFieldEdits = newValue.isEmpty ? nil : newValue }
    }
    public init(id: UUID = UUID(), title: String, goalId: UUID? = nil, milestoneId: UUID? = nil, notes: String = "",
                subtasks: [Subtask] = [], estimateMinutes: Int = 30, dueDate: Date? = nil, completedAt: Date? = nil,
                energy: EnergyTag? = nil, tags: [String] = [], isPrivate: Bool = false, routine: FlexibleRoutine? = nil,
                topThingDay: Date? = nil, reminderId: String? = nil, now: Date = Date()) {
        self.id = id; self.title = title; self.goalId = goalId; self.milestoneId = milestoneId; self.notes = notes
        self.subtasks = subtasks; self.estimateMinutes = estimateMinutes; self.dueDate = dueDate; self.completedAt = completedAt
        self.energy = energy; self.tags = tags; self.isPrivate = isPrivate; self.routine = routine; self.topThingDay = topThingDay
        self.reminderId = reminderId; self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
    public var isDone: Bool { completedAt != nil }
}

public enum TaskStatus: String, Codable, Sendable, CaseIterable { case open, waiting, done }

/// The answer to "Split into 2 parts?" for a task that can't fit whole: split it, keep it whole, or leave it in Not placed.
public enum SplitChoice: String, Codable, Sendable { case split, whole, notPlaced }

/// A user-made task list ("Errands", "Client X"). Tasks point at it via `TaskItem.listId`.
public struct TaskList: Record {
    public var id: UUID
    public var name: String
    /// Palette index into Theme.goalColors (0...7).
    public var colorIndex: Int
    public var symbol: String
    public var order: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    /// Nested lists (optional, additive): the containing list; nil = top level. See `TaskListTree`.
    public var parentId: UUID?
    public init(id: UUID = UUID(), name: String, colorIndex: Int = 0, symbol: String = "list.bullet", order: Int = 0, now: Date = Date(),
                parentId: UUID? = nil) {
        self.id = id; self.name = name; self.colorIndex = colorIndex; self.symbol = symbol; self.order = order
        self.createdAt = now; self.updatedAt = now; self.deletedAt = nil; self.parentId = parentId
    }
}

public enum BlockKind: String, Codable, Sendable {
    case task, focus, protected, routine, review
    /// A tentative hold on time ("Hold time"): busy for the planner, never moved, confirmed or released by the user.
    case hold
    /// Time reserved rather than planned work: protected windows and holds. Never counted as work done or planned.
    public var isReservation: Bool { self == .protected || self == .hold }
}

/// A span of planned time owned by DoBear. Mirrored to the "DoBear" calendar via EventKit.
public struct Block: Record {
    public var id: UUID
    public var title: String
    public var taskId: UUID?
    public var subtaskId: UUID?
    public var goalId: UUID?
    public var kind: BlockKind
    public var start: Date
    public var end: Date
    public var isPinned: Bool
    public var completedAt: Date?
    /// EKEvent eventIdentifier in the DoBear calendar.
    public var calendarEventId: String?
    /// How many times the block was moved by an applied change set (nil = never).
    public var moveCount: Int?
    public var carryCount: Int?
    /// Set only on planner split parts so a partial Keep never hides the unscheduled balance.
    public var splitPart: Bool?
    /// Life area override; nil inherits from the goal.
    public var areaId: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), title: String, taskId: UUID? = nil, goalId: UUID? = nil, kind: BlockKind = .task,
                start: Date, end: Date, isPinned: Bool = false, completedAt: Date? = nil, calendarEventId: String? = nil, now: Date = Date()) {
        self.id = id; self.title = title; self.taskId = taskId; self.goalId = goalId; self.kind = kind; self.start = start; self.end = end
        self.isPinned = isPinned; self.completedAt = completedAt; self.calendarEventId = calendarEventId
        self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public var minutes: Int { Int(duration / 60) }
    // Protected-window scope (additive, optional). Only meaningful for `kind == .protected`; all nil = unscoped.
    /// Only tasks of this goal may be placed in the window.
    public var protectedGoalId: UUID?
    public var releasesUnusedTime: Bool?
    public var blockingPresetID: UUID?
    /// Only tasks of this milestone may be placed in the window.
    public var protectedMilestoneId: UUID?
    /// Only this task may be placed in the window.
    public var protectedTaskId: UUID?
    /// Weekly repeat set: protected blocks created together share this id (see `ProtectedWindows.weekly`).
    public var seriesId: UUID?
    /// For a block made by a `ProtectedRule`: the day of the occurrence it stands for (kept if the block is moved).
    public var seriesDay: Date?
    /// For a hold: who or what it's for ("Call with Theo"), shown on the tile and in Apple Calendar.
    public var holdNote: String?
    /// For a hold: when the "still holding?" reminder went out, so it goes once.
    public var holdRemindedAt: Date?
    /// Files and links opened when this block starts (additive, optional). Added to its task's own list.
    public var openAtStart: [LaunchItem]?
    /// A goal block without a task: true once the "what will you work on?" prompt was answered or skipped (Q2).
    public var taskPromptAnswered: Bool?
    public var isScopedProtection: Bool { kind == .protected && (protectedGoalId ?? protectedMilestoneId ?? protectedTaskId) != nil }
}

/// An event read from the user's other calendars (not owned by DoBear, never persisted).
public struct ExternalEvent: Hashable, Sendable, Identifiable {
    public var id: String
    public var calendarId: String
    public var calendarTitle: String
    public var title: String
    public var start: Date
    public var end: Date
    public var available: Bool?
    public var busyAllDay: Bool?
    /// The event was cancelled, or the user declined the invitation (nil = not known).
    public var declinedOrCancelled: Bool?
    public var occupiesTime: Bool { declinedOrCancelled != true && available != true && (!isAllDay || busyAllDay == true) }
    public var isAllDay: Bool
    /// True when the user marked its calendar private in DoBear (rendered hatched, AI never sees title).
    public var isPrivate: Bool
    /// From EKEvent.location / EKEvent.url.
    public var location: String?
    public var url: URL?
    /// EKEvent.notes (prefills the edit sheet).
    public var notes: String?
    /// Its calendar allows content modifications, so DoBear can edit or delete it.
    public var isEditable: Bool
    /// EKEvent.eventIdentifier (what `Block.calendarEventId` stores), used to tell block mirrors apart.
    public var eventIdentifier: String?
    public init(id: String, calendarId: String, calendarTitle: String, title: String, start: Date, end: Date, isAllDay: Bool, isPrivate: Bool,
                location: String? = nil, url: URL? = nil, notes: String? = nil, isEditable: Bool = false, eventIdentifier: String? = nil) {
        self.eventIdentifier = eventIdentifier
        self.id = id; self.calendarId = calendarId; self.calendarTitle = calendarTitle; self.title = title
        self.start = start; self.end = end; self.isAllDay = isAllDay; self.isPrivate = isPrivate
        self.location = location; self.url = url; self.notes = notes; self.isEditable = isEditable
    }
}

public struct CalendarInfo: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var sourceTitle: String
    public var colorHex: String
    public var isWritable: Bool
    public init(id: String, title: String, sourceTitle: String, colorHex: String, isWritable: Bool) {
        self.id = id; self.title = title; self.sourceTitle = sourceTitle; self.colorHex = colorHex; self.isWritable = isWritable
    }
}

// MARK: - Focus

public enum BlockingMode: String, Codable, Sendable, CaseIterable { case off, soft, hard }
public enum FocusSound: String, Codable, Sendable, CaseIterable { case off, lofi, brownNoise, cafe }

public struct FocusScore: Codable, Hashable, Sendable {
    public var score: Int?               // nil when coverage too low to score
    public var onPlanSeconds: Double
    public var offPlanSeconds: Double
    public var idleSeconds: Double
    public var unknownSeconds: Double
    public var onPlanApps: [String]
    public var offPlanApps: [String]
    public var userAgreed: Bool?
    public init(score: Int?, onPlanSeconds: Double, offPlanSeconds: Double, idleSeconds: Double, unknownSeconds: Double,
                onPlanApps: [String], offPlanApps: [String], userAgreed: Bool? = nil) {
        self.score = score; self.onPlanSeconds = onPlanSeconds; self.offPlanSeconds = offPlanSeconds; self.idleSeconds = idleSeconds
        self.unknownSeconds = unknownSeconds; self.onPlanApps = onPlanApps; self.offPlanApps = offPlanApps; self.userAgreed = userAgreed
    }
    public var coverage: Double {
        let total = onPlanSeconds + offPlanSeconds + idleSeconds + unknownSeconds
        return total == 0 ? 0 : (onPlanSeconds + offPlanSeconds + idleSeconds) / total
    }
    public var verdict: String {
        guard let s = score else { return "Not enough data to score" }
        switch s {
        case 85...: return "Focused throughout"
        case 65..<85: return "A few distractions"
        case 40..<65: return "Often distracted"
        default: return "Mostly distracted"
        }
    }
}

public struct FocusSession: Record {
    public var id: UUID
    public var title: String
    public var blockId: UUID?
    public var taskId: UUID?
    public var subtaskId: UUID?
    public var goalId: UUID?
    public var start: Date
    public var end: Date?
    public var plannedMinutes: Int
    public var pausedSeconds: Double
    public var blocking: BlockingMode
    public var locked: Bool
    /// Bundle identifiers (apps) and domains (sites) blocked for this session.
    public var blockedApps: [String]
    public var blockedDomains: [String]
    public var sound: FocusSound
    public var score: FocusScore?
    /// True when the session was not run live but credited from a task's planned duration on completion.
    public var breakPreset: BlockPreset?
    public var credited: Bool?
    /// Optional note written at the end of the session; shown in the journal.
    public var note: String?
    /// Pomodoro timing; nil = continuous session.
    public var pomodoro: PomodoroConfig?
    /// Outcome goals: active (practice, recall) or passive (reading, notes) study; optional (additive).
    public var studyMode: StudyMode?
    /// Life area override; nil inherits from the goal.
    public var areaId: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), title: String, blockId: UUID? = nil, taskId: UUID? = nil, goalId: UUID? = nil, start: Date = Date(),
                plannedMinutes: Int, blocking: BlockingMode = .soft, locked: Bool = false, blockedApps: [String] = [], blockedDomains: [String] = [],
                sound: FocusSound = .off, now: Date = Date()) {
        self.id = id; self.title = title; self.blockId = blockId; self.taskId = taskId; self.goalId = goalId; self.start = start; self.end = nil
        self.plannedMinutes = plannedMinutes; self.pausedSeconds = 0; self.blocking = blocking; self.locked = locked
        self.blockedApps = blockedApps; self.blockedDomains = blockedDomains; self.sound = sound; self.score = nil
        self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
}

public enum ActivityCategory: String, Codable, Sendable { case onPlan, offPlan, neutral, idle, privateApp }

/// One continuous span of frontmost-app activity during a focus session. Kept locally only.
public struct ActivitySpan: Codable, Hashable, Sendable {
    public var start: Date
    public var end: Date
    public var bundleId: String?
    public var appName: String?
    public var domain: String?
    public var category: ActivityCategory
    public init(start: Date, end: Date, bundleId: String?, appName: String?, domain: String? = nil, category: ActivityCategory) {
        self.start = start; self.end = end; self.bundleId = bundleId; self.appName = appName; self.domain = domain; self.category = category
    }
    public var seconds: Double { end.timeIntervalSince(start) }
}

// MARK: - Reflection / journal

public enum ReflectionKind: String, Codable, Sendable { case daily, weekly, note, seasonRecap }
public enum GoalRating: String, Codable, Sendable, CaseIterable { case solid, mixed, stuck }

public struct Reflection: Record {
    public var id: UUID
    public var kind: ReflectionKind
    public var date: Date
    public var text: String
    public var goalRatings: [UUID: GoalRating]
    public var energy: [UUID: EnergyTag]      // taskId -> tag
    public var writtenByCoach: Bool
    /// Optional links shown in the journal and on goal/task detail.
    public var goalId: UUID?
    public var taskId: UUID?
    public var blockId: UUID?
    public var sessionId: UUID?
    /// Round 5 journal fields (all optional). `template` is a `JournalTemplate` raw value.
    public var template: String?
    /// Mood 1 (low) … 5 (great).
    public var mood: Int?
    /// Energy 1 … 5.
    public var energyLevel: Int?
    /// Emotion tags, e.g. "calm", "anxious".
    public var emotions: [String]?
    public var tags: [String]?
    /// Template answers keyed by field id ("topThing", "gratitude", "feelGoodIf", "win", "blocker", "lesson", custom prompts…).
    public var answers: [String: String]?
    /// File names of local attachments in the store's `Attachments` folder.
    public var attachments: [String]?
    /// Linked calendar event (EventKit id) and its title.
    public var eventId: String?
    public var eventTitle: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), kind: ReflectionKind, date: Date = Date(), text: String = "", goalRatings: [UUID: GoalRating] = [:],
                energy: [UUID: EnergyTag] = [:], writtenByCoach: Bool = false, now: Date = Date()) {
        self.id = id; self.kind = kind; self.date = date; self.text = text; self.goalRatings = goalRatings; self.energy = energy
        self.writtenByCoach = writtenByCoach; self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
}

// MARK: - Change sets (shared by user, rule-based planner and AI)

public enum ChangeSource: String, Codable, Sendable { case user, rule, ai }
public enum ChangeOpKind: String, Codable, Sendable { case add, move, remove, edit }

public struct ChangeOp: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: ChangeOpKind
    /// Block state before (nil for add) and after (nil for remove).
    public var before: Block?
    public var after: Block?
    public var reason: String
    /// Additive: the owner explicitly asked for this length ("make it 30 min"). Only then may a
    /// rule or coach op change a block's length (see `BlockLength.enforce`).
    public var localCorrection: Bool?
    public var linkedSplit: UUID?
    public var resizeAllowed: Bool?
    /// The app's own suggestion inside a `.user` set (a card's Book): checked for overlaps at Keep.
    public var suggested: Bool?
    /// The owner set this time by hand in the review, so work hours don't refuse it.
    public var handPlaced: Bool?
    /// Parts of one split task (the task's id). All are kept or none, unless single parts were picked.
    public var partOf: UUID?
    public init(id: UUID = UUID(), kind: ChangeOpKind, before: Block?, after: Block?, reason: String) {
        self.id = id; self.kind = kind; self.before = before; self.after = after; self.reason = reason
    }
}

public struct ChangeSet: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var source: ChangeSource
    public var title: String
    public var summary: String
    public var ops: [ChangeOp]
    public var createdAt: Date
    public init(id: UUID = UUID(), source: ChangeSource, title: String, summary: String = "", ops: [ChangeOp], createdAt: Date = Date()) {
        self.id = id; self.source = source; self.title = title; self.summary = summary; self.ops = ops; self.createdAt = createdAt
    }
    public var counts: (added: Int, moved: Int, removed: Int) {
        (ops.filter { $0.kind == .add }.count, ops.filter { $0.kind == .move || $0.kind == .edit }.count, ops.filter { $0.kind == .remove }.count)
    }
    /// Everything there is to review: calendar changes and edits to tasks.
    public var changeCount: Int { ops.count + (edits ?? []).count + (ops.isEmpty && (edits ?? []).isEmpty && restDay != nil ? 1 : 0) }
    public var isEmpty: Bool { ops.isEmpty && restDay == nil && (edits ?? []).isEmpty && (splitQuestions ?? []).isEmpty }
    /// Rest day (additive, optional): applying the set also marks this day (start of day) as a rest day.
    public var skipRestHabits: Bool?
    public var restDay: Date?
    /// Edit ops (additive, optional): task, milestone, Top Thing, protected-time and rest-day edits reviewed with the block ops.
    public var edits: [EditOp]?
    /// Tasks this plan could not place (additive, optional). Shown as "Not placed" in the review; never dropped silently.
    public var notPlaced: [UUID]?
    /// Tasks that can't fit whole and haven't been asked "Split into 2 parts?" yet (additive, optional).
    public var splitQuestions: [UUID]?
    /// Either/or groups settled by this plan: the chosen task and the unused alternatives, for Swap (additive, optional).
    public var alternatives: [ChoiceAlternative]?
    /// Earlier plans that were still waiting when this one arrived and are now part of it (additive, optional).
    public var includes: [UUID]?
}

/// An either/or group the planner settled: `chosen` got time, `others` are the unused alternatives (first is offered for Swap).
public struct ChoiceAlternative: Codable, Hashable, Sendable {
    public var chosen: UUID
    public var others: [UUID]
    public init(chosen: UUID, others: [UUID]) { self.chosen = chosen; self.others = others }
}

// MARK: - Round 5 (additive): notes, task feedback, richer journal

/// A Markdown note attached to any of: a task, a block, a calendar event (EventKit id), a goal or a focus session.
public enum NoteItemRef: Codable, Hashable, Sendable {
    case task(UUID), block(UUID), goal(UUID), milestone(UUID), habit(UUID), event(String)
}

public struct Note: Record {
    // Old stores have only the scalar fields. Materialise their links on first edit.
    private var linkedItems: [NoteItemRef]?
    public var links: [NoteItemRef] {
        get {
            linkedItems ?? [taskId.map(NoteItemRef.task), blockId.map(NoteItemRef.block),
                            eventId.map(NoteItemRef.event), goalId.map(NoteItemRef.goal)].compactMap { $0 }
        }
        set {
            var seen = Set<NoteItemRef>()
            let items = newValue.filter { seen.insert($0).inserted }
            linkedItems = items
            taskId = nil; blockId = nil; eventId = nil; goalId = nil
            for item in items.reversed() {
                switch item {
                case .task(let id): taskId = id
                case .block(let id): blockId = id
                case .event(let id): eventId = id
                case .goal(let id): goalId = id
                default: break
                }
            }
        }
    }

    public var id: UUID
    /// Markdown: **bold**, *italic*, # headings, - [ ] checklists, [links](https://…).
    public var text: String
    public var pinned: Bool
    public var taskId: UUID?
    public var blockId: UUID?
    /// EKEvent identifier of a calendar event.
    public var eventId: String?
    /// Title of the event or task when attached, so notes from earlier occurrences of the same title resurface.
    public var subjectTitle: String?
    public var goalId: UUID?
    public var sessionId: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    /// Apple Notes link (optional, additive): the Notes.app note id in the "DoBear" folder.
    public var appleNoteId: String?
    /// When this note and its Apple note last agreed (base for last-write-wins).
    public var appleNoteSyncedAt: Date?
    public init(id: UUID = UUID(), text: String, pinned: Bool = false, taskId: UUID? = nil, blockId: UUID? = nil,
                eventId: String? = nil, subjectTitle: String? = nil, goalId: UUID? = nil, sessionId: UUID? = nil, now: Date = Date()) {
        self.id = id; self.text = text; self.pinned = pinned; self.taskId = taskId; self.blockId = blockId
        self.eventId = eventId; self.subjectTitle = subjectTitle; self.goalId = goalId; self.sessionId = sessionId
        self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
    /// First non-empty line without Markdown markers.
    public var headline: String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.replacingOccurrences(of: #"^(#+\s*|-\s*\[[ xX]\]\s*|[-*]\s+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "*", with: "")
    }
}

public enum FeedbackRating: String, Codable, Sendable, CaseIterable { case workedWell, okay, didntWork }
public enum FeedbackTagGroup: String, Codable, Sendable, CaseIterable { case timeOfDay, environment, approach }

/// "How did it go?" after a task, block or focus session. Never prompted; the user adds it.
public struct TaskFeedback: Record {
    public var id: UUID
    public var taskId: UUID?
    public var blockId: UUID?
    public var sessionId: UUID?
    public var goalId: UUID?
    /// The title it was given for, and its normalised key so repeat tasks of the same name share history.
    public var title: String
    public var titleKey: String
    public var rating: FeedbackRating
    /// "What made it work?"
    public var note: String
    /// Tags like "Morning", "Phone away", "Timeboxed", keyed by group.
    public var tags: [String]
    public var date: Date
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), taskId: UUID? = nil, blockId: UUID? = nil, sessionId: UUID? = nil, goalId: UUID? = nil,
                title: String, titleKey: String, rating: FeedbackRating, note: String = "", tags: [String] = [],
                date: Date = Date(), now: Date = Date()) {
        self.id = id; self.taskId = taskId; self.blockId = blockId; self.sessionId = sessionId; self.goalId = goalId
        self.title = title; self.titleKey = titleKey; self.rating = rating; self.note = note; self.tags = tags; self.date = date
        self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
}

/// Journal entry templates. Stored on `Reflection.template` as the raw value.
public enum JournalTemplate: String, Codable, Sendable, CaseIterable, Identifiable {
    case free, morning, evening, weekly, custom
    public var id: String { rawValue }
}

public extension Reflection {
    /// Template-specific fields live in `answers` (e.g. "win", "blocker", "lesson", "gratitude", "feelGoodIf").
    var templateKind: JournalTemplate? { template.flatMap(JournalTemplate.init(rawValue:)) }
}

/// A saved search ("smart list"), pinned in the sidebar. `query` uses the search token syntax, e.g. "is:overdue".
public struct SmartList: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var query: String
    public var symbol: String
    public init(id: UUID = UUID(), name: String, query: String, symbol: String = "line.3.horizontal.decrease") {
        self.id = id; self.name = name; self.query = query; self.symbol = symbol
    }
    public static let defaults: [SmartList] = [
        SmartList(id: UUID(uuidString: "5A000000-0000-0000-0000-000000000001")!, name: "Overdue", query: "is:overdue", symbol: "exclamationmark.circle"),
        SmartList(id: UUID(uuidString: "5A000000-0000-0000-0000-000000000002")!, name: "Due this week", query: "due:this-week is:open", symbol: "calendar"),
        SmartList(id: UUID(uuidString: "5A000000-0000-0000-0000-000000000003")!, name: "Unscheduled", query: "is:unscheduled", symbol: "calendar.badge.plus"),
    ]
}

public enum FeedbackCardMode: String, Codable, Sendable, CaseIterable { case always, focusOnly, never }

extension GoalPriority {
    /// User-facing label; the raw values (`must`, `worth`) are stored data and never change.
    public var displayName: String {
        switch self {
        case .must: "Core"
        case .worth: "Secondary"
        }
    }
}
