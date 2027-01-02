import CoreGraphics
import XCTest
@testable import DoBearFocus

/// Placement of the focus timer and the Start focus window, and the tile the timer grows out of.
final class FocusLaunchGeometryTests: XCTestCase {
  // Main display 1440×900 at the origin (menu bar 25pt); a second 1920×1080 display to its right, raised 100pt;
  // a third 1280×800 display to the left, below the main one.
  let main = FocusLaunchScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
  let right = FocusLaunchScreen(frame: CGRect(x: 1440, y: 100, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: 100, width: 1920, height: 1055))
  let left = FocusLaunchScreen(frame: CGRect(x: -1280, y: -300, width: 1280, height: 800), visibleFrame: CGRect(x: -1280, y: -300, width: 1280, height: 775))
  var screens: [FocusLaunchScreen] { [main, right, left] }
  let size = CGSize(width: 360, height: 220)  // 312pt card + 24pt inset each side

  func testScreenIsTheOneShowingMostOfTheTile() {
    XCTAssertEqual(FocusLaunchGeometry.screen(for: CGRect(x: 2000, y: 500, width: 100, height: 40), in: screens), right)
    XCTAssertEqual(FocusLaunchGeometry.screen(for: CGRect(x: -600, y: 0, width: 100, height: 40), in: screens), left)
    // Straddles main/right, mostly on right: the first intersecting screen (main) used to win.
    XCTAssertEqual(FocusLaunchGeometry.screen(for: CGRect(x: 1420, y: 500, width: 200, height: 40), in: screens), right)
    XCTAssertEqual(FocusLaunchGeometry.screen(for: CGRect(x: 1340, y: 500, width: 120, height: 40), in: screens), main)
    // Off every display: the nearest one.
    XCTAssertEqual(FocusLaunchGeometry.screen(for: CGRect(x: 3500, y: 600, width: 10, height: 10), in: screens), right)
    XCTAssertNil(FocusLaunchGeometry.screen(for: .zero, in: []))
  }

  private func timer(_ size: CGSize? = nil, chosen: CGPoint? = nil, near: CGRect? = nil, mouse: CGPoint, in list: [FocusLaunchScreen]? = nil) -> CGRect {
    FocusLaunchGeometry.timer(size: size ?? self.size, chosen: chosen, near: near, mouse: mouse, in: list ?? screens, inset: 24)!
  }
  private func corner(_ s: FocusLaunchScreen) -> CGPoint { CGPoint(x: s.visibleFrame.maxX - 12, y: s.visibleFrame.maxY - 12) }
  /// Top right of the card you can see, inside the panel's clear margin.
  private func top(_ r: CGRect) -> CGPoint { CGPoint(x: r.maxX - 24, y: r.maxY - 24) }

  func testTimerOpensTopRightOfTheScreenInUse() {
    XCTAssertEqual(top(timer(mouse: CGPoint(x: 700, y: 400))), corner(main))
    XCTAssertEqual(top(timer(mouse: CGPoint(x: 2000, y: 400))), corner(right))
    XCTAssertEqual(top(timer(mouse: CGPoint(x: -50, y: -200))), corner(left))
    XCTAssertEqual(top(timer(mouse: CGPoint(x: 700, y: 900))), corner(main), "pointer against the top edge")
    XCTAssertNil(FocusLaunchGeometry.timer(size: size, chosen: nil, near: nil, mouse: .zero, in: []))
  }

  func testTimerKeepsItsCornerWhenItChangesSizeOrComesBack() {
    let full = timer(mouse: CGPoint(x: 700, y: 400))
    let small = timer(CGSize(width: 170, height: 92), near: full, mouse: CGPoint(x: 2000, y: 400))
    XCTAssertEqual(top(small), corner(main), "on the display it was on, wherever the pointer went")
    XCTAssertEqual(timer(near: small, mouse: CGPoint(x: 2000, y: 400)), full)
  }

  func testDraggedTimerStaysWhereItWasPut() {
    let place = CGPoint(x: 300, y: 500)
    for mouse in [CGPoint(x: 700, y: 400), CGPoint(x: 2000, y: 400)] {
      let r = timer(chosen: place, mouse: mouse)
      XCTAssertEqual(CGPoint(x: r.minX, y: r.maxY), place)
      let small = timer(CGSize(width: 170, height: 92), chosen: place, near: r, mouse: mouse)
      XCTAssertEqual(CGPoint(x: small.minX, y: small.maxY), place, "both sizes share the top left")
    }
    // The small timer against the right edge, opened in full: pulled in, not cut off.
    let edge = timer(chosen: CGPoint(x: 1340, y: 500), mouse: .zero, in: [main])
    XCTAssertEqual(edge.maxX - 24, main.frame.maxX)
  }

  func testDraggedPlaceOffScreenGoesTopRight() {
    let onRight = CGPoint(x: 2500, y: 900)
    XCTAssertEqual(timer(chosen: onRight, mouse: .zero).minX, 2500)
    XCTAssertEqual(top(timer(chosen: onRight, mouse: .zero, in: [main])), corner(main), "its display was unplugged")
    XCTAssertEqual(top(timer(chosen: CGPoint(x: 1410, y: 500), mouse: .zero, in: [main])), corner(main), "a sliver isn't enough to hold")
  }

  func testStartWindowIsWholeAndCentredOnTheScreenInUse() {
    let r = FocusLaunchGeometry.centred(CGSize(width: 488, height: 500), visible: right.visibleFrame, inset: 24)
    XCTAssertEqual(r.midX, right.visibleFrame.midX)
    XCTAssertGreaterThan(r.midY, right.visibleFrame.midY)
    XCTAssertTrue(right.visibleFrame.contains(r))
    let tall = FocusLaunchGeometry.centred(CGSize(width: 488, height: 890), visible: main.visibleFrame, inset: 24)
    XCTAssertTrue(main.visibleFrame.contains(tall.insetBy(dx: 24, dy: 24)))
    // "More options" opens downwards, and only moves the window up when it would run off the bottom.
    let more = FocusLaunchGeometry.hung(CGSize(width: 488, height: 600), from: r, visible: right.visibleFrame, inset: 24)
    XCTAssertEqual(CGPoint(x: more.minX, y: more.maxY), CGPoint(x: r.minX, y: r.maxY))
    let most = FocusLaunchGeometry.hung(CGSize(width: 488, height: 1000), from: r, visible: right.visibleFrame, inset: 24)
    XCTAssertEqual(most.minY + 24, right.visibleFrame.minY)
  }

  func testStartFrameCentredOnTileAndClamped() {
    let tile = CGRect(x: 400, y: 300, width: 100, height: 40)
    let s = FocusLaunchGeometry.start(tile: tile, size: size, visible: main.visibleFrame)
    XCTAssertEqual(s.midX, tile.midX)
    XCTAssertEqual(s.midY, tile.midY)
    let corner = FocusLaunchGeometry.start(tile: CGRect(x: 1430, y: 5, width: 10, height: 10), size: size, visible: main.visibleFrame)
    XCTAssertTrue(main.visibleFrame.contains(corner))
  }

  func testCalendarTileRectFromClick() {
    // Clicked 30pt from the tile's left and 10pt from its top; mouse at (500, 600) on screen.
    let r = FocusLaunchGeometry.tileRect(mouse: CGPoint(x: 500, y: 600), local: CGPoint(x: 30, y: 10), size: CGSize(width: 120, height: 50))
    XCTAssertEqual(r, CGRect(x: 470, y: 560, width: 120, height: 50))
  }

  func testPickPrefersAnchorUnderMouseThenLargest() {
    let hero = CGRect(x: 100, y: 600, width: 120, height: 30)
    let card = CGRect(x: 1100, y: 700, width: 280, height: 90)
    XCTAssertEqual(FocusLaunchGeometry.pick([hero, card], mouse: CGPoint(x: 150, y: 610)), hero)
    XCTAssertEqual(FocusLaunchGeometry.pick([hero, card], mouse: CGPoint(x: 0, y: 0)), card)
    XCTAssertEqual(FocusLaunchGeometry.pick([hero, card], mouse: nil), card)
    XCTAssertNil(FocusLaunchGeometry.pick([], mouse: nil))
    XCTAssertNil(FocusLaunchGeometry.pick([.null, .zero], mouse: nil))
  }

  // MARK: Matching

  let now = Date(timeIntervalSince1970: 1_000_000)

  func testBlockMatchesByIdOnly() {
    let a = UUID(), b = UUID(), task = UUID()
    XCTAssertTrue(FocusLaunchMatch.matches(recordBlock: a, recordTask: task, recordedAt: now, sessionBlock: a, sessionTask: task, now: now))
    // Part 2 of the same task must not open beside part 1's tile.
    XCTAssertFalse(FocusLaunchMatch.matches(recordBlock: a, recordTask: task, recordedAt: now, sessionBlock: b, sessionTask: task, now: now))
  }

  func testTaskMatchWhenOneSideHasNoBlock() {
    let task = UUID(), block = UUID()
    XCTAssertTrue(FocusLaunchMatch.matches(recordBlock: nil, recordTask: task, recordedAt: now, sessionBlock: nil, sessionTask: task, now: now))
    XCTAssertTrue(FocusLaunchMatch.matches(recordBlock: block, recordTask: task, recordedAt: now, sessionBlock: nil, sessionTask: task, now: now))
    XCTAssertFalse(FocusLaunchMatch.matches(recordBlock: nil, recordTask: task, recordedAt: now, sessionBlock: nil, sessionTask: UUID(), now: now))
    XCTAssertFalse(FocusLaunchMatch.matches(recordBlock: nil, recordTask: nil, recordedAt: now, sessionBlock: nil, sessionTask: nil, now: now))
  }

  func testStaleRecordIsIgnored() {
    let a = UUID()
    XCTAssertTrue(FocusLaunchMatch.matches(recordBlock: a, recordTask: nil, recordedAt: now, sessionBlock: a, sessionTask: nil, now: now.addingTimeInterval(899)))
    XCTAssertFalse(FocusLaunchMatch.matches(recordBlock: a, recordTask: nil, recordedAt: now, sessionBlock: a, sessionTask: nil, now: now.addingTimeInterval(900)))
    XCTAssertFalse(FocusLaunchMatch.matches(recordBlock: a, recordTask: nil, recordedAt: now.addingTimeInterval(60), sessionBlock: a, sessionTask: nil, now: now))
  }
}
