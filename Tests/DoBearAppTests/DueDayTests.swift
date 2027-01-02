import SwiftUI
import XCTest
@testable import DoBear
@testable import DoBearCore
import DoBearPlanner

/// A due day is a whole day, and only a click sets one.
@MainActor final class DueDayTests: XCTestCase {
  override func tearDown() async throws { AppClock.override = nil }

  private func env() -> AppEnvironment {
    let env = AppEnvironment(store: DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("due-\(UUID()).json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    return env
  }

  func testATaskTypedIntoTodayHasTheWholeDay() {
    let env = env(), cal = env.calendar
    AppClock.override = cal.date(from: DateComponents(year: 2039, month: 3, day: 8, hour: 14, minute: 20))!
    let day = cal.startOfDay(for: AppClock.now), typed = day.addingTimeInterval(86_400 * 3)
    XCTAssertEqual(TaskListPane.due(nil, key: TaskRailKey.today, env: env), day)
    XCTAssertEqual(TaskListPane.due(typed, key: TaskRailKey.today, env: env), typed)
    XCTAssertNil(TaskListPane.due(nil, key: TaskRailKey.inbox, env: env))
  }

  func testOpeningTheDatePickerSetsNothing() {
    let env = env(), cal = env.calendar
    let day = cal.startOfDay(for: AppClock.now)
    for due in [nil, cal.date(byAdding: .day, value: 4, to: day), cal.date(byAdding: .hour, value: 15, to: day)] {
      var task = TaskItem(title: "Call"); task.dueDate = due
      env.store.mutate { $0.tasks = [task] }
      var closed = false
      let host = NSHostingView(rootView: TaskDatePicker(task: task) { closed = true }.environmentObject(env.store))
      let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 260, height: 420), styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      for _ in 0..<10 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); host.layoutSubtreeIfNeeded() }
      XCTAssertEqual(env.store.task(task.id)?.dueDate, due)
      XCTAssertFalse(closed, "\(due as Any)")
      window.contentView = nil
    }
  }

  /// Planned at 9, opened again after work: the morning's hours are gone, so the sheet offers the evening.
  func testPlanTodayOpenedAgainInTheEveningStartsFromNow() {
    let day = env().calendar.startOfDay(for: AppClock.now)
    func at(_ h: Double) -> Date { day.addingTimeInterval(h * 3600) }
    let today = DateInterval(start: day, end: at(24)), work = DateInterval(start: at(9), end: at(17))
    func hours(_ from: Date, _ until: Date, _ now: Double) -> [Date] {
      let r = TodayView.planHours(from: from, until: until, now: at(now), today: today, work: work, dayOff: false)
      return [r.0, r.1]
    }
    XCTAssertEqual(hours(at(0), .distantPast, 8), [at(9), at(17)])
    XCTAssertEqual(hours(at(9), at(17), 19), [at(19), at(21)])
    XCTAssertEqual(hours(at(9), at(20), 15), [at(15), at(20)], "hours chosen earlier are kept, from now on")
    XCTAssertEqual(hours(at(18), at(20), 15), [at(18), at(20)])
    XCTAssertEqual(hours(at(0), .distantPast, 23.5), [at(23.5), at(24)])
  }

  /// Today left open overnight, or an arrow key pressed on it: a new event is still for today.
  func testNewEventsFromTodayAreForToday() {
    let env = env(), cal = env.calendar
    env.period = .today
    env.selectedDate = cal.date(byAdding: .day, value: -1, to: AppClock.now)!
    XCTAssertTrue(cal.isDateInToday(env.shownDay))
    env.period = .day
    XCTAssertEqual(env.shownDay, env.selectedDate)
    env.screen = .tasks
    XCTAssertTrue(cal.isDateInToday(env.shownDay))
  }
}
