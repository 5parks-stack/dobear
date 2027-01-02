import CoreGraphics
import Foundation
import DoBearCore
import XCTest

@testable import DoBearPlanner

final class CalendarSelectionTests: XCTestCase {
  var cal: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "America/New_York")!
    return c
  }
  func d(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
  }

  // MARK: Marquee

  let frames: [String: CGRect] = [
    "a": CGRect(x: 0, y: 0, width: 100, height: 50),  // day 1, 9:00
    "b": CGRect(x: 0, y: 200, width: 100, height: 30),  // day 1, later
    "c": CGRect(x: 120, y: 40, width: 100, height: 50),  // day 2
    "w": CGRect(x: 0, y: 100, width: 220, height: 80),  // protected band
  ]

  func testMarqueeAnyIntersectionAcrossColumns() {
    // A thin rect from inside "a" across the column gap into "c": both hit, "b" doesn't.
    let r = CalendarSelectionMath.rect(from: CGPoint(x: 90, y: 45), to: CGPoint(x: 125, y: 48))
    XCTAssertEqual(CalendarSelectionMath.hits(rect: r, frames: frames, containOnly: ["w"]), ["a", "c"])
  }

  func testMarqueeDragDirectionDoesNotMatter() {
    let a = CalendarSelectionMath.rect(from: CGPoint(x: 5, y: 240), to: CGPoint(x: 50, y: 199))
    let b = CalendarSelectionMath.rect(from: CGPoint(x: 50, y: 199), to: CGPoint(x: 5, y: 240))
    XCTAssertEqual(a, b)
    XCTAssertEqual(CalendarSelectionMath.hits(rect: a, frames: frames, containOnly: ["w"]), ["b"])
  }

  func testMarqueeMissAndContainOnly() {
    let gap = CalendarSelectionMath.rect(from: CGPoint(x: 101, y: 0), to: CGPoint(x: 119, y: 30))
    XCTAssertTrue(CalendarSelectionMath.hits(rect: gap, frames: frames).isEmpty)
    // Inside the band only: the band needs full enclosure.
    let inside = CGRect(x: 10, y: 110, width: 20, height: 20)
    XCTAssertTrue(CalendarSelectionMath.hits(rect: inside, frames: frames, containOnly: ["w"]).isEmpty)
    let around = CGRect(x: -1, y: 99, width: 230, height: 90)
    XCTAssertEqual(CalendarSelectionMath.hits(rect: around, frames: frames, containOnly: ["w"]), ["w"])
    // Without the rule, any overlap counts.
    XCTAssertEqual(CalendarSelectionMath.hits(rect: inside, frames: frames), ["w"])
  }

  func testMarqueeTouchingEdgeCounts() {
    let r = CGRect(x: 100, y: 10, width: 5, height: 5)
    XCTAssertEqual(CalendarSelectionMath.hits(rect: r, frames: frames), ["a"])
  }

  // MARK: Group move

  func testGroupMoveKeepsDurationsAndRelativeTimes() {
    let a = Block(title: "A", start: d(3, 10, 9), end: d(3, 10, 9, 45))
    let b = Block(title: "B", start: d(3, 11, 14), end: d(3, 11, 16))
    // Drag A from Tue 9:00 to Thu 10:15.
    let delta = CalendarSelectionMath.delta(from: a.start, to: d(3, 12, 10, 15), calendar: cal)
    XCTAssertEqual(delta.days, 2)
    XCTAssertEqual(delta.minutes, 75)
    let moved = CalendarSelectionMath.moved([a, b], days: delta.days, minutes: delta.minutes, calendar: cal)
    XCTAssertEqual(moved[0].start, d(3, 12, 10, 15))
    XCTAssertEqual(moved[0].duration, a.duration)
    XCTAssertEqual(moved[1].start, d(3, 13, 15, 15))
    XCTAssertEqual(moved[1].duration, b.duration)
    XCTAssertEqual(moved.map(\.id), [a.id, b.id])
  }

  func testGroupMoveAcrossDSTKeepsClockTime() {
    // US DST starts Sun 8 Mar 2026: a whole-day move keeps 9:00.
    let a = Block(title: "A", start: d(3, 6, 9), end: d(3, 6, 10))
    let moved = CalendarSelectionMath.moved([a], days: 3, minutes: 0, calendar: cal)
    XCTAssertEqual(moved[0].start, d(3, 9, 9))
    XCTAssertEqual(moved[0].duration, 3600)
  }

  func testNegativeDelta() {
    let delta = CalendarSelectionMath.delta(from: d(3, 12, 10, 15), to: d(3, 11, 9), calendar: cal)
    XCTAssertEqual(delta.days, -1)
    XCTAssertEqual(delta.minutes, -75)
  }

  // MARK: Nudge

  func testNudge() {
    XCTAssertTrue(CalendarSelectionMath.nudge(.up) == (0, -5))
    XCTAssertTrue(CalendarSelectionMath.nudge(.down) == (0, 5))
    XCTAssertTrue(CalendarSelectionMath.nudge(.left) == (-1, 0))
    XCTAssertTrue(CalendarSelectionMath.nudge(.right) == (1, 0))
    let a = Block(title: "A", start: d(3, 10, 9), end: d(3, 10, 9, 30))
    let n = CalendarSelectionMath.nudge(.down)
    let m = CalendarSelectionMath.moved([a], days: n.days, minutes: n.minutes, calendar: cal)[0]
    XCTAssertEqual(m.start, d(3, 10, 9, 5))
    XCTAssertEqual(m.end, d(3, 10, 9, 35))
  }

  func testSnap() {
    XCTAssertEqual(CalendarSelectionMath.snap(d(3, 10, 9, 7), step: 5, calendar: cal), d(3, 10, 9, 5))
    XCTAssertEqual(CalendarSelectionMath.snap(d(3, 10, 9, 8), step: 5, calendar: cal), d(3, 10, 9, 10))
    XCTAssertEqual(CalendarSelectionMath.snap(d(3, 10, 9, 8).addingTimeInterval(20), step: 1, calendar: cal), d(3, 10, 9, 8))
  }

  // MARK: Next free slot

  func testNextFreeSlotsKeepDurationsAndAvoidBusy() {
    let now = d(3, 10, 9, 2)
    let busy = Block(title: "Busy", start: d(3, 10, 9, 30), end: d(3, 10, 11))
    let a = Block(title: "A", start: d(3, 9, 9), end: d(3, 9, 9, 45))  // 45m: doesn't fit 9:05–9:30
    let b = Block(title: "B", start: d(3, 9, 10), end: d(3, 9, 10, 20))  // 20m: fits 9:05
    var input = PlanningInput(
      interval: .init(start: now, end: d(3, 11)), now: now, calendar: cal,
      preferences: .init(bufferMinutes: 0, freezeHorizonMinutes: 0), blocks: [busy, a, b])
    input.events = [
      .init(id: "m", calendarId: "c", calendarTitle: "", title: "Meet", start: d(3, 10, 11), end: d(3, 10, 11, 30), isAllDay: false, isPrivate: false)
    ]
    let slots = CalendarSelectionMath.nextFreeSlots(for: [a, b], input: input)
    // A goes first (earlier start): earliest gap that fits 45m is 11:30.
    XCTAssertEqual(slots[a.id], d(3, 10, 11, 30))
    // B (20m) then takes 9:05, before the busy block.
    XCTAssertEqual(slots[b.id], d(3, 10, 9, 5))
  }

  // MARK: Swipe

  func testSwipeOutcome() {
    XCTAssertEqual(SwipeMath.outcome(offset: -30, leadingWidth: 70, trailingWidth: 180, full: 260), .close)
    XCTAssertEqual(SwipeMath.outcome(offset: -100, leadingWidth: 70, trailingWidth: 180, full: 260), .openTrailing)
    XCTAssertEqual(SwipeMath.outcome(offset: -270, leadingWidth: 70, trailingWidth: 180, full: 260), .fullTrailing)
    XCTAssertEqual(SwipeMath.outcome(offset: 40, leadingWidth: 70, trailingWidth: 180, full: 260), .openLeading)
    XCTAssertEqual(SwipeMath.outcome(offset: 300, leadingWidth: 70, trailingWidth: 180, full: 260), .fullLeading)
    XCTAssertEqual(SwipeMath.outcome(offset: 300, leadingWidth: 0, trailingWidth: 180, full: 260), .close)
  }

  func testRubberBand() {
    XCTAssertEqual(SwipeMath.rubberBand(50, limit: 100), 50)
    let a = SwipeMath.rubberBand(150, limit: 100), b = SwipeMath.rubberBand(300, limit: 100)
    XCTAssertGreaterThan(a, 100)
    XCTAssertLessThan(a, 150)
    XCTAssertGreaterThan(b, a)
    XCTAssertLessThan(b, 200)
    XCTAssertEqual(SwipeMath.rubberBand(-150, limit: 100), -a, accuracy: 0.0001)
    XCTAssertTrue(SwipeMath.isHorizontal(dx: -4, dy: 1))
    XCTAssertFalse(SwipeMath.isHorizontal(dx: 2, dy: -3))
  }

  // MARK: Edge auto-scroll

  func testAutoScrollSpeedCurve() {
    let v = { (y: Double) in CalendarSelectionMath.autoScrollVelocity(pointerY: y, viewportHeight: 600) }
    XCTAssertEqual(v(300), 0)  // middle
    XCTAssertEqual(v(96), 0)  // band edge
    XCTAssertEqual(v(504), 0)
    XCTAssertGreaterThan(v(505), 0)  // starts well short of the bottom
    XCTAssertLessThan(v(505), 60)  // and gently
    XCTAssertEqual(v(540), 40 + 600 * 0.25, accuracy: 0.001)  // half way to full speed: a quarter of the rise
    XCTAssertEqual(v(576), 640, accuracy: 0.001)  // full speed before the edge
    XCTAssertEqual(v(600), 640, accuracy: 0.001)
    XCTAssertEqual(v(700), 640, accuracy: 0.001)  // past the edge: capped
    XCTAssertLessThan(v(520), v(550))
    for y in [0.0, 24, 50, 95] { XCTAssertEqual(v(y), -v(600 - y), accuracy: 0.001) }  // mirrored
    XCTAssertEqual(v(-50), -640, accuracy: 0.001)
  }

  func testAutoScrollBandsShrinkInAShortViewport() {
    let v = { (y: Double) in CalendarSelectionMath.autoScrollVelocity(pointerY: y, viewportHeight: 120) }
    XCTAssertEqual(v(60), 0)
    XCTAssertEqual(v(31), 0)
    XCTAssertGreaterThan(v(100), 0)
    XCTAssertLessThan(v(10), 0)
    XCTAssertEqual(CalendarSelectionMath.autoScrollVelocity(pointerY: 10, viewportHeight: 0), 0)
  }

  private func speeds(_ ys: [Double]) -> [Double] {
    var intent = CalendarSelectionMath.EdgeScrollIntent()
    return ys.map { intent.velocity(pointerY: $0, viewportHeight: 600) }
  }

  func testDragStartingInABandWaitsForAMoveTowardsThatEdge() {
    let v = speeds([560, 560, 540, 541, 545])
    XCTAssertEqual(Array(v.prefix(4)), [0, 0, 0, 0])
    XCTAssertGreaterThan(v[4], 0)
    let top = speeds([40, 40, 60, 55])
    XCTAssertEqual(Array(top.prefix(3)), [0, 0, 0])
    XCTAssertLessThan(top[3], 0)
  }

  func testComingIntoABandScrollsAndHoldingStillKeepsScrolling() {
    let v = speeds([300, 550, 550, 551])
    XCTAssertEqual(v[0], 0)
    XCTAssertGreaterThan(v[1], 0)
    XCTAssertEqual(v[2], v[1])
    XCTAssertGreaterThan(v[3], 0)
    XCTAssertLessThan(speeds([300, 50])[1], 0)
  }

  func testMovingBackStopsAtOnceAndNeverReverses() {
    // Down to the edge, then slightly up to avoid the Dock: stopped, though still inside the band.
    let v = speeds([300, 590, 570, 570, 569, 520, 300])
    XCTAssertGreaterThan(v[1], 0)
    XCTAssertEqual(Array(v.dropFirst(2)), [0, 0, 0, 0, 0])
    let top = speeds([300, 10, 30, 30, 80])
    XCTAssertEqual(Array(top.dropFirst(2)), [0, 0, 0])
    // Heading down again picks it back up.
    XCTAssertGreaterThan(speeds([300, 590, 560, 564])[3], 0)
  }

  func testATremorDoesNotStopTheScroll() {
    let v = speeds([300, 560, 558, 560, 559])
    XCTAssertTrue(v.dropFirst().allSatisfy { $0 > 0 })
    // But a slow steady retreat adds up.
    XCTAssertEqual(speeds([300, 560, 559, 558, 557])[4], 0)
  }

  func testScrolledClampsToRange() {
    XCTAssertEqual(CalendarSelectionMath.scrolled(offset: 100, velocity: 600, dt: 0.5, minOffset: -10, maxOffset: 1000), 400)
    XCTAssertEqual(CalendarSelectionMath.scrolled(offset: 100, velocity: -600, dt: 1, minOffset: -10, maxOffset: 1000), -10)
    XCTAssertEqual(CalendarSelectionMath.scrolled(offset: 900, velocity: 600, dt: 1, minOffset: -10, maxOffset: 1000), 1000)
    // Content shorter than the viewport: pinned at the top.
    XCTAssertEqual(CalendarSelectionMath.scrolled(offset: 0, velocity: 600, dt: 1, minOffset: -10, maxOffset: -10), -10)
  }

  func testMarqueeRectExtendsInContentCoordinatesAsGridScrolls() {
    let anchor = CGPoint(x: 10, y: 300)  // content
    let pointer = CGPoint(x: 150, y: 590)  // viewport, in the bottom band
    let before = CalendarSelectionMath.marqueeRect(anchor: anchor, pointerViewport: pointer, offset: 0)
    XCTAssertEqual(before, CGRect(x: 10, y: 300, width: 140, height: 290))
    let after = CalendarSelectionMath.marqueeRect(anchor: anchor, pointerViewport: pointer, offset: 200)
    XCTAssertEqual(after, CGRect(x: 10, y: 300, width: 140, height: 490))
    // A tile below the old visible area is now selected.
    let tiles = ["old": CGRect(x: 0, y: 320, width: 100, height: 40), "revealed": CGRect(x: 0, y: 700, width: 100, height: 40)]
    XCTAssertEqual(CalendarSelectionMath.hits(rect: before, frames: tiles), ["old"])
    XCTAssertEqual(CalendarSelectionMath.hits(rect: after, frames: tiles), ["old", "revealed"])
    // Scrolling up past the anchor flips the rect upward, still anchored in content.
    let up = CalendarSelectionMath.marqueeRect(anchor: anchor, pointerViewport: CGPoint(x: 150, y: 5), offset: 100)
    XCTAssertEqual(up, CGRect(x: 10, y: 105, width: 140, height: 195))
  }

  // MARK: Zoom around the pointer

  func testZoomKeepsTimeUnderPointer() {
    let gridTop = 30.0, pointerY = 250.0, offset = 400.0
    let new = CalendarSelectionMath.zoomedOffset(offset: offset, pointerY: pointerY, gridTop: gridTop, oldHeight: 60, newHeight: 90)
    let hoursBefore = (pointerY + offset - gridTop) / 60
    let hoursAfter = (pointerY + new - gridTop) / 90
    XCTAssertEqual(hoursBefore, hoursAfter, accuracy: 1e-9)
    XCTAssertEqual(CalendarSelectionMath.zoomedOffset(offset: offset, pointerY: pointerY, gridTop: gridTop, oldHeight: 60, newHeight: 60), offset)
  }

  // MARK: Group drag preview

  func testGroupDropStartSnapsAndClamps() {
    let start = d(3, 10, 8)
    XCTAssertEqual(
      CalendarSelectionMath.groupDropStart(y: 64 * 1.5 + 2, hourHeight: 64, intervalStart: start, gridMinutes: 600, free: false),
      d(3, 10, 9, 30))
    XCTAssertEqual(
      CalendarSelectionMath.groupDropStart(y: 64 * 1.5 + 2, hourHeight: 64, intervalStart: start, gridMinutes: 600, free: true),
      d(3, 10, 9, 32))
    XCTAssertEqual(CalendarSelectionMath.groupDropStart(y: -40, hourHeight: 64, intervalStart: start, gridMinutes: 600, free: false), start)
    XCTAssertEqual(
      CalendarSelectionMath.groupDropStart(y: 99_999, hourHeight: 64, intervalStart: start, gridMinutes: 600, free: false),
      d(3, 10, 17, 55))
  }

  func testPreviewPositionsFollowGroupDelta() {
    // Two columns (Mar 10, Mar 11), 8:00–18:00, 60 pt per hour, 120 pt wide with a 10 pt gap.
    let columns = [
      CalendarSelectionMath.GridColumn(interval: DateInterval(start: d(3, 10, 8), end: d(3, 10, 18)), origin: CGPoint(x: 60, y: 30)),
      CalendarSelectionMath.GridColumn(interval: DateInterval(start: d(3, 11, 8), end: d(3, 11, 18)), origin: CGPoint(x: 190, y: 30)),
    ]
    // Anchor dragged from Mar 10 9:00 to Mar 11 10:30: +1 day, +90 minutes for everyone.
    let delta = CalendarSelectionMath.delta(from: d(3, 10, 9), to: d(3, 11, 10, 30), calendar: cal)
    XCTAssertEqual(delta.days, 1)
    XCTAssertEqual(delta.minutes, 90)
    let other = CalendarSelectionMath.shifted(start: d(3, 10, 13), end: d(3, 10, 14), days: delta.days, minutes: delta.minutes, calendar: cal)
    XCTAssertEqual(other.start, d(3, 11, 14, 30))
    let f = CalendarSelectionMath.previewFrame(
      start: other.start, end: other.end, x: 3, width: 50, columns: columns, hourHeight: 60)
    XCTAssertEqual(f, CGRect(x: 193, y: 30 + 6.5 * 60 + 1, width: 50, height: 58))
    // Protected bands use no inset.
    let band = CalendarSelectionMath.previewFrame(
      start: d(3, 10, 8), end: d(3, 10, 10), x: 1, width: 118, columns: columns, hourHeight: 60, inset: 0)
    XCTAssertEqual(band, CGRect(x: 61, y: 30, width: 118, height: 120))
    // A member pushed into a day that isn't shown has no ghost.
    XCTAssertNil(CalendarSelectionMath.previewFrame(
      start: d(3, 12, 9), end: d(3, 12, 10), x: 3, width: 50, columns: columns, hourHeight: 60))
    // The preview matches the drop: the moved block lands at the previewed start.
    let block = Block(title: "x", start: d(3, 10, 13), end: d(3, 10, 14))
    let moved = CalendarSelectionMath.moved([block], days: delta.days, minutes: delta.minutes, calendar: cal)[0]
    XCTAssertEqual(moved.start, other.start)
    XCTAssertEqual(moved.end, other.end)
    // Short tiles keep a minimum height; a tile running past the column end is clipped to it.
    let late = CalendarSelectionMath.previewFrame(
      start: d(3, 10, 17), end: d(3, 10, 19), x: 3, width: 50, columns: columns, hourHeight: 60)
    XCTAssertEqual(late?.maxY, 30 + 600 - 1)
  }

  // MARK: Group drag membership (owner bug: "select several, drag, only the grabbed one moves")

  func testDragOfSelectedTileCarriesWholeSelection() {
    let sel: Set<String> = ["bA", "bB", "eC"]
    XCTAssertEqual(CalendarSelectionMath.groupDragIds(anchor: "bA", selection: sel), sel)
    XCTAssertEqual(CalendarSelectionMath.groupDragIds(anchor: "eC", selection: sel), sel)
    // An unselected tile, or a lone selection, drags alone (single-tile path unchanged).
    XCTAssertNil(CalendarSelectionMath.groupDragIds(anchor: "bZ", selection: sel))
    XCTAssertNil(CalendarSelectionMath.groupDragIds(anchor: "bA", selection: ["bA"]))
    XCTAssertNil(CalendarSelectionMath.groupDragIds(anchor: "bA", selection: []))
  }

  func testTapRidingAlongADragNeverClearsTheSelection() {
    // The tile's tap recognizer fires right after the drag begins (and on its mouse-up). It used to clear the
    // selection unconditionally, so the drop saw a single tile.
    for cmd in [false, true] {
      for shift in [false, true] {
        XCTAssertEqual(CalendarSelectionMath.tileClick(command: cmd, shift: shift, selectable: true, dragging: true), .ignore)
      }
    }
    // Real clicks keep their meaning.
    XCTAssertEqual(CalendarSelectionMath.tileClick(command: false, shift: false, selectable: true, dragging: false), .clearAndOpen)
    XCTAssertEqual(CalendarSelectionMath.tileClick(command: true, shift: false, selectable: true, dragging: false), .toggle)
    XCTAssertEqual(CalendarSelectionMath.tileClick(command: false, shift: true, selectable: true, dragging: false), .add)
    XCTAssertEqual(CalendarSelectionMath.tileClick(command: true, shift: false, selectable: false, dragging: false), .clearAndOpen)
  }

  func testGroupDropMovesEveryMemberByTheAnchorDelta() {
    // Anchor 9:00 dropped at 10:30 the next day; every selected block moves by the same delta in one pass.
    let a = Block(title: "a", start: d(3, 10, 9), end: d(3, 10, 10))
    let b = Block(title: "b", start: d(3, 10, 13), end: d(3, 10, 13, 30))
    let c = Block(title: "c", start: d(3, 11, 8), end: d(3, 11, 9))
    let delta = CalendarSelectionMath.delta(from: a.start, to: d(3, 11, 10, 30), calendar: cal)
    let moved = CalendarSelectionMath.moved([a, b, c], days: delta.days, minutes: delta.minutes, calendar: cal)
    XCTAssertEqual(moved.map(\.start), [d(3, 11, 10, 30), d(3, 11, 14, 30), d(3, 12, 9, 30)])
    XCTAssertEqual(moved.map(\.duration), [a, b, c].map(\.duration))
    XCTAssertEqual(moved.map(\.id), [a, b, c].map(\.id))
  }

  // MARK: Off-screen indicators

  func testOffscreenCountsItemsAboveAndBelowTheView() {
    // View shows column-local 300...700.
    let spans: [(top: Double, bottom: Double)] = [
      (0, 60),  // above
      (200, 290),  // above, nearest
      (280, 320),  // pokes into view: visible
      (400, 500),  // visible
      (690, 760),  // pokes in from below: visible
      (900, 960),  // below
      (720, 780),  // below, nearest
    ]
    let o = CalendarSelectionMath.offscreen(spans: spans, visibleTop: 300, visibleBottom: 700)
    XCTAssertEqual(o, .init(earlier: 2, later: 2, nearestEarlier: 1, nearestLater: 6))
    // Touching the edge exactly counts as out of view.
    XCTAssertEqual(CalendarSelectionMath.offscreen(spans: [(100, 300), (700, 760)], visibleTop: 300, visibleBottom: 700).earlier, 1)
    XCTAssertEqual(CalendarSelectionMath.offscreen(spans: [(100, 300), (700, 760)], visibleTop: 300, visibleBottom: 700).later, 1)
    // Everything in view, or nothing at all: no pills.
    XCTAssertEqual(CalendarSelectionMath.offscreen(spans: [(400, 500)], visibleTop: 300, visibleBottom: 700), .init())
    XCTAssertEqual(CalendarSelectionMath.offscreen(spans: [], visibleTop: 0, visibleBottom: 100), .init())
    // Scrolling updates the counts: the same items with the view moved to the top.
    let top = CalendarSelectionMath.offscreen(spans: spans, visibleTop: -30, visibleBottom: 370)
    XCTAssertEqual(top.earlier, 0)
    XCTAssertEqual(top.later, 4)
    XCTAssertEqual(top.nearestLater, 3)
  }

  func testRevealOffsetBringsNearestHiddenItemIntoView() {
    // Above: its top lands `margin` below the viewport top.
    XCTAssertEqual(
      CalendarSelectionMath.revealOffset(span: (200, 290), above: true, viewportHeight: 400, minOffset: -10, maxOffset: 1000), 176)
    // Below: its bottom lands `margin` above the viewport bottom.
    XCTAssertEqual(
      CalendarSelectionMath.revealOffset(span: (720, 780), above: false, viewportHeight: 400, minOffset: -10, maxOffset: 1000), 404)
    // A tall item below keeps its top in view.
    XCTAssertEqual(
      CalendarSelectionMath.revealOffset(span: (720, 1400), above: false, viewportHeight: 400, minOffset: -10, maxOffset: 2000), 696)
    // Clamped to the scrollable range.
    XCTAssertEqual(
      CalendarSelectionMath.revealOffset(span: (5, 40), above: true, viewportHeight: 400, minOffset: -10, maxOffset: 1000), -10)
    XCTAssertEqual(
      CalendarSelectionMath.revealOffset(span: (1500, 1540), above: false, viewportHeight: 400, minOffset: -10, maxOffset: 1000), 1000)
  }
}

extension CalendarSelectionTests {
  func testSameDayGroupMoveAcrossClockChangeLandsAtTheDropTime() {
    for (month, day) in [(3, 8), (11, 1)] {
      let before = d(month, day, 0, 30), after = d(month, day, 9)
      for (from, to) in [(before, after), (after, before)] {
        let delta = CalendarSelectionMath.delta(from: from, to: to, calendar: cal)
        let moved = CalendarSelectionMath.shifted(start: from, end: from.addingTimeInterval(1800),
                                                  days: delta.days, minutes: delta.minutes, calendar: cal)
        XCTAssertEqual(moved.start, to)
        XCTAssertEqual(moved.end.timeIntervalSince(moved.start), 1800)
      }
    }
  }
}
