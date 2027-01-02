import XCTest

@testable import DoBearAI

final class CoachAskTests: XCTestCase {
  private func bold(_ t: String) -> [String] { CoachAsk.parts(t).filter(\.asks).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) } }

  func testTheClosingQuestionStandsOnItsOwn() {
    let p = CoachAsk.parts("Tuesday has 1.5 hours booked. Today has nine Workout blocks from 9:00 AM to 1:30 PM, which I'd take off; want me to propose both changes?")
    XCTAssertEqual(p, [.init(text: "Tuesday has 1.5 hours booked. Today has nine Workout blocks from 9:00 AM to 1:30 PM, which I'd take off.\n\n", asks: false),
                       .init(text: "Want me to propose both changes?", asks: true)])
  }
  func testSayThisIsBoldInTheMiddle() {
    XCTAssertEqual(bold("I left the blocks, because you need to ask; say \"take them off\" and I'll propose it.\n1 task has no booking (Essay). Shall I find time for it?"),
                   ["say \"take them off\" and I'll propose it.", "Shall I find time for it?"])
  }
  func testPlainRepliesStayPlain() {
    for t in ["I'd move the essay to Friday at 9:00.", "- One\n- Two", "", "They say it is due Friday."] { XCTAssertEqual(bold(t), [], t) }
    let list = "I'd move:\n- Essay: Tue\n- Quiz: Wed"
    XCTAssertEqual(CoachAsk.parts(list).map(\.text).joined(), list)
    XCTAssertEqual(bold("**Which one?**"), ["Which one?"])
  }
}
