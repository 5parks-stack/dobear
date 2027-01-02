import Foundation

extension Season {
    /// The last day of the season. `end` is the first moment after the season (12 weeks from Monday 2 November end at
    /// midnight on Monday 25 January), so anything that prints or sends an end date uses this: Sunday 24 January.
    public var lastDay: Date { Self.lastDay(start: start, end: end) }

    public static func lastDay(start: Date, end: Date, calendar: Calendar = AppCalendar.current) -> Date {
        max(calendar.startOfDay(for: start), calendar.startOfDay(for: end.addingTimeInterval(-1)))
    }
}
