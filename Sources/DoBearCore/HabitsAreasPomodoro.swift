import Foundation

// MARK: - Pomodoro (round 5b, additive)

public enum PomodoroPhaseKind: String, Codable, Sendable { case work, shortBreak, longBreak }

/// One phase of a pomodoro session, as offsets (seconds of active, unpaused time) from the start.
public struct PomodoroPhase: Hashable, Sendable {
    public var index: Int
    public var kind: PomodoroPhaseKind
    /// 1-based round this phase belongs to (a break belongs to the round it follows).
    public var round: Int
    public var start: Double
    public var end: Double
    public var isBreak: Bool { kind != .work }
    public var length: Double { end - start }
}

/// Pomodoro timing stored on a focus session. Focus time counts only work phases.
public struct PomodoroConfig: Codable, Hashable, Sendable {
    public var workMinutes: Int
    public var breakMinutes: Int
    public var rounds: Int
    public var longBreakMinutes: Int
    /// A long break after every N rounds (0 = never).
    public var longBreakEvery: Int
    /// Lift app/site blocking during breaks. Ignored for locked sessions.
    public var relaxBlockingOnBreaks: Bool
    /// Filled in when the session ends.
    public var roundsCompleted: Int?
    public init(workMinutes: Int = 25, breakMinutes: Int = 5, rounds: Int = 4, longBreakMinutes: Int = 15, longBreakEvery: Int = 4,
                relaxBlockingOnBreaks: Bool = false, roundsCompleted: Int? = nil) {
        self.workMinutes = workMinutes; self.breakMinutes = breakMinutes; self.rounds = rounds
        self.longBreakMinutes = longBreakMinutes; self.longBreakEvery = longBreakEvery
        self.relaxBlockingOnBreaks = relaxBlockingOnBreaks; self.roundsCompleted = roundsCompleted
    }
    public static let classic = PomodoroConfig(workMinutes: 25, breakMinutes: 5, rounds: 4, longBreakMinutes: 15, longBreakEvery: 4)
    public static let long = PomodoroConfig(workMinutes: 50, breakMinutes: 10, rounds: 3, longBreakMinutes: 20, longBreakEvery: 0)

    /// Work, break, work, … with no break after the final round.
    public var phases: [PomodoroPhase] {
        var out = [PomodoroPhase](), t = 0.0
        let n = max(1, rounds)
        for r in 1...n {
            let w = Double(max(1, workMinutes)) * 60
            out.append(.init(index: out.count, kind: .work, round: r, start: t, end: t + w)); t += w
            guard r < n else { break }
            let isLong = longBreakEvery > 0 && r % longBreakEvery == 0
            let b = Double(max(0, isLong ? longBreakMinutes : breakMinutes)) * 60
            if b > 0 { out.append(.init(index: out.count, kind: isLong ? .longBreak : .shortBreak, round: r, start: t, end: t + b)); t += b }
        }
        return out
    }
    public var totalSeconds: Double { phases.last?.end ?? 0 }
    public var totalMinutes: Int { Int((totalSeconds / 60).rounded()) }
    /// The phase running after `elapsed` active seconds; nil once the session is over.
    public func phase(atElapsed elapsed: Double) -> PomodoroPhase? {
        phases.first { elapsed >= $0.start && elapsed < $0.end }
    }
    /// Seconds spent in work phases within the first `elapsed` active seconds.
    public func workSeconds(elapsed: Double) -> Double {
        phases.filter { $0.kind == .work }.reduce(0) { $0 + max(0, min(elapsed, $1.end) - $1.start) }
    }
    /// Work phases fully finished after `elapsed` active seconds.
    public func completedRounds(elapsed: Double) -> Int {
        phases.filter { $0.kind == .work && elapsed >= $0.end - 0.5 }.count
    }
}

// MARK: - Life areas

public struct LifeArea: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// Palette index into Theme.goalColors (0...7).
    public var colorIndex: Int
    public var order: Int
    /// Optional weekly target in hours (e.g. Health 5h).
    public var weeklyTargetHours: Double?
    public init(id: UUID = UUID(), name: String, colorIndex: Int, order: Int, weeklyTargetHours: Double? = nil) {
        self.id = id; self.name = name; self.colorIndex = colorIndex; self.order = order; self.weeklyTargetHours = weeklyTargetHours
    }
    /// Stable ids so defaults survive until the user edits them.
    public static let defaults: [LifeArea] = [
        ("Work", 0, "A0000000-0000-0000-0000-000000000001"), ("Health", 2, "A0000000-0000-0000-0000-000000000002"),
        ("Personal", 5, "A0000000-0000-0000-0000-000000000003"), ("Learning", 4, "A0000000-0000-0000-0000-000000000004"),
        ("Relationships", 3, "A0000000-0000-0000-0000-000000000005"),
    ].enumerated().map { i, a in LifeArea(id: UUID(uuidString: a.2)!, name: a.0, colorIndex: a.1, order: i) }
}

public extension AppSettings {
    /// Life areas in display order (defaults until edited).
    var areas: [LifeArea] { (lifeAreas ?? LifeArea.defaults).sorted { $0.order < $1.order } }
}

// MARK: - Habits

public enum HabitScheduleKind: String, Codable, Sendable, CaseIterable { case daily, weekdays, timesPerWeek }
public enum HabitTargetKind: String, Codable, Sendable, CaseIterable { case check, count, minutes }

public struct Habit: Record {
    public var id: UUID
    public var title: String
    public var goalId: UUID?
    public var areaId: UUID?
    public var schedule: HabitScheduleKind
    /// Calendar weekday numbers (1 = Sunday … 7 = Saturday) for `.weekdays`.
    public var weekdays: Set<Int>
    /// N for `.timesPerWeek`.
    public var timesPerWeek: Int
    public var target: HabitTargetKind
    /// Count or minutes needed for a day to count (ignored for `.check`).
    public var targetValue: Double
    /// Routine/task title that auto-checks the habit when a matching session, block or task is completed.
    public var link: String?
    public var colorIndex: Int
    /// Start-of-day → value (1 for a check, a count, or minutes). Manual entries override auto-check.
    public var completions: [Date: Double]
    /// Rest days that neither count nor break the streak.
    public var skips: Set<Date>
    /// Minutes from midnight for an optional local reminder.
    public var reminderMinute: Int?
    /// How long one session takes (the length of its generated task). nil = the minutes target, or 15.
    public var durationMinutes: Int?
    public var sessionMinutes: Int { durationMinutes ?? (target == .minutes ? max(5, Int(targetValue)) : 15) }
    public var archived: Bool
    public var order: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), title: String, goalId: UUID? = nil, areaId: UUID? = nil, schedule: HabitScheduleKind = .daily,
                weekdays: Set<Int> = [], timesPerWeek: Int = 3, target: HabitTargetKind = .check, targetValue: Double = 1,
                link: String? = nil, colorIndex: Int = 0, completions: [Date: Double] = [:], skips: Set<Date> = [],
                reminderMinute: Int? = nil, archived: Bool = false, order: Int = 0, now: Date = Date()) {
        self.id = id; self.title = title; self.goalId = goalId; self.areaId = areaId; self.schedule = schedule; self.weekdays = weekdays
        self.timesPerWeek = timesPerWeek; self.target = target; self.targetValue = targetValue; self.link = link
        self.colorIndex = colorIndex; self.completions = completions; self.skips = skips; self.reminderMinute = reminderMinute
        self.archived = archived; self.order = order; self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
}
