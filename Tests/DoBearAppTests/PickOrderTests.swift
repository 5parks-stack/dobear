import XCTest
@testable import DoBear

final class PickOrderTests: XCTestCase {
  func testArrowsMovePastTheNextTickedTask() {
    let ids = (0..<5).map { _ in UUID() }, picked = Set([ids[0], ids[2], ids[4]])
    XCTAssertEqual(PickOrder.moved(ids[4], by: -1, in: ids, picked: picked), [ids[0], ids[1], ids[4], ids[2], ids[3]])
    XCTAssertEqual(PickOrder.moved(ids[0], by: 1, in: ids, picked: picked), [ids[1], ids[2], ids[0], ids[3], ids[4]])
    XCTAssertEqual(PickOrder.moved(ids[0], by: -1, in: ids, picked: picked), ids)
    XCTAssertEqual(PickOrder.moved(ids[4], by: 1, in: ids, picked: picked), ids)
  }

  func testTopThingLeadsUntilTheOwnerReorders() {
    let ids = (0..<4).map { _ in UUID() }
    XCTAssertEqual(PickOrder.list(ids, order: [], top: ids[2]), [ids[2], ids[0], ids[1], ids[3]])
    XCTAssertEqual(PickOrder.list(ids, order: [ids[1], UUID(), ids[2], ids[0]], top: ids[2]), [ids[1], ids[2], ids[0], ids[3]], "gone ones drop out, new ones go last")
  }

  /// Every button that asks Coach says so; the ones on DoBear's own rules don't.
  @MainActor func testCoachButtonsNameCoach() {
    for c in CoachCapability.allCases {
      XCTAssertEqual(c.title.contains("Coach"), ![.catchUp, .replanDay].contains(c), c.title)
      XCTAssertFalse(c.asked.contains("Coach"), c.asked)
    }
  }
}
