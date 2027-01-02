import XCTest
@testable import DoBearPlanner

final class GoalSumsTests: XCTestCase {
  func testSessionsThatMissTheTarget() {
    let short = GoalSums.shortfall(target: 23, unit: "gym sessions", sessions: 3, weekMinutes: 225, days: 42)
    XCTAssertEqual(short, .init(unit: .sessions, target: 23, reached: 18, weekly: 4))
    XCTAssertNil(GoalSums.shortfall(target: 23, unit: "gym sessions", sessions: 4, weekMinutes: 300, days: 42))
    XCTAssertNil(GoalSums.shortfall(target: 18, unit: "workouts", sessions: 3, weekMinutes: 225, days: 42))
    XCTAssertEqual(GoalSums.shortfall(target: 36, unit: "classes", sessions: 2, weekMinutes: 120, days: 84)?.weekly, 3)
  }

  func testHoursAndUnitsTheCalendarCannotCount() {
    XCTAssertEqual(GoalSums.shortfall(target: 50, unit: "hours", sessions: 0, weekMinutes: 360, days: 42),
                   .init(unit: .hours, target: 50, reached: 36, weekly: 8.5))
    for unit in ["customers", "pages", "kg", ""] {
      XCTAssertNil(GoalSums.shortfall(target: 500, unit: unit, sessions: 3, weekMinutes: 180, days: 42), unit)
    }
    XCTAssertNil(GoalSums.shortfall(target: nil, unit: "sessions", sessions: 3, weekMinutes: 180, days: 42))
    XCTAssertNil(GoalSums.shortfall(target: 23, unit: "sessions", sessions: 0, weekMinutes: 180, days: 42))
  }

  func testRaisedHoursStayComfortable() {
    XCTAssertEqual(GoalSums.raised(20, to: 26, total: 28.75, free: 111), 26)
    XCTAssertEqual(GoalSums.raised(10, to: 20, total: 20, free: 40), 14, "Stops at 24 of 40 hours")
    XCTAssertNil(GoalSums.raised(10, to: 20, total: 24, free: 40))
    XCTAssertNil(GoalSums.raised(10, to: 9, total: 10, free: 100))
    XCTAssertEqual(GoalSums.raised(10, to: 12, total: 10, free: nil), 12)
  }

  func testReplacingOnlyWholeNumbers() {
    XCTAssertEqual(GoalSums.replacing(23, with: 18, in: "Go 23 times by 2023, 23.5 kg, 1,230"), "Go 18 times by 2023, 23.5 kg, 1,230")
    XCTAssertTrue(GoalSums.mentions(23, in: "23 sessions."))
    XCTAssertFalse(GoalSums.mentions(23, in: "2300 sessions"))
  }
}
