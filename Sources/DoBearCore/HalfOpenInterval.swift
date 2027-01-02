import Foundation

public extension DateInterval {
    /// Whether a moment falls in this day, week or period. Half-open: the end is the first moment of the *next* one,
    /// so midnight next Monday isn't "this week". `DateInterval.contains` counts the end; don't use it for this.
    func includes(_ date: Date) -> Bool { start <= date && date < end }
}
