import Foundation

// MARK: - Planner preferences (work with AI off)

/// A daily window in minutes from midnight (0..<1440).
///
/// Overnight rule: `endMinute <= startMinute` means the window ends on the **next** calendar day,
/// e.g. start 600 / end 120 is 10:00 → 02:00. The stored values stay in 0..<1440, so old JSON decodes
/// unchanged. Free time always spills into the next calendar day. Whether the after-midnight part counts for
/// the previous work day (capacity, "today", rollover) is `PlannerPreferences.lateHoursCountForPreviousDay`.
public struct WorkHours: Codable, Hashable, Sendable {
    /// Minutes from midnight.
    public var startMinute: Int
    public var endMinute: Int
    public init(startMinute: Int = Defaults.workStartMinute, endMinute: Int = Defaults.workEndMinute) { self.startMinute = startMinute; self.endMinute = endMinute }

    /// True when the window ends after midnight on the next day.
    public var isOvernight: Bool { endMinute <= startMinute }
    /// End in minutes from the start of the day the window starts on (may exceed 1440).
    public var effectiveEndMinute: Int { isOvernight ? endMinute + 1440 : endMinute }
    /// Minutes the window runs past midnight (0 for same-day windows).
    public var spillMinutes: Int { max(0, effectiveEndMinute - 1440) }

    /// A calendar day's midnight-to-midnight range, both ends shifted by `shiftMinutes`.
    /// Consecutive work days never overlap, so nothing is counted twice.
    public static func workDay(for day: Date, shiftMinutes: Int, calendar: Calendar) -> DateInterval {
        let start = calendar.startOfDay(for: day)
        let next = calendar.dateInterval(of: .day, for: day)!.end
        // Use the same local clock as window(on:calendar:), including on 23 and 25 hour days.
        guard shiftMinutes > 0 else { return DateInterval(start: start, end: next) }
        func boundary(_ date: Date) -> Date {
            let day = calendar.date(byAdding: .day, value: shiftMinutes / 1440, to: date)!
            return calendar.date(bySettingHour: (shiftMinutes % 1440) / 60, minute: shiftMinutes % 60, second: 0, of: day)!
        }
        return DateInterval(start: boundary(start), end: boundary(next))
    }
    /// The concrete work window starting on `day`.
    public func window(on day: Date, calendar: Calendar) -> DateInterval {
        let start = calendar.startOfDay(for: day)
        func at(_ m: Int) -> Date {
            let d = calendar.date(byAdding: .day, value: m / 1440, to: start)!
            return calendar.date(bySettingHour: (m % 1440) / 60, minute: m % 60, second: 0, of: d)!
        }
        return DateInterval(start: at(max(0, startMinute)), end: at(max(0, effectiveEndMinute)))
    }
    /// "2:00 AM (next day)" style label for a minute of this window's end.
    public static func label(minute: Int, nextDay: Bool) -> String {
        let base = TimeFormat.minuteLabel(minute)
        return nextDay ? base + " (next day)" : base
    }
}

public enum FocusHoursMode: String, Codable, Sendable { case automatic, custom }
public enum WorkStyle: String, Codable, Sendable { case mix, finishFirst }

public struct MealBreak: Codable, Hashable, Sendable {
    public var title: String
    public var minute: Int
    public var minutes: Int
}

public struct PlannerPreferences: Codable, Hashable, Sendable {
    // Optional backing fields keep pre-preference stores decodable. An explicit Automatic
    // overrides the legacy inference even when the saved fallback hours are custom.
    private var savedFocusMode: FocusHoursMode?
    private var savedStyle: WorkStyle?
    private var savedEnergyAware: Bool?
    private var savedLeavePastEventsAlone: Bool?
    public var leavePastEventsAlone: Bool {
        get { savedLeavePastEventsAlone ?? false }
        set { savedLeavePastEventsAlone = newValue }
    }
    private var answeredPlanning: Bool?
    public var focusMode: FocusHoursMode {
        get {
            savedFocusMode ?? (deepWorkStartMinute == Defaults.focusStart && deepWorkEndMinute == Defaults.focusEnd
                ? Defaults.focusMode : .custom)
        }
        set { savedFocusMode = newValue }
    }
    public var workStyle: WorkStyle {
        get { savedStyle ?? Defaults.workStyle }
        set { savedStyle = newValue }
    }
    public var energyAware: Bool {
        get { savedEnergyAware ?? Defaults.energyAware }
        set { savedEnergyAware = newValue }
    }
    public var planningAnswered: Bool { answeredPlanning ?? Defaults.planningAnswered }
    public mutating func answerPlanning(style: WorkStyle? = nil, energy: Bool? = nil) {
        if let style { workStyle = style }
        if let energy { energyAware = energy }
        answeredPlanning = true
    }

    /// Calendar weekday numbers (1 = Sunday ... 7 = Saturday) that are working days.
    public var workDays: Set<Int>
    public var meals: [MealBreak]?
    /// True = "Avoid mealtimes" is off; the times stay for when it's turned back on.
    public var mealsOff: Bool?
    public var avoidsMeals: Bool {
        get { mealsOff != true && !(meals ?? []).isEmpty }
        set {
            mealsOff = newValue ? nil : true
            if newValue, (meals ?? []).isEmpty { meals = Defaults.meals }
        }
    }
    /// Time the planner leaves alone when it picks a slot. Never an event: it isn't drawn, copied to a calendar, or in
    /// the way of anything placed by hand.
    public func protectedMeals(in range: DateInterval, calendar: Calendar,
                               events: [ExternalEvent] = [], blocks: [Block] = []) -> [(String, DateInterval)] {
        guard avoidsMeals, let meals else { return [] }
        var occupied = events.filter { $0.occupiesTime && $0.end > $0.start && planningEvent($0) != nil }
            .map { DateInterval(start: $0.start, end: $0.end) }
        occupied += blocks.filter { !$0.isDeleted && $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) }
        var day = calendar.startOfDay(for: range.start)
        // A break after midnight belongs to the shift that started the previous day.
        if hours.spillMinutes > 0 || weekdayHours != nil {
            day = calendar.startOfDay(for: day.addingTimeInterval(-1))
        }
        var result: [(String, DateInterval)] = []
        while day < range.end {
            let next = calendar.dateInterval(of: .day, for: day)!.end
            defer { day = next }
            guard isWorking(day, calendar: calendar) else { continue }
            let shift = hours(on: day, calendar: calendar)
            let work = shift.window(on: day, calendar: calendar)
            for meal in meals where meal.minutes > 0 {
                let date = meal.minute < shift.spillMinutes ? next : day
                guard let start = calendar.date(bySettingHour: meal.minute / 60, minute: meal.minute % 60, second: 0, of: date) else { continue }
                let end = start.addingTimeInterval(Double(meal.minutes) * 60)
                guard start >= work.start, end <= work.end else { continue }
                let length = end.timeIntervalSince(start)
                let limit: TimeInterval = 90 * 60
                let busy = occupied.filter { $0.end > start.addingTimeInterval(-limit) && $0.start < end.addingTimeInterval(limit) }
                // The nearest full gap starts at the requested time or touches a commitment. Prefer later on ties.
                let choices = [start] + busy.flatMap { [$0.end, $0.start.addingTimeInterval(-length)] }
                let ordered = choices.sorted {
                    let a = abs($0.timeIntervalSince(start)), b = abs($1.timeIntervalSince(start))
                    return a == b ? $0 > $1 : a < b
                }
                guard let slot = ordered.first(where: { from in
                    let to = from.addingTimeInterval(length)
                    return abs(from.timeIntervalSince(start)) <= limit && from >= work.start && to <= work.end
                        && !busy.contains { $0.start < to && $0.end > from }
                }) else { continue }
                let span = DateInterval(start: slot, duration: length)
                occupied.append(span)
                if span.start < range.end && span.end > range.start { result.append((meal.title, span)) }
            }
        }
        return result
    }
    public var workFreeOccurrences: [String: Bool]?
    public func planningEvent(_ event: ExternalEvent) -> ExternalEvent? {
        guard event.available != true, event.declinedOrCancelled != true else { return nil }
        if event.isAllDay && event.busyAllDay == true && workFreeOccurrences?[event.id] == false { return nil }
        return event
    }
    public var remindersOutsideWork: Bool?
    public func isWorkTime(_ now: Date, calendar: Calendar) -> Bool {
        [now, calendar.date(byAdding: .day, value: -1, to: now)!].contains { day in
            let window = hours(on: day, calendar: calendar).window(on: day, calendar: calendar)
            return isWorking(day, calendar: calendar) && window.start <= now && now < window.end
        }
    }
    public var weekdayHours: [Int: WorkHours]?
    public func hours(on day: Date, calendar: Calendar) -> WorkHours {
        weekdayHours?[calendar.component(.weekday, from: day)] ?? hours
    }
    public var hours: WorkHours
    /// Preferred deep-work window, minutes from midnight. Learned peak hours override when enough data exists.
    public var deepWorkStartMinute: Int
    public var deepWorkEndMinute: Int
    public var bufferMinutes: Int
    public var minChunkMinutes: Int
    /// When true (nil = `Defaults.lateHoursCountForPreviousDay`), hours after midnight in an overnight window (e.g. 00:00–02:00 of 10:00 → 02:00)
    /// count toward the previous day's work day everywhere: Today, the Top Thing, reviews, capacity, rollover and
    /// insights. When false, every screen switches day at midnight. Settings › Work › After midnight.
    public var lateHoursCountForPreviousDay: Bool?
    /// Optional (nil/false = off): the Day, 3-day and Week grids show only the work hours; true shows all 24.
    public var showWholeDay: Bool?
    /// Rest days (start of each calendar day; nil = none). The planner never places blocks on them, and
    /// streaks and pace treat them as neutral. Set by applying a rest-day `ChangeSet`.
    public var restDays: Set<Date>?
    public func isRestDay(_ date: Date, calendar: Calendar) -> Bool {
        restDays?.contains(calendar.startOfDay(for: date)) ?? false
    }
    /// A working day that isn't a rest day: the one rule every planner, review and "plan next" path uses.
    public func isWorking(_ day: Date, calendar: Calendar) -> Bool {
        workDays.contains(calendar.component(.weekday, from: day)) && !isRestDay(day, calendar: calendar)
    }
    /// The first working day after `day` (start of day), within two weeks; nil when no day in that span works.
    public func nextWorkingDay(after day: Date, calendar: Calendar) -> Date? {
        var d = calendar.startOfDay(for: day)
        for _ in 0..<14 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: d) else { return nil }
            d = calendar.startOfDay(for: next)
            if isWorking(d, calendar: calendar) { return d }
        }
        return nil
    }
    /// Spill used to shift work-day boundaries: the window's spill when the opt-in is on, else 0.
    public var workDayShiftMinutes: Int { (lateHoursCountForPreviousDay ?? Defaults.lateHoursCountForPreviousDay) ? hours.spillMinutes : 0 }
    /// The work day "today" means at `date`, honouring the After midnight setting. Every screen uses this.
    public func today(at date: Date, calendar: Calendar) -> DateInterval {
        workDay(for: anchorDay(containing: date, calendar: calendar), calendar: calendar)
    }
    /// The work day for `day`'s calendar date (the calendar day unless the opt-in is on).
    public func workDay(for day: Date, calendar: Calendar) -> DateInterval {
        guard weekdayHours != nil, lateHoursCountForPreviousDay ?? Defaults.lateHoursCountForPreviousDay else {
            return WorkHours.workDay(for: day, shiftMinutes: workDayShiftMinutes, calendar: calendar)
        }
        let midnight = calendar.startOfDay(for: day)
        func boundary(_ date: Date) -> Date {
            let previous = calendar.date(byAdding: .day, value: -1, to: date)!
            guard isWorking(previous, calendar: calendar) else { return date }
            return max(date, hours(on: previous, calendar: calendar).window(on: previous, calendar: calendar).end)
        }
        return DateInterval(start: boundary(midnight), end: boundary(calendar.dateInterval(of: .day, for: day)!.end))
    }
    /// The calendar day whose work day contains `date`.
    public func anchorDay(containing date: Date, calendar: Calendar) -> Date {
        let midnight = calendar.startOfDay(for: date)
        return date < workDay(for: midnight, calendar: calendar).start ? calendar.startOfDay(for: midnight.addingTimeInterval(-1)) : midnight
    }
    /// Deep-work window as `WorkHours`; same overnight rule (end <= start means next day).
    public var deepWork: WorkHours { WorkHours(startMinute: deepWorkStartMinute, endMinute: deepWorkEndMinute) }
    /// Do not move anything starting within this many minutes from now.
    public var freezeHorizonMinutes: Int
    /// Plain-language rules the planner (and the coach) must respect, e.g. "No deep work after 18:00".
    public var rules: [String]
    /// What the owner asked Coach to remember (additive, optional). See `PlanRule`.
    public var savedRules: [PlanRule]?
    /// Storage for "Split long tasks automatically" (Q9; nil = `Defaults.splitLongTasks`).
    public var autoSplit: Bool?
    /// On: tasks that can't fit whole are split into parts of at least `minChunkMinutes`, at most two a day.
    /// Off (default): tasks stay whole and the plan asks "Split into 2 parts?" on each task that doesn't fit.
    public var splitLongTasksAutomatically: Bool {
        get { autoSplit ?? Defaults.splitLongTasks }
        set { autoSplit = newValue }
    }
    public init(workDays: Set<Int> = Defaults.workDays, hours: WorkHours = WorkHours(), deepWorkStartMinute: Int = Defaults.focusStart,
                deepWorkEndMinute: Int = Defaults.focusEnd, bufferMinutes: Int = Defaults.appointmentPadding, minChunkMinutes: Int = 25, freezeHorizonMinutes: Int = Defaults.freezeMinutes,
                rules: [String] = [], lateHoursCountForPreviousDay: Bool? = nil, showWholeDay: Bool? = nil) {
        self.showWholeDay = showWholeDay
        self.lateHoursCountForPreviousDay = lateHoursCountForPreviousDay
        self.workDays = workDays; self.hours = hours; self.deepWorkStartMinute = deepWorkStartMinute; self.deepWorkEndMinute = deepWorkEndMinute
        self.bufferMinutes = bufferMinutes; self.minChunkMinutes = minChunkMinutes; self.freezeHorizonMinutes = freezeHorizonMinutes; self.rules = rules
    }
}

// MARK: - Auto-apply (opt-in per change type)

public struct AutoApplyPreferences: Codable, Hashable, Sendable {
    public var rolloverUnfinished: Bool
    public var moveOwnBlocksIntoFreeTime: Bool
    /// Storage for the one user-facing switch "Replan missed work automatically" (Q7). nil = derived from the two
    /// older switches, which stay stored for compatibility and are written together with it.
    public var replanMissed: Bool?
    public init(rolloverUnfinished: Bool = false, moveOwnBlocksIntoFreeTime: Bool = false) {
        self.rolloverUnfinished = rolloverUnfinished; self.moveOwnBlocksIntoFreeTime = moveOwnBlocksIntoFreeTime
    }
    /// "Replan missed work automatically" (default off). On: the quiet background pass moves missed work with undo and
    /// the daily missed-work review is not shown. Off: the daily review lists missed blocks instead.
    public var replanMissedAutomatically: Bool {
        get { replanMissed ?? (rolloverUnfinished || moveOwnBlocksIntoFreeTime) }
        set { replanMissed = newValue; rolloverUnfinished = newValue; moveOwnBlocksIntoFreeTime = newValue }
    }
}

// MARK: - Focus / blocking

public struct BlockPreset: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var apps: [String]        // bundle identifiers
    public func hasTargets(excluding ownID: String?, sitesEnabled: Bool) -> Bool {
        apps.contains { !$0.isEmpty && $0 != ownID } ||
          (sitesEnabled && domains.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }
    public var appNames: [String: String] // bundleId -> display name
    public var domains: [String]
    public init(id: UUID = UUID(), name: String, apps: [String] = [], appNames: [String: String] = [:], domains: [String] = []) {
        self.id = id; self.name = name; self.apps = apps; self.appNames = appNames; self.domains = domains
    }
}

public struct FocusPreferences: Codable, Hashable, Sendable {
    public var presets: [BlockPreset]           // no defaults: user builds during onboarding
    public var defaultBlocking: BlockingMode
    public var defaultSound: FocusSound
    /// Apps that count as on-plan during focus (e.g. Xcode, Notion). Learned + editable.
    public var onPlanApps: [String]
    /// Apps never recorded (password managers etc.).
    public var privateApps: [String]
    public var showFloatingWidget: Bool
    public var blockReminderLeadSeconds: Int
    /// Last pomodoro setup used in the start sheet; nil = continuous timer by default.
    public var pomodoro: PomodoroConfig?
    public var usePomodoro: Bool?
    /// The bear that sits with you during focus sessions; nil = on.
    public var desktopBear: Bool?
    public var showsBear: Bool { desktopBear != false }
    /// What opens when a task's time starts: a small card (the default), the Start focus window, or nothing.
    public enum TaskStart: String, Codable, CaseIterable, Sendable { case card, focus, nothing }
    public var taskStart: TaskStart?
    public var atTaskStart: TaskStart { taskStart ?? .card }
    /// The timer folds into the bear once it is at its desk; nil = on.
    public var bearHoldsTimer: Bool?
    public var bearTakesTimer: Bool { showsBear && bearHoldsTimer != false }
    public enum BearSize: String, Codable, CaseIterable, Sendable { case small, medium, large }
    public var bearSize: BearSize?
    public init(presets: [BlockPreset] = [], defaultBlocking: BlockingMode = .soft, defaultSound: FocusSound = .off,
                onPlanApps: [String] = [], privateApps: [String] = FocusPreferences.defaultPrivateApps,
                showFloatingWidget: Bool = true, blockReminderLeadSeconds: Int = 120) {
        self.presets = presets; self.defaultBlocking = defaultBlocking; self.defaultSound = defaultSound; self.onPlanApps = onPlanApps
        self.privateApps = privateApps; self.showFloatingWidget = showFloatingWidget; self.blockReminderLeadSeconds = blockReminderLeadSeconds
    }
    public static let defaultPrivateApps = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.apple.keychainaccess",
        "com.apple.Passwords", "com.dashlane.dashlanephonefinal", "me.proton.pass.electron", "com.lastpass.LastPass",
    ]
}

// MARK: - AI

public enum AIProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case claudeCode, codex, lmStudio
    public var id: String { rawValue }
    public var displayName: String {
        switch self { case .claudeCode: "Claude"; case .codex: "Codex"; case .lmStudio: "LM Studio" }
    }
    public var runsOnDevice: Bool { self == .lmStudio }
}

/// What the coach may see, per kind of data.
public enum DataCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case goals, tasks, calendar, focusEnergy, appActivity, journal
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .goals: "Goals"; case .tasks: "Tasks"; case .calendar: "Calendar"
        case .focusEnergy: "Focus & energy"; case .appActivity: "App activity"; case .journal: "Journal"
        }
    }
}

/// off = never sent. basic = minimal form (e.g. calendar busy-only, task titles+estimates, journal entries the user picks). full = everything in that category.
public enum ShareLevel: String, Codable, Sendable, CaseIterable { case off, basic, full }

public enum ReminderWording: String, Codable, Sendable, CaseIterable {
    case off = "Off", reflective = "Reflective only", all = "All reminders"
}

public struct AISettings: Codable, Hashable, Sendable {
    /// The default provider value alone does not mean the user has chosen one.
    public var morningBriefing: Bool?
    public var reminderWording: ReminderWording?
    public var standingActions: [String: String]?
    public var coachRules: String?
    public var providerChosen: Bool?
    public var needsSetup: Bool { !enabled && providerChosen != true }
    public var enabled: Bool
    public var provider: AIProviderKind
    public var sharing: [DataCategory: ShareLevel]
    public var privateGoalIds: Set<UUID>
    public var privateCalendarIds: Set<String>
    public var privateTags: Set<String>
    public var askBeforeSending: Bool
    public var lmStudioBaseURL: String
    public var lmStudioModel: String?
    /// "Labels only": the coach sees codes and numbers, never user-written text (nil = off). Read through `isLabelsOnly`.
    public var labelsOnly: Bool?
    /// Optional to keep existing settings files compatible.
    public var smartModel: Bool?
    public var isSmartModel: Bool { smartModel ?? false }
    public var isLabelsOnly: Bool { labelsOnly ?? false }
    /// Claude Code model alias passed as `--model` (nil = Claude Code's default).
    public var claudeModel: String?
    public init(enabled: Bool = false, provider: AIProviderKind = .claudeCode,
                sharing: [DataCategory: ShareLevel] = [.goals: .full, .tasks: .basic, .calendar: .basic, .focusEnergy: .full, .appActivity: .off, .journal: .off],
                privateGoalIds: Set<UUID> = [], privateCalendarIds: Set<String> = [], privateTags: Set<String> = [],
                askBeforeSending: Bool = true, lmStudioBaseURL: String = "http://localhost:1234/v1", lmStudioModel: String? = nil, labelsOnly: Bool? = nil) {
        self.labelsOnly = labelsOnly
        self.enabled = enabled; self.provider = provider; self.sharing = sharing; self.privateGoalIds = privateGoalIds
        self.privateCalendarIds = privateCalendarIds; self.privateTags = privateTags; self.askBeforeSending = askBeforeSending
        self.lmStudioBaseURL = lmStudioBaseURL; self.lmStudioModel = lmStudioModel
    }
    public func level(_ c: DataCategory) -> ShareLevel { enabled ? (sharing[c] ?? .off) : .off }
}

public struct AIRequestLogEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var skill: String
    public var provider: AIProviderKind
    /// Human-readable lines of exactly what was shared, e.g. ["Goals: Get 50 paying customers, Pass the cloud exam", "Calendar: 12 busy times, no titles"].
    public var sharedSummary: [String]
    public var characterCount: Int
    public var outcome: String
    public init(id: UUID = UUID(), date: Date = Date(), skill: String, provider: AIProviderKind, sharedSummary: [String], characterCount: Int, outcome: String) {
        self.id = id; self.date = date; self.skill = skill; self.provider = provider; self.sharedSummary = sharedSummary
        self.characterCount = characterCount; self.outcome = outcome
    }
}

// MARK: - App-wide settings

public struct AppSettings: Codable, Hashable, Sendable {
    public var onboardingCompleted: Bool
    public var userName: String
    public var planner: PlannerPreferences
    public var autoApply: AutoApplyPreferences
    public var focus: FocusPreferences
    public var ai: AISettings
    /// EKCalendar identifier of the "DoBear" calendar blocks are written to.
    private enum CodingKeys: String, CodingKey {
        case onboardingCompleted, userName, planner, autoApply, focus, ai, visibleCalendarIds, hiddenCalendars, freeCalendars, followUpCalendars, remindersListId, syncReminders, syncAppleNotes, showInMenuBar, openAtLogin, lifeAreas, smartLists, feedbackCard, journalCustomPrompts, themeName, accentName, profilePhoto
        case doBearCalendarId = "onTrackCalendarId" // legacy-name
    }
    public var doBearCalendarId: String?
    /// Legacy allow-list (empty = all). Superseded by `hiddenCalendarIds`; migrated and cleared by `migrateCalendarVisibility`.
    public var visibleCalendarIds: Set<String>
    /// Storage for `hiddenCalendarIds` (optional so older stores decode).
    public var freeCalendars: Set<String>?
    public func keepsBusy(_ id: String) -> Bool { freeCalendars?.contains(id) != true }
    /// Calendars whose events are followed by "Any follow-ups?" on Today (optional, nil = none). See `FollowUpRule`.
    public var followUpCalendars: Set<String>?
    public func asksFollowUps(_ id: String) -> Bool { followUpCalendars?.contains(id) == true }
    public var hiddenCalendars: Set<String>?
    /// EKCalendar identifiers whose events are hidden everywhere. New calendars are shown by default.
    public var hiddenCalendarIds: Set<String> {
        get { hiddenCalendars ?? [] }
        set { hiddenCalendars = newValue.isEmpty ? nil : newValue }
    }
    /// Whether events from calendar `id` are shown (the "hide all" switch is separate, in the app).
    public func isCalendarVisible(_ id: String) -> Bool { !hiddenCalendarIds.contains(id) }
    /// One-time migration from the legacy allow-list: every known calendar not in it becomes hidden, then the list
    /// is cleared. Needs the calendar list, so the app runs it at the first fetch. Returns true when it changed anything.
    @discardableResult
    public mutating func migrateCalendarVisibility(knownCalendarIds: [String]) -> Bool {
        guard !visibleCalendarIds.isEmpty, !knownCalendarIds.isEmpty else { return false }
        hiddenCalendarIds.formUnion(Set(knownCalendarIds).subtracting(visibleCalendarIds))
        visibleCalendarIds = []
        return true
    }
    /// Reminders list used for two-way task sync (nil = default list).
    public var remindersListId: String?
    public var syncReminders: Bool
    /// Two-way sync with a "DoBear" folder in Apple Notes (nil = off).
    public var syncAppleNotes: Bool?
    public var showInMenuBar: Bool
    public var openAtLogin: Bool
    /// User-edited life areas (nil = `LifeArea.defaults`). Read through `areas`.
    public var lifeAreas: [LifeArea]?
    /// Saved searches pinned in the sidebar (nil = `SmartList.defaults`). Read through `smartListsOrDefault`.
    public var smartLists: [SmartList]?
    /// When the "Add feedback" affordance appears (nil = always).
    public var feedbackCard: FeedbackCardMode?
    /// Prompts of the user's custom journal template (nil = default prompts).
    public var journalCustomPrompts: [String]?
    /// Theme and accent as saved names (nil = `Defaults`; the accent may be "#RRGGBB"). Read through `look` (AppLook.swift).
    public var themeName: String?
    public var accentName: String?
    /// The picture at the top of Settings › General: a small square JPEG (nil = none). Shown only there.
    public var profilePhoto: Data?
    public var smartListsOrDefault: [SmartList] { smartLists ?? SmartList.defaults }
    public var feedbackMode: FeedbackCardMode { feedbackCard ?? .always }
    public init(onboardingCompleted: Bool = false, userName: String = "", planner: PlannerPreferences = PlannerPreferences(),
                autoApply: AutoApplyPreferences = AutoApplyPreferences(), focus: FocusPreferences = FocusPreferences(), ai: AISettings = AISettings(),
                doBearCalendarId: String? = nil, visibleCalendarIds: Set<String> = [], remindersListId: String? = nil, syncReminders: Bool = true,
                showInMenuBar: Bool = true, openAtLogin: Bool = true) {
        self.onboardingCompleted = onboardingCompleted; self.userName = userName; self.planner = planner; self.autoApply = autoApply
        self.focus = focus; self.ai = ai; self.doBearCalendarId = doBearCalendarId; self.visibleCalendarIds = visibleCalendarIds
        self.remindersListId = remindersListId; self.syncReminders = syncReminders; self.showInMenuBar = showInMenuBar; self.openAtLogin = openAtLogin
    }
}

