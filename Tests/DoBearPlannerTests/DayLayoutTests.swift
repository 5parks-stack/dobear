import Foundation
import DoBearCore
import XCTest

@testable import DoBearPlanner

final class DayLayoutTests: XCTestCase {
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func item(_ id: String, _ s: Int, _ e: Int) -> DayLayout.Item {
    .init(id: id, start: t0.addingTimeInterval(Double(s) * 60), end: t0.addingTimeInterval(Double(e) * 60))
  }

  func testResizeRoundsOnlyMovement() {
    func duration(_ original: Int, _ delta: Double, precise: Bool = false) -> Double {
      DayLayout.resizedEnd(start: t0, end: t0.addingTimeInterval(Double(original) * 60),
                           deltaMinutes: delta, precise: precise).timeIntervalSince(t0) / 60
    }
    XCTAssertEqual(duration(55, 9), 65)
    XCTAssertEqual(duration(65, -4), 60)
    XCTAssertEqual(duration(92, 0.6), 92)
    XCTAssertEqual(duration(92, 6), 97)
    XCTAssertEqual(duration(120, -3.2, precise: true), 117)
    XCTAssertEqual(duration(30, -40), 5)
    XCTAssertEqual(duration(3, -10), 3)
  }

  func testPackOverlapsIntoColumns() {
    let slots = DayLayout.pack([item("a", 0, 60), item("b", 15, 45), item("c", 30, 90), item("d", 120, 150)])
    XCTAssertEqual(slots["a"], .init(column: 0, columns: 3))
    XCTAssertEqual(slots["b"]?.column, 1)
    XCTAssertEqual(slots["c"]?.column, 2)
    XCTAssertEqual(slots["d"], .init(column: 0, columns: 1))
  }

  func testColumnReuseAfterEnd() {
    let slots = DayLayout.pack([item("a", 0, 30), item("b", 0, 60), item("c", 30, 60)])
    XCTAssertEqual(slots["c"]?.column, slots["a"]?.column)
    XCTAssertEqual(slots["c"]?.columns, 2)
  }

  func testVisibleColumnsAndSnap() {
    XCTAssertEqual(DayLayout.visibleColumns(total: 5, width: 120, minWidth: 44), 2)
    XCTAssertEqual(DayLayout.visibleColumns(total: 1, width: 10, minWidth: 44), 1)
    XCTAssertEqual(DayLayout.snap(minutes: 22), 15)
    XCTAssertEqual(DayLayout.snap(minutes: 23), 30)
  }

  func testFocusCreditOnlyWithoutSession() {
    let task = UUID()
    let credited = FocusCredit.session(
      title: "Write", taskId: task, blockId: nil, goalId: nil, minutes: 15, completedAt: t0, sessions: [])
    XCTAssertEqual(credited?.credited, true)
    XCTAssertEqual(credited?.plannedMinutes, 15)
    XCTAssertEqual(credited.map { $0.end!.timeIntervalSince($0.start) }, 900)
    XCTAssertNil(
      FocusCredit.session(
        title: "Write", taskId: task, blockId: nil, goalId: nil, minutes: 15, completedAt: t0,
        sessions: [credited!]))
  }
}
