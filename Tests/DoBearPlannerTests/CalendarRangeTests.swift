import XCTest
@testable import DoBearCore
@testable import DoBearPlanner

final class CalendarRangeTests: XCTestCase {
  var cal = Calendar(identifier: .gregorian)
  override func setUp() { cal.timeZone = TimeZone(identifier: "UTC")! }
  func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: h, minute: m))!
  }

  func testHoursControlOnlyOnOutwardPull() {
    XCTAssertNil(CalendarRange.pulledEdge(delta: 8, offset: 100, lower: -10, upper: 200))
    XCTAssertNil(CalendarRange.pulledEdge(delta: -5, offset: -10, lower: -10, upper: 200))
    XCTAssertNil(CalendarRange.pulledEdge(delta: 3, offset: 200, lower: -10, upper: 200))
    XCTAssertEqual(CalendarRange.pulledEdge(delta: 6, offset: -14, lower: -10, upper: 200), true)
    XCTAssertEqual(CalendarRange.pulledEdge(delta: -7, offset: 203, lower: -10, upper: 200), false)
    XCTAssertEqual(CalendarRange.pulledEdge(delta: -2, offset: 0, lower: 0, upper: 0), false)
  }

  func testSameDayWindow() {
    let r = CalendarRange.visible(work: WorkHours(startMinute: 9 * 60 + 30, endMinute: 17 * 60 + 15), wholeDay: false)
    XCTAssertEqual(r.startMinute, 9 * 60)
    XCTAssertEqual(r.endMinute, 18 * 60)
    XCTAssertEqual(r.hours, 9)
  }

  func testOvernightWindow() {
    let r = CalendarRange.visible(work: WorkHours(startMinute: 8 * 60, endMinute: 60), wholeDay: false)
    XCTAssertEqual(r.startMinute, 480)
    XCTAssertEqual(r.endMinute, 25 * 60)
    XCTAssertEqual(r.hours, 17)
    let iv = r.interval(on: at(10, 0), calendar: cal)
    XCTAssertEqual(iv.start, at(10, 8))
    XCTAssertEqual(iv.end, at(11, 1))
  }

  func testWholeDayAndFullWindows() {
    XCTAssertTrue(CalendarRange.visible(work: WorkHours(), wholeDay: true).isWholeDay)
    XCTAssertTrue(CalendarRange.visible(work: WorkHours(startMinute: 540, endMinute: 540), wholeDay: false).isWholeDay)
    XCTAssertEqual(CalendarRange.wholeDay.hours, 24)
  }

  func testOvernightItemRendersInExactlyOneColumn() {
    let r = CalendarRange.visible(work: WorkHours(startMinute: 8 * 60, endMinute: 60), wholeDay: false)
    // 12:30 AM on the 11th belongs to the 10th's column (bottom), not the 11th's (top).
    let s = at(11, 0, 30), e = at(11, 0, 50)
    XCTAssertEqual(r.placement(start: s, end: e, on: at(10, 0), calendar: cal), .visible)
    XCTAssertEqual(r.placement(start: s, end: e, on: at(11, 0), calendar: cal), .elsewhere)
    // Every instant across several days has exactly one home column.
    var t = at(9, 0)
    while t < at(13, 0) {
      let homes = (8...13).filter { r.placement(start: t, end: t.addingTimeInterval(60), on: at($0, 0), calendar: cal) != .elsewhere }
      XCTAssertEqual(homes.count, 1, "\(t)")
      t.addTimeInterval(1800)
    }
  }

  func testGapItemsAreCountedEarlierOrLater() {
    let r = CalendarRange.visible(work: WorkHours(startMinute: 8 * 60, endMinute: 60), wholeDay: false)
    // 2 AM (gap, before the 4:30 midpoint) is "later" for the previous day; 6 AM is "earlier" for the same day.
    XCTAssertEqual(r.placement(start: at(11, 2), end: at(11, 3), on: at(10, 0), calendar: cal), .later)
    XCTAssertEqual(r.placement(start: at(11, 6), end: at(11, 7), on: at(11, 0), calendar: cal), .earlier)
    // A block overlapping the window start is visible.
    XCTAssertEqual(r.placement(start: at(11, 7), end: at(11, 9), on: at(11, 0), calendar: cal), .visible)
  }

  func testSameDayEarlierAndLater() {
    let r = CalendarRange.visible(work: WorkHours(startMinute: 9 * 60, endMinute: 17 * 60), wholeDay: false)
    XCTAssertEqual(r.placement(start: at(10, 7), end: at(10, 8), on: at(10, 0), calendar: cal), .earlier)
    XCTAssertEqual(r.placement(start: at(10, 18), end: at(10, 19), on: at(10, 0), calendar: cal), .later)
    XCTAssertEqual(r.placement(start: at(10, 12), end: at(10, 13), on: at(10, 0), calendar: cal), .visible)
    let q = r.homeInterval(on: at(10, 0), calendar: cal)
    XCTAssertTrue(q.contains(at(10, 3)) && q.contains(at(10, 22)))
  }

  func testExpandsToIncludeLateAndEarlyItems() {
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
    let day = c.date(from: DateComponents(year: 2026, month: 12, day: 16))!
    let base = CalendarRange(startMinute: 9 * 60, endMinute: 17 * 60)
    func at(_ m: Int) -> Date { day.addingTimeInterval(Double(m) * 60) }
    XCTAssertEqual(base.expanded(toInclude: [], days: [day], calendar: c), base)
    XCTAssertEqual(base.expanded(toInclude: [(at(23 * 60), at(23 * 60 + 30))], days: [day], calendar: c),
                   CalendarRange(startMinute: 540, endMinute: 1440))
    XCTAssertEqual(base.expanded(toInclude: [(at(6 * 60 + 10), at(6 * 60 + 40))], days: [day], calendar: c),
                   CalendarRange(startMinute: 360, endMinute: 1020))
    // Past midnight: 0:30-1:15 next day stays in this column's evening.
    XCTAssertEqual(base.expanded(toInclude: [(at(1470), at(1515))], days: [day], calendar: c).endMinute, 1560)
    // Not in a shown day: ignored.
    XCTAssertEqual(base.expanded(toInclude: [(at(-3000), at(-2900))], days: [day], calendar: c), base)
    XCTAssertEqual(base.expanded(toInclude: [(at(60), at(90)), (at(1400), at(1430))], days: [day], calendar: c),
                   CalendarRange(startMinute: 60, endMinute: 1440))
  }
}

extension CalendarRangeTests {
  func testColumnAndExpansionFollowLocalHoursWhenClocksChange() {
    cal.timeZone = TimeZone(identifier: "America/New_York")!
    func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
      cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    for (month, day) in [(3, 8), (11, 1)] {
      let midnight = local(month, day, 0)
      let next = local(month, day + 1, 0)
      let r = CalendarRange(startMinute: 540, endMinute: 1020)
      XCTAssertEqual(CalendarRange.wholeDay.interval(on: midnight, calendar: cal), DateInterval(start: midnight, end: next))
      XCTAssertEqual(r.interval(on: midnight, calendar: cal), DateInterval(start: local(month, day, 9), end: local(month, day, 17)))
      let drop = CalendarSelectionMath.groupDropStart(y: 540, hourHeight: 60, intervalStart: midnight,
                                                       gridMinutes: 1440, free: false, calendar: cal)
      XCTAssertEqual(drop, local(month, day, 9))
      XCTAssertEqual(CalendarRange.gridMinutes(from: midnight, to: drop, calendar: cal), 540)
      let early = local(month, day, 8, 30), late = local(month, day, 17, 30)
      XCTAssertEqual(r.expanded(toInclude: [(early, late)], days: [midnight], calendar: cal),
                     CalendarRange(startMinute: 480, endMinute: 1080))
      let night = CalendarRange(startMinute: 480, endMinute: 1500)
      XCTAssertEqual(night.homeDay(of: local(month, day, 4, 29), calendar: cal), local(month, day - 1, 0))
      XCTAssertEqual(night.homeDay(of: local(month, day, 4, 30), calendar: cal), midnight)
    }
  }
}
