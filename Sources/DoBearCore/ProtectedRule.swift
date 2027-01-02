import Foundation

/// A repeating protected window ("Tue and Thu 09:00–11:00, for Goal X"). It is stored as a rule, not a fixed list of
/// blocks: `ProtectedWindows.sync` keeps the next few weeks of blocks in place from it, so protection never runs out,
/// and each occurrence is placed at the rule's clock time on its own day, so it stays at 09:00 when the clocks change.
public struct ProtectedRule: Record {
    public var id: UUID
    /// Calendar weekdays (1 = Sunday … 7 = Saturday).
    public var weekdays: Set<Int>
    /// Clock times, minutes from midnight. An end at or before the start runs past midnight.
    public var startMinute: Int
    public var endMinute: Int
    /// No occurrences before this day.
    public var startDay: Date
    public var protectedGoalId: UUID?
    public var protectedMilestoneId: UUID?
    public var protectedTaskId: UUID?
    public var releasesUnusedTime: Bool?
    public var blockingPresetID: UUID?
    /// Days whose occurrence was changed or removed on its own ("This one"); the rule leaves them alone.
    public var skippedDays: Set<Date>?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(id: UUID = UUID(), weekdays: Set<Int>, startMinute: Int, endMinute: Int, startDay: Date, now: Date = Date()) {
        self.id = id; self.weekdays = weekdays; self.startMinute = startMinute; self.endMinute = endMinute
        self.startDay = startDay; self.createdAt = now; self.updatedAt = now
    }

    /// The goal the window is tinted with.
    public var minutes: Int { endMinute > startMinute ? endMinute - startMinute : endMinute + 1440 - startMinute }
}
