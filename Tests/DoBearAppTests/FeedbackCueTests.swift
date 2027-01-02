import DoBearCore
import XCTest
@testable import DoBear

@MainActor final class FeedbackCueTests: XCTestCase {
  func testCuePriorityAndMapping() {
    typealias Event = Feedback.Event
    XCTAssertEqual(Event.suggestion.cue, .accept)
    XCTAssertEqual(Event.move.cue, .move)
    XCTAssertLessThan(Event.move, Event.suggestion)
    for event in [Event.part, .habit, .task, .milestone, .review, .goal] {
      XCTAssertEqual(event.cue, .complete)
      XCTAssertLessThan(Event.suggestion, event)
    }
  }

  func testMoveRequiresExistingUnfinishedBlockChangingStart() {
    let now = Date()
    let block = Block(title: "Read", start: now, end: now.addingTimeInterval(600))
    var edit = block
    edit.title = "Write"
    XCTAssertFalse(Feedback.moved([], [block]))
    XCTAssertFalse(Feedback.moved([block], []))
    XCTAssertFalse(Feedback.moved([block], [edit]))
    edit.start.addTimeInterval(60)
    XCTAssertTrue(Feedback.moved([block], [edit]))
    edit.completedAt = now
    XCTAssertFalse(Feedback.moved([block], [edit]))
  }

  func testThreeAudibleCuesWithCleanEdgesAndHeadroom() {
    XCTAssertEqual(Cue.allCases.count, 3)
    for cue in Cue.allCases {
      let samples = (0..<Int(cue.duration * 44100)).map { cue.sample(Double($0) / 44100) }
      XCTAssertEqual(samples.first, 0)
      XCTAssertLessThan(abs(samples.last!), 0.001)
      let peak = samples.map { abs($0) }.max()!
      XCTAssertGreaterThan(peak, 0.1)
      XCTAssertLessThan(peak, 0.8)
    }
  }
}
