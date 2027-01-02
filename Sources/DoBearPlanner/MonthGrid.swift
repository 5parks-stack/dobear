import Foundation

/// The cells of a month grid (Journal): the weekday letters, blanks before the 1st, then every day of the month.
/// They share one lazy grid, so every id must be unique across all three; SwiftUI drops cells with repeated ids.
public enum MonthGrid {
    public enum Content: Equatable, Sendable {
        case weekday(String)
        case blank
        /// The start of the day, and its number in the month.
        case day(Date, Int)
    }

    public struct Cell: Identifiable, Equatable, Sendable {
        public let id: Int
        public let content: Content
    }

    /// Cells in reading order, seven to a row, starting on the calendar's first weekday.
    public static func cells(for month: Date, calendar: Calendar) -> [Cell] {
        guard let first = calendar.dateInterval(of: .month, for: month)?.start,
              let days = calendar.range(of: .day, in: .month, for: first) else { return [] }
        let symbols = calendar.veryShortWeekdaySymbols
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        var contents: [Content] = (0..<7).map { .weekday(symbols[($0 + calendar.firstWeekday - 1) % 7]) }
        contents += Array(repeating: .blank, count: lead)
        contents += days.enumerated().compactMap { i, number in
            calendar.date(byAdding: .day, value: i, to: first).map { .day(calendar.startOfDay(for: $0), number) }
        }
        return contents.enumerated().map { Cell(id: $0.offset, content: $0.element) }
    }
}
