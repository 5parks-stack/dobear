import XCTest

@testable import DoBearAI

/// Background Coach: a request survives tab switches, its reply lands in the chat it came from, unread clears on
/// viewing, and stop or failure leaves the message with a retry.
final class CoachChatStateTests: XCTestCase {
  func testReplyWhileViewingLandsAndStaysRead() {
    var s = CoachChatState()
    s.setViewing(true)
    let m = UUID()
    let t = s.begin(message: m)
    XCTAssertEqual(s.pending, m)
    XCTAssertTrue(s.settle(t, .replied))
    XCTAssertNil(s.pending)
    XCTAssertFalse(s.unread)
    XCTAssertFalse(s.failed.contains(m))
  }

  func testReplyAfterTabSwitchLandsAndMarksUnreadUntilViewed() {
    var s = CoachChatState()
    s.setViewing(true)
    let t = s.begin(message: UUID())
    s.setViewing(false)  // the owner moves to another tab while the reply loads
    XCTAssertTrue(s.isCurrent(t))
    XCTAssertTrue(s.settle(t, .replied))
    XCTAssertTrue(s.unread)
    s.setViewing(true)
    XCTAssertFalse(s.unread)
  }

  func testFailureAwayOffersRetryAndMarksUnread() {
    var s = CoachChatState()
    let m = UUID()
    let t = s.begin(message: m)
    XCTAssertTrue(s.settle(t, .failed))
    XCTAssertTrue(s.failed.contains(m))
    XCTAssertTrue(s.unread)
    XCTAssertNil(s.inFlight)
  }

  func testStopOffersRetryWithoutUnreadAndDropsLateReply() {
    var s = CoachChatState()
    s.setViewing(true)
    let m = UUID()
    let t = s.begin(message: m)
    XCTAssertTrue(s.settle(t, .cancelled))
    XCTAssertTrue(s.failed.contains(m))
    XCTAssertFalse(s.unread)
    // The provider answers after Stop: nothing lands, nothing changes.
    XCTAssertFalse(s.settle(t, .replied))
    XCTAssertTrue(s.failed.contains(m))
  }

  func testCancelWhileAwayIsNotUnread() {
    var s = CoachChatState()
    let t = s.begin(message: UUID())
    s.settle(t, .cancelled)
    XCTAssertFalse(s.unread)
  }

  func testReplyAfterNewChatIsDropped() {
    var s = CoachChatState()
    let old = s.begin(message: UUID())
    s.reset()  // "New chat" while the reply is still on its way
    XCTAssertFalse(s.isCurrent(old))
    XCTAssertFalse(s.settle(old, .replied))
    XCTAssertFalse(s.settle(old, .failed))
    XCTAssertTrue(s.failed.isEmpty)
    XCTAssertFalse(s.unread)
  }

  func testNewChatClearsUnreadAndFailures() {
    var s = CoachChatState()
    let t = s.begin(message: UUID())
    s.settle(t, .failed)
    XCTAssertTrue(s.unread)
    let before = s.chatID
    s.reset()
    XCTAssertNotEqual(s.chatID, before)
    XCTAssertTrue(s.failed.isEmpty)
    XCTAssertFalse(s.unread)
  }

  func testNewerRequestSupersedesWaitingMessage() {
    var s = CoachChatState()
    let first = UUID(), second = UUID()
    let a = s.begin(message: first)  // waiting at an unsent preview
    let b = s.begin(message: second)
    XCTAssertTrue(s.failed.contains(first))
    XCTAssertFalse(s.settle(a, .replied))
    XCTAssertTrue(s.settle(b, .replied))
    XCTAssertFalse(s.failed.contains(second))
  }

  func testRetryClearsFailedAndSucceeds() {
    var s = CoachChatState()
    s.setViewing(true)
    let m = UUID()
    s.settle(s.begin(message: m), .failed)
    XCTAssertTrue(s.failed.contains(m))
    let again = s.begin(message: m)
    XCTAssertFalse(s.failed.contains(m))
    XCTAssertTrue(s.settle(again, .replied))
    XCTAssertTrue(s.failed.isEmpty)
  }

  func testSettledTwiceOnlyCountsOnce() {
    var s = CoachChatState()
    let m = UUID()
    let t = s.begin(message: m)
    XCTAssertTrue(s.settle(t, .replied))
    XCTAssertFalse(s.settle(t, .failed))  // a stray failure callback after the reply
    XCTAssertFalse(s.failed.contains(m))
  }

  func testCapabilityRequestWithoutMessage() {
    var s = CoachChatState()
    let t = s.begin()
    XCTAssertNil(s.pending)
    XCTAssertTrue(s.settle(t, .failed))
    XCTAssertTrue(s.failed.isEmpty)
    XCTAssertTrue(s.unread)
  }

  func testLocalResultAwayMarksUnread() {
    var s = CoachChatState()
    s.setViewing(true)
    s.deliveredLocally()
    XCTAssertFalse(s.unread)
    s.setViewing(false)
    s.deliveredLocally()
    XCTAssertTrue(s.unread)
  }

  func testForgetRemovesRetry() {
    var s = CoachChatState()
    let m = UUID()
    s.settle(s.begin(message: m), .failed)
    s.forget(m)
    XCTAssertTrue(s.failed.isEmpty)
  }
}
