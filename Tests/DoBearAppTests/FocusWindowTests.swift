import SwiftUI
import XCTest

@testable import DoBear
@testable import DoBearCore

/// The floating focus windows, built but never put on the screen.
@MainActor final class FocusWindowTests: XCTestCase {
  private final class Card: ObservableObject { @Published var height: CGFloat = 200 }
  private struct CardView: View {
    @ObservedObject var card: Card
    var body: some View { Color.clear.frame(width: 300, height: card.height) }
  }
  private func panel(_ view: some View) -> FloatingFocusPanel {
    let p = FloatingFocusPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    p.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view)
    p.contentView = host
    p.setContentSize(host.fittingSize)
    return p
  }
  private func wait(for done: () -> Bool, in p: NSPanel) async throws {
    for _ in 0..<60 where !done() { try await Task.sleep(for: .milliseconds(50)); p.layoutIfNeeded() }
  }

  /// SwiftUI alone keeps the bottom edge, so a card in the top corner grew up under the menu bar.
  func testACardGrowsDownwards() async throws {
    let card = Card(), p = panel(CardView(card: card))
    p.place = { CGRect(x: 500, y: 700 - $0.height, width: $0.width, height: $0.height) }
    p.settle()
    for height in [400, 100] as [CGFloat] {
      card.height = height
      try await wait(for: { p.frame.height == height }, in: p)
      XCTAssertEqual(p.frame, CGRect(x: 500, y: 700 - height, width: 300, height: height))
    }
  }

  /// The desktop bear and one card, never a second card.
  func testOneCardAtATime() {
    let keys = FocusPanels.cards + ["shield", "capture"]
    XCTAssertTrue(FocusPanels.cards.contains("start"))
    for key in keys where key != "shield" { XCTAssertTrue(FocusPanels.waits(key, shield: true, capture: false), key) }
    XCTAssertFalse(FocusPanels.waits("shield", shield: true, capture: true))
    XCTAssertFalse(FocusPanels.waits("start", shield: false, capture: true), "asked for, so it comes first")
    for key in ["reminder", "result", "block-end", "goal-task"] {
      XCTAssertTrue(FocusPanels.waits(key, shield: false, capture: true), "\(key) doesn't interrupt typing")
    }
    for key in keys { XCTAssertFalse(FocusPanels.waits(key, shield: false, capture: false), key) }
  }

  /// "Did you finish?" opened over a chat took the keyboard, so Return ticked the task.
  func testCardsThatOpenByThemselvesLeaveTypingAlone() {
    for key in ["result", "block-end", "goal-task"] {
      XCTAssertFalse(FocusPanels.takesKeyboard(key, inFront: false, typing: false, already: false), key)
      XCTAssertFalse(FocusPanels.takesKeyboard(key, inFront: true, typing: true, already: false), key)
      XCTAssertTrue(FocusPanels.takesKeyboard(key, inFront: true, typing: false, already: false), key)
      XCTAssertTrue(FocusPanels.takesKeyboard(key, inFront: false, typing: true, already: true), "\(key) shown again with its own field in use")
    }
    for key in ["start", "capture", "shield"] { XCTAssertTrue(FocusPanels.takesKeyboard(key, inFront: false, typing: false, already: false), key) }
  }

  func testStartWindowIsReadyForATitle() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-focus-window-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
    let env = AppEnvironment(store: store)
    for typing in [true, false] {
      let p = panel(FocusStartSheet(close: {}, typing: typing).doBearAppearance().environmentObject(env).environmentObject(store))
      try await wait(for: { p.firstResponder is NSTextView }, in: p)
      XCTAssertEqual(p.firstResponder is NSTextView, typing)
    }
  }
}
