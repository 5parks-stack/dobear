import DoBearCore
import XCTest

@testable import DoBear

@MainActor final class HabitReminderTests: XCTestCase {
  private let cal = AppCalendar.current
  /// When the reminders would ring over the coming days.
  private func rings(_ wanted: HabitReminders.Wanted, from start: Date, days: Int) -> [Date] {
    wanted.times.flatMap { time in
      (0..<days).compactMap { n -> Date? in
        let day = cal.date(byAdding: .day, value: n, to: start)!
        let d = cal.dateComponents([.year, .month, .day, .weekday], from: day)
        if let w = time.at.weekday, w != d.weekday { return nil }
        if let y = time.at.year, (y, time.at.month, time.at.day) != (d.year, d.month, d.day) { return nil }
        return cal.date(bySettingHour: time.at.hour!, minute: time.at.minute!, second: 0, of: day)
      }
    }.sorted()
  }

  func testADoneOrRestedHabitStaysQuietOnlyThatDay() {
    for start in [DateComponents(year: 2027, month: 1, day: 4), DateComponents(year: 2026, month: 12, day: 30), DateComponents(year: 2027, month: 3, day: 27)] {
      let today = cal.date(from: start)!
      for base in [Habit(title: "Walk", reminderMinute: 1080), Habit(title: "Swim", schedule: .weekdays, weekdays: [1, 2, 4, 7], reminderMinute: 480)] {
        let usual = rings(HabitReminders.Wanted(base, now: today)!, from: today, days: 15)
        var done = base, rest = base
        done.completions[today] = 1
        rest.skips.insert(today)
        for h in [done, rest] {
          let left = rings(HabitReminders.Wanted(h, now: today.addingTimeInterval(3600))!, from: today, days: 15)
          XCTAssertEqual(left, usual.filter { !cal.isDate($0, inSameDayAs: today) }, "only today is left out, and nothing rings twice")
        }
      }
    }
  }

  func testAPartlyDoneCountStillReminds() {
    let today = cal.startOfDay(for: Date())
    var h = Habit(title: "Water", target: .count, targetValue: 8, reminderMinute: 900)
    h.completions[today] = 3
    XCTAssertNil(HabitReminders.Wanted(h)!.quietDay)
    h.completions[today] = 8
    XCTAssertEqual(HabitReminders.Wanted(h)!.quietDay, today)
  }
}
