import XCTest
@testable import DoBearCore

final class LaunchRevealTests: XCTestCase {
  let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return c
  }()
  func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
  }

  func testDayKey() {
    XCTAssertEqual(LaunchRevealPolicy.dayKey(date(2026, 3, 7, 9), calendar: cal), "2026-03-07")
  }

  func variant(enabled: Bool = true, snapshot: Bool = false,
               last: String?, _ now: Date, hours: WorkHours? = nil) -> LaunchRevealVariant {
    LaunchRevealPolicy.variant(
      enabled: enabled, snapshot: snapshot,
      lastLongDay: last, now: now, hours: hours, calendar: cal)
  }

  func testFirstLaunchOfWorkDayIsLong() {
    let now = date(2026, 11, 26, 8)
    XCTAssertEqual(variant(last: nil, now), .long)
    XCTAssertEqual(variant(last: "2026-11-25", now), .long)
  }

  func testLaterLaunchesSameDayAreShort() {
    XCTAssertEqual(variant(last: "2026-11-26", date(2026, 11, 26, 9)), .short)
    XCTAssertEqual(variant(last: "2026-11-26", date(2026, 11, 26, 23, 59)), .short)
    // Just past midnight (plain hours) it is a new day: long again.
    XCTAssertEqual(variant(last: "2026-11-26", date(2026, 11, 27, 0, 1)), .long)
  }

  func testSettingOffOrSnapshotIsNone() {
    let now = date(2026, 11, 26, 8)
    for last in [nil, "2026-11-26"] {
      XCTAssertEqual(variant(enabled: false, last: last, now), LaunchRevealVariant.none)
      XCTAssertEqual(variant(snapshot: true, last: last, now), LaunchRevealVariant.none)
    }
    XCTAssertNil(LaunchRevealPolicy.timeline(.none))
    XCTAssertEqual(LaunchRevealPolicy.timeline(.long), .long)
    XCTAssertEqual(LaunchRevealPolicy.timeline(.short), .short)
  }

  /// Overnight work hours 11:00 → 01:00: a relaunch at 00:30 is still the day that started at 11:00, so the
  /// long reveal doesn't replay mid-session; at 01:00 the new day begins.
  func testOvernightHoursKeepTheWorkDay() {
    let hours = WorkHours(startMinute: 11 * 60, endMinute: 60)
    let late = date(2026, 11, 27, 0, 30)
    XCTAssertEqual(LaunchRevealPolicy.dayKey(late, hours: hours, calendar: cal), "2026-11-26")
    // 00:30 is still the work day whose long reveal already played: short.
    XCTAssertEqual(variant(last: "2026-11-26", late, hours: hours), .short)
    XCTAssertEqual(variant(last: "2026-11-27", date(2026, 11, 27, 0, 30), hours: hours), .long)
    XCTAssertEqual(variant(last: "2026-11-26", date(2026, 11, 27, 1, 0), hours: hours), .long)
    // Same-day hours: midnight is the boundary, as before.
    XCTAssertEqual(LaunchRevealPolicy.dayKey(date(2026, 11, 27, 0, 30), hours: WorkHours(), calendar: cal), "2026-11-27")
  }

  /// Today's span keeps an overnight window's after-midnight tail with the day it started on.
  func testTodaySpanOvernight() {
    let hours = WorkHours(startMinute: 11 * 60, endMinute: 60)
    // At 23:30 a 00:15 block (tonight's tail) is part of today.
    let evening = hours.todaySpan(containing: date(2026, 11, 26, 23, 30), calendar: cal)
    XCTAssertEqual(evening.start, date(2026, 11, 26, 1))
    XCTAssertEqual(evening.end, date(2026, 11, 27, 1))
    XCTAssertTrue(evening.contains(date(2026, 11, 27, 0, 15)))
    // At 00:30 it is still yesterday's work day.
    XCTAssertEqual(hours.todaySpan(containing: date(2026, 11, 27, 0, 30), calendar: cal), evening)
    XCTAssertEqual(hours.workDay(containing: date(2026, 11, 27, 0, 30), calendar: cal), date(2026, 11, 26, 0))
    // Plain hours: midnight to midnight.
    let plain = WorkHours().todaySpan(containing: date(2026, 11, 26, 0, 30), calendar: cal)
    XCTAssertEqual(plain.start, date(2026, 11, 26, 0))
    XCTAssertEqual(plain.end, date(2026, 11, 27, 0))
  }

  func testShortTimelineKeyMoments() {
    let T = LaunchRevealTimeline.short
    XCTAssertEqual(T.eyeOpenness(0), 0)
    XCTAssertEqual(T.eyeOpenness(0.39), 0)
    XCTAssertEqual(T.eyeOpenness(0.47), 0.45, accuracy: 0.01)
    XCTAssertEqual(T.eyeOpenness(0.8), 1, accuracy: 0.001)
    XCTAssertGreaterThan(T.gaze(0.65), 0.1)
    XCTAssertEqual(T.gaze(0.9), 0, accuracy: 0.001)
    XCTAssertEqual(T.squash(0.3), 0)
    XCTAssertGreaterThan(T.squash(0.40), 0.03)
    XCTAssertEqual(T.flight(0.5), 0)
    XCTAssertEqual(T.flight(T.flightEnd), 1)
    XCTAssertEqual(T.backdrop(0.5), 1)
    XCTAssertEqual(T.backdrop(1.2), 0)
    XCTAssertEqual(T.overlayEnd, 1.28)
    // The ball starts above, reaches the head top at impact, lands right of the tile, then fades out.
    let start = T.ball(0, startY: -3)
    XCTAssertEqual(start.y, -3)
    let hit = T.ball(T.impact, startY: -3)
    XCTAssertEqual(hit.y, (0.567 - 0.31) - 0.5 - 0.035, accuracy: 1e-9)
    XCTAssertEqual(hit.x, 0)
    let land = T.ball(0.60, startY: -3)
    XCTAssertGreaterThan(land.x, 0.5)
    XCTAssertEqual(land.y, 0.5 - 0.035, accuracy: 1e-9)
    XCTAssertEqual(T.ball(1.15, startY: -3).opacity, 0)
    // Travel has momentum: it covers more than half the horizontal distance at an arc's midpoint,
    // then eases into the landing instead of reading as a linear slide.
    let midArc = T.ball(0.475, startY: -3)
    XCTAssertGreaterThan(midArc.x, 0.31)
    assertContinuous(T)
  }

  func testLongTimelineStory() {
    let L = LaunchRevealTimeline.long, S = LaunchRevealTimeline.short
    // ~3.0–3.5 s overlay, everything in story order.
    XCTAssertGreaterThanOrEqual(L.overlayEnd, 3.0)
    XCTAssertLessThanOrEqual(L.overlayEnd, 3.5)
    XCTAssertGreaterThan(L.impact, S.impact)  // a longer, visible fall
    XCTAssertGreaterThan(L.squashAmount, S.squashAmount)  // bigger squash
    XCTAssertGreaterThan(L.squash(L.impact + 0.06), 0.06)
    // Three floor bounces after leaving the head, each lower than the last.
    let floor = L.arcs.filter { !$0.fromHead }
    XCTAssertEqual(floor.count, 3)
    XCTAssertTrue(zip(floor, floor.dropFirst()).allSatisfy { $0.apex > $1.apex })
    // Still asleep a beat after impact.
    XCTAssertEqual(L.eyeOpenness(L.impact + 0.3), 0)
    // Slow blink: half, closed, open.
    XCTAssertEqual(L.eyeOpenness(1.50), 0.45, accuracy: 0.01)
    XCTAssertLessThan(L.eyeOpenness(1.76), 0.08)
    XCTAssertEqual(L.eyeOpenness(2.1), 1)
    // Glance left, then right, then back to you before the hop.
    XCTAssertLessThan(L.gaze(2.24), -0.1)
    XCTAssertGreaterThan(L.gaze(2.50), 0.1)
    XCTAssertEqual(L.gaze(L.hopAt), 0, accuracy: 0.001)
    XCTAssertLessThan(L.hop(L.hopAt + 0.08), -0.02)
    // A pause after the hop, then the flight; the page comes up as the tile lands.
    XCTAssertGreaterThan(L.flightStart - L.hopAt, 0.2)
    XCTAssertEqual(L.backdrop(L.flightStart), 1)
    XCTAssertEqual(L.backdrop(L.flightEnd), 0)
    XCTAssertEqual(L.flight(L.flightEnd), 1)
    XCTAssertGreaterThan(L.pageAt, L.flightStart)
    XCTAssertLessThan(L.pageAt, L.overlayEnd)
    XCTAssertEqual(L.ball(L.fadeEnd, startY: -3).opacity, 0)
    XCTAssertEqual(L.ball(L.impact, startY: -3).y, LaunchRevealTimeline.headY, accuracy: 1e-9)
    assertContinuous(L)
  }

  func assertContinuous(_ T: LaunchRevealTimeline, file: StaticString = #filePath, line: UInt = #line) {
    for t in stride(from: T.impact - 0.05, to: T.overlayEnd, by: 0.002) {
      let a = T.ball(t, startY: -3), b = T.ball(t + 0.002, startY: -3)
      XCTAssertLessThan(abs(a.y - b.y) + abs(a.x - b.x), 0.05, "jump at \(t)", file: file, line: line)
      XCTAssertLessThan(abs(T.eyeOpenness(t) - T.eyeOpenness(t + 0.002)), 0.05, file: file, line: line)
    }
  }
}
