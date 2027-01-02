import AppKit
import XCTest

@testable import DoBear

/// Markdown markers show only on the line being edited. Hiding them never changes the stored text.
@MainActor final class LiveNoteMarkersTests: XCTestCase {
  private let text = "## Plan\n**Bold** and *soft*\n[Site](https://example.com) here\n- [ ] Task"

  private func editor() -> LiveNSTextView {
    let view = LiveNSTextView.make(style: LiveTextStyle(markdown: true))
    view.setFrameSize(NSSize(width: 400, height: 300))
    view.load(text)
    return view
  }
  /// The characters that take no glyph.
  private func hidden(_ view: LiveNSTextView) -> String {
    let ns = view.string as NSString
    var out = ""
    for i in 0..<ns.length where view.textStorage?.attribute(.liveHidden, at: i, effectiveRange: nil) != nil {
      out += ns.substring(with: NSRange(location: i, length: 1))
    }
    return out
  }

  func testMarkersAreHiddenAwayFromTheCaretAndTheTextIsUnchanged() {
    let view = editor()
    XCTAssertEqual(hidden(view), "## ******[](https://example.com)")
    XCTAssertEqual(view.string, text)
    let bold = (text as NSString).range(of: "Bold")
    view.setSelectedRange(NSRange(location: bold.location, length: 0))
    view.showMarkers(focused: true)
    XCTAssertEqual(hidden(view), "## [](https://example.com)", "the line being edited shows its markers")
    view.setSelectedRange(NSRange(location: 0, length: 0))
    view.showMarkers(focused: true)
    XCTAssertEqual(hidden(view), "******[](https://example.com)", "and hides them again when the caret leaves")
    view.showMarkers(focused: false)
    XCTAssertEqual(hidden(view), "## ******[](https://example.com)")
    XCTAssertEqual(view.string, text)
  }

  func testHiddenLinkAddressTakesNoWidth() {
    let view = editor()
    let line = (text as NSString).range(of: "[Site](https://example.com) here")
    let here = (text as NSString).range(of: "here")
    let collapsed = view.rect(of: here).minX
    XCTAssertGreaterThan(collapsed, 10, "the link's own words still show")
    XCTAssertEqual(view.rect(of: here).minY, view.rect(of: (text as NSString).range(of: "Site")).minY, "on one line")
    view.setSelectedRange(NSRange(location: line.location + 2, length: 0))
    view.showMarkers(focused: true)
    XCTAssertLessThan(collapsed, view.rect(of: here).minX / 2)
  }

  func testOlderMoodWordsStayReadable() {
    XCTAssertEqual(JournalMood.choices(nil).count, 6)
    XCTAssertEqual(JournalMood.choices(["Hopeful", "Calm"]), JournalMood.emotions + ["Hopeful"])
  }
}
