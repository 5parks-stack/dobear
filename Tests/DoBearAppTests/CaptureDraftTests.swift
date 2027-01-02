import XCTest
@testable import DoBear
import DoBearPlanner

@MainActor final class CaptureDraftTests: XCTestCase {
  func testOfflineDraftKeepsTheDateRemovedFromItsTitle() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for words in ["Call tomorrow", "Call tomorrow at 3pm", "Call tomorrow due Friday"] {
      let parsed = QuickCaptureParser.parse(words, now: now)
      let expected = try XCTUnwrap(parsed.dueDate ?? parsed.date)
      XCTAssertEqual(QuickCaptureView.draft(parsed).dueDate, expected, words)
    }
  }
}
