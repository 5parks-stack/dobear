import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Quick capture's Schedule: the day or time typed is the one booked.
final class PickedTimeTests: XCTestCase {
  let cal = Calendar(identifier: .gregorian)
  // Friday 18 December 2026; the 19th is a Saturday.
  func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
  }
  func input() -> PlanningInput {
    var p = PlanningInput(interval: DateInterval(start: at(18, 0), end: at(26, 0)), now: at(18, 11), calendar: cal)
    p.preferences.workDays = [2, 3, 4, 5, 6]
    return p
  }
  let task = TaskItem(title: "Van", estimateMinutes: 60)

  func testATimeOnADayOffIsBookedThen() {
    XCTAssertEqual(FindTime.picked(at(19, 10), for: task, input: input()), .book(DateInterval(start: at(19, 10), end: at(19, 11)), "The time you picked"))
    XCTAssertEqual(FindTime.picked(at(18, 21), for: task, input: input()), .book(DateInterval(start: at(18, 21), end: at(18, 22)), "The time you picked"), "after work")
  }
  func testOnlyADayStaysOnThatDay() throws {
    guard case .book(let slot, _) = FindTime.picked(at(19, 0), for: task, input: input()) else { return XCTFail("a Saturday has room") }
    XCTAssertTrue(cal.isDate(slot.start, inSameDayAs: at(19, 0)))
    guard case .book(let today, _) = FindTime.picked(at(18, 0), for: task, input: input()) else { return XCTFail("today has room") }
    XCTAssertGreaterThanOrEqual(today.start, at(18, 11))
    XCTAssertTrue(cal.isDate(today.start, inSameDayAs: at(18, 0)))
  }
  func testATakenOrPastTimeIsNotBookedElsewhere() {
    var p = input()
    p.blocks = [Block(title: "Class", start: at(19, 9, 30), end: at(19, 10, 30))]
    XCTAssertEqual(FindTime.picked(at(19, 10), for: task, input: p), .taken("Class"))
    XCTAssertEqual(FindTime.picked(at(18, 9), for: task, input: p), .gone)
    XCTAssertEqual(FindTime.picked(at(17, 0), for: task, input: p), .gone)
    p.blocks = [Block(title: "Trip", start: at(19, 0), end: at(20, 0))]
    XCTAssertEqual(FindTime.picked(at(19, 0), for: task, input: p), .full)
  }
}
