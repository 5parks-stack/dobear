import DoBearCore
import XCTest
@testable import DoBearPlanner

/// Credited hours are kept between questions. A changed record must never get the old answer.
final class RecentAnswersTests: XCTestCase {
  func testAChangeAlwaysGetsAFreshAnswer() {
    let day = Date(timeIntervalSinceReferenceDate: 820_000_000)
    let goal = UUID()
    var blocks = (0..<40).map { i -> Block in
      let from = day.addingTimeInterval(Double(i) * 7200)
      var b = Block(title: "\(i)", goalId: goal, start: from, end: from.addingTimeInterval(3600))
      b.completedAt = b.end
      return b
    }
    func hours() -> Double { Analytics.goalHours(goal: goal, blocks: blocks, sessions: [], tasks: []) }
    XCTAssertEqual(hours(), 40, accuracy: 0.001)
    for i in 0..<40 {
      // Changed in place, removed and put back, and rebuilt: the same length every time.
      if i % 3 == 0 { blocks[i].end = blocks[i].start.addingTimeInterval(1800) }
      if i % 3 == 1 { let b = blocks.remove(at: i); blocks.insert(b, at: i); blocks[i].completedAt = nil }
      if i % 3 == 2 { blocks = blocks.map { var b = $0; if b.id == blocks[i].id { b.goalId = nil }; return b } }
      let expected = blocks.filter { $0.completedAt != nil && $0.goalId == goal }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) / 3600 }
      XCTAssertEqual(hours(), expected, accuracy: 0.001, "after change \(i)")
    }
  }
}
