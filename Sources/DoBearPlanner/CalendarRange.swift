import Foundation
import DoBearCore

/// The hours a calendar day column shows. By default the user's work hours (whole hours, the end may run past
/// midnight for overnight windows); "Show whole day" shows 0:00 to 24:00.
///
/// Columns never overlap: the hours between one column's end and the next one's start (the "gap") are split at
/// their midpoint, and every item belongs to exactly one column by its start time (`homeDay`). An item whose
/// home column does not show its hours is counted as "earlier" or "later" for that column, never dropped.
public struct CalendarRange: Hashable, Sendable {
  /// Minutes from the column day's midnight; both on whole hours. `endMinute` may exceed 1440.
  public let startMinute: Int
  public let endMinute: Int
  public init(startMinute: Int, endMinute: Int) {
    self.startMinute = startMinute
    self.endMinute = endMinute
  }
  public static let wholeDay = CalendarRange(startMinute: 0, endMinute: 1440)

  public var hours: Int { (endMinute - startMinute) / 60 }
  public var startHour: Int { startMinute / 60 }
  public var isWholeDay: Bool { self == .wholeDay }
  /// Minutes between this column's end and the next column's start.
  var gapMinutes: Int { max(0, 1440 - (endMinute - startMinute)) }
  /// Where one column's ownership of time begins, relative to its midnight (the gap is split in half).
  var homeStartMinute: Int { startMinute - gapMinutes / 2 }

  /// The visible range for work hours. Start rounds down and end rounds up to a whole hour; a window of a day
  /// or more (or `wholeDay`) shows midnight to midnight.
  public static func visible(work: WorkHours, wholeDay: Bool) -> CalendarRange {
    if wholeDay { return .wholeDay }
    let start = max(0, min(1439, work.startMinute)) / 60 * 60
    let end = (work.effectiveEndMinute + 59) / 60 * 60
    guard end - start < 1440, end - start >= 60 else { return .wholeDay }
    return CalendarRange(startMinute: start, endMinute: end)
  }

  /// A positive scroll delta pulls past the top. Nil means normal scrolling.
  public static func pulledEdge(delta: Double, offset: Double, lower: Double, upper: Double) -> Bool? {
    if delta > 0 && offset <= lower + 1 { return true }
    if delta < 0 && offset >= upper - 1 { return false }
    return nil
  }

  /// This range grown (to whole hours) so every timed item homed in one of `days` is fully visible.
  /// Ranges spanning a day or more become `wholeDay`. Repeats until stable, since growing moves home boundaries.
  public func expanded(toInclude items: [(start: Date, end: Date)], days: [Date], calendar: Calendar) -> CalendarRange {
    var r = self
    let dayStarts = Set(days.map { calendar.startOfDay(for: $0) })
    for _ in 0..<4 {
      guard !r.isWholeDay else { return r }
      var lo = r.startMinute, hi = r.endMinute
      for item in items where item.end > item.start {
        let home = r.homeDay(of: item.start, calendar: calendar)
        guard dayStarts.contains(home) else { continue }
        let s = Int(floor(Self.gridMinutes(from: home, to: item.start, calendar: calendar)))
        let e = Int(ceil(Self.gridMinutes(from: home, to: item.end, calendar: calendar)))
        lo = min(lo, max(0, s) / 60 * 60)
        hi = max(hi, (e + 59) / 60 * 60)
      }
      let next = hi - lo >= 1440 ? CalendarRange.wholeDay : CalendarRange(startMinute: lo, endMinute: hi)
      if next == r { return r }
      r = next
    }
    return r
  }

  /// The grid has a row for each clock hour, even on days with 23 or 25 elapsed hours.
  public static func gridMinutes(from start: Date, to end: Date, calendar: Calendar) -> Double {
    let zone = calendar.timeZone
    let shift = zone.secondsFromGMT(for: end) - zone.secondsFromGMT(for: start)
    return (end.timeIntervalSince(start) + Double(shift)) / 60
  }

  public static func gridDate(_ minutes: Int, from start: Date, calendar: Calendar) -> Date {
    let date = start.addingTimeInterval(Double(minutes) * 60)
    let zone = calendar.timeZone
    guard zone.secondsFromGMT(for: start) != zone.secondsFromGMT(for: date) else { return date }
    let origin = calendar.component(.hour, from: start) * 60 + calendar.component(.minute, from: start)
    let target = origin + minutes
    let base = target < 0 ? calendar.startOfDay(for: start).addingTimeInterval(-1) : start
    let seconds = start.timeIntervalSinceReferenceDate - floor(start.timeIntervalSinceReferenceDate / 60) * 60
    return clock(target < 0 ? target + 1440 : target, day: base, calendar: calendar).addingTimeInterval(seconds)
  }

  /// The concrete span the column of `day` shows.
  public func interval(on day: Date, calendar: Calendar) -> DateInterval {
    if isWholeDay { return calendar.dateInterval(of: .day, for: day)! }
    return DateInterval(start: clock(startMinute, day: day, calendar: calendar),
                        end: clock(endMinute, day: day, calendar: calendar))
  }

  /// The column day (midnight) an instant belongs to. The cut is a local clock time.
  public func homeDay(of date: Date, calendar: Calendar) -> Date {
    let day = calendar.startOfDay(for: date)
    if homeStartMinute == 0 { return day }
    if homeStartMinute < 0 {
      return date >= clock(1440 + homeStartMinute, day: day, calendar: calendar)
        ? calendar.dateInterval(of: .day, for: date)!.end : day
    }
    return date < clock(homeStartMinute, day: day, calendar: calendar)
      ? calendar.startOfDay(for: day.addingTimeInterval(-1)) : day
  }

  /// Query exactly the time owned by this column.
  public func homeInterval(on day: Date, calendar: Calendar) -> DateInterval {
    let origin = homeStartMinute < 0 ? calendar.startOfDay(for: day).addingTimeInterval(-1) : day
    let shift = homeStartMinute < 0 ? 1440 + homeStartMinute : homeStartMinute
    return WorkHours.workDay(for: origin, shiftMinutes: shift, calendar: calendar)
  }

  public enum Placement: Equatable, Sendable { case visible, earlier, later, elsewhere }

  /// Where an item sits relative to the column of `day`.
  public func placement(start: Date, end: Date, on day: Date, calendar: Calendar) -> Placement {
    guard calendar.isDate(homeDay(of: start, calendar: calendar), inSameDayAs: day) else { return .elsewhere }
    let r = interval(on: day, calendar: calendar)
    if end > r.start && start < r.end { return .visible }
    return end <= r.start ? .earlier : .later
  }
}
