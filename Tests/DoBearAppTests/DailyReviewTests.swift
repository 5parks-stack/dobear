import XCTest
import DoBearCore
@testable import DoBear

@MainActor final class DailyReviewTests: XCTestCase {
  func testTheTopThingPickedInTheReviewReplacesTheOldOne() {
    let cal = AppCalendar.current, day = cal.startOfDay(for: Date(timeIntervalSince1970: 1_798_000_000))
    let earlier = cal.date(byAdding: .day, value: -1, to: day)!
    var tasks = [TaskItem(title: "Old"), TaskItem(title: "New"), TaskItem(title: "Yesterday’s")]
    tasks[0].topThingDay = day
    tasks[2].topThingDay = earlier
    ReviewDigest.setTop(tasks[1].id, on: day, in: &tasks, calendar: cal)
    XCTAssertEqual(tasks.map(\.topThingDay), [nil, day, earlier])
    ReviewDigest.setTop(nil, on: day, in: &tasks, calendar: cal)
    XCTAssertEqual(tasks.map(\.topThingDay), [nil, nil, earlier])
  }
}
