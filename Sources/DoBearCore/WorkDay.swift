import Foundation

extension WorkHours {
  /// Midnight of the work day `date` belongs to. Inside the after-midnight tail of an overnight window
  /// (e.g. 00:30 with 11:00 → 01:00) that is yesterday; otherwise `date`'s own day.
  public func workDay(containing date: Date, calendar: Calendar) -> Date {
    let midnight = calendar.startOfDay(for: date)
    guard spillMinutes > 0,
          date < Self.workDay(for: midnight, shiftMinutes: spillMinutes, calendar: calendar).start else { return midnight }
    return calendar.startOfDay(for: midnight.addingTimeInterval(-1))
  }

  /// The span "today" covers at `date`: the work day's midnight to midnight, shifted past an overnight window's
  /// spill so its after-midnight tail stays with the day it started on. Plain midnight to midnight otherwise.
  public func todaySpan(containing date: Date, calendar: Calendar) -> DateInterval {
    WorkHours.workDay(for: workDay(containing: date, calendar: calendar), shiftMinutes: spillMinutes, calendar: calendar)
  }
}
