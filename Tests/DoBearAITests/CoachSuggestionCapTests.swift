import XCTest

@testable import DoBearAI

final class CoachSuggestionCapTests: XCTestCase {
  func testCapsTotalAtEight() {
    let k = CoachSuggestionCap.keep(nudgeWeights: [90, 85, 80, 75], recWeights: [68, 67, 62, 61, 60, 52, 51])
    XCTAssertEqual(k.nudges.count + k.recs.count, 8)
  }

  func testInterleavesByPriorityNotNudgesFirst() {
    let k = CoachSuggestionCap.keep(nudgeWeights: [50, 45], recWeights: [68, 67, 62], limit: 3)
    XCTAssertEqual(k.recs, [0, 1, 2])
    XCTAssertEqual(k.nudges, [])
  }

  func testTiesFavourNudgesAndKeepOrder() {
    let k = CoachSuggestionCap.keep(nudgeWeights: [60, 60], recWeights: [60, 60], limit: 3)
    XCTAssertEqual(k.nudges, [0, 1]); XCTAssertEqual(k.recs, [0])
  }

  func testUnderLimitKeepsEverything() {
    let k = CoachSuggestionCap.keep(nudgeWeights: [70], recWeights: [60, 59])
    XCTAssertEqual(k.nudges, [0]); XCTAssertEqual(k.recs, [0, 1])
  }
}
