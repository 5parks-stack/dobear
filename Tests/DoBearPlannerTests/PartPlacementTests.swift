import DoBearCore
import XCTest

@testable import DoBearPlanner

final class PartPlacementTests: XCTestCase {
  private let cal = AppCalendar.current
  private var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 10))! }
  private func at(_ day: Int, _ hour: Int) -> Date {
    cal.date(bySettingHour: hour, minute: 0, second: 0, of: cal.date(byAdding: .day, value: day, to: cal.startOfDay(for: now))!)!
  }
  private func input(_ change: (inout PlannerPreferences) -> Void = { _ in }) -> PlanningInput {
    var p = PlannerPreferences()
    p.workDays = [2, 3, 4, 5, 6]
    p.hours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
    p.avoidsMeals = false
    p.freezeHorizonMinutes = 0
    change(&p)
    return PlanningInput(interval: DateInterval(start: now, end: at(14, 0)), now: now, calendar: cal, preferences: p)
  }
  private func parts(_ minutes: Int, _ n: Int, due: Date? = nil) -> [TaskItem] {
    (0..<n).map { TaskItem(title: "Part \($0)", estimateMinutes: minutes, dueDate: due) }
  }
  private func blocks(_ parts: [TaskItem], _ found: [UUID: Block]) -> [Block] { parts.compactMap { found[$0.id] } }

  func testOneADaySkippingDaysOff() {
    let p = parts(60, 5)
    let found = blocks(p, PartPlacement.book(p, input: input { $0.restDays = [self.at(1, 0)] }))
    XCTAssertEqual(found.map { cal.startOfDay(for: $0.start) }, [0, 2, 3, 6, 7].map { at($0, 0) }, "rest day and weekend left alone")
  }

  func testTwoADayOnlyWhenNeeded() {
    let p = parts(60, 4, due: at(2, 0))
    let found = blocks(p, PartPlacement.book(p, input: input()))
    XCTAssertEqual(found.count, 4)
    XCTAssertEqual(Dictionary(grouping: found) { cal.startOfDay(for: $0.start) }.values.map(\.count).sorted(), [2, 2])
    XCTAssertTrue(found.allSatisfy { $0.end <= at(3, 0) })
  }

  func testStopsAtThePartThatDoesNotFit() {
    var i = input { $0.hours = WorkHours(startMinute: 9 * 60, endMinute: 11 * 60) }
    i.interval = DateInterval(start: at(1, 0), end: at(3, 0))
    let p = [TaskItem(title: "A", estimateMinutes: 60), TaskItem(title: "B", estimateMinutes: 180), TaskItem(title: "C", estimateMinutes: 30)]
    let found = PartPlacement.book(p, input: i, rush: true)
    XCTAssertEqual(Set(found.keys), [p[0].id], "the check at the end is never booked before what it checks")
  }

  func testEnergyFollowsTheFocusWindow() throws {
    var p = parts(60, 3)
    for i in p.indices { p[i].energy = .draining }
    let i = input { $0.deepWorkStartMinute = 14 * 60; $0.deepWorkEndMinute = 16 * 60; $0.energyAware = true }
    for b in blocks(p, PartPlacement.book(p, input: i)) { XCTAssertTrue((14..<16).contains(cal.component(.hour, from: b.start)), "\(b.start)") }
  }

  func testExactStartUnlessTaken() {
    var i = input()
    i.interval = DateInterval(start: at(1, 20), end: at(14, 0))
    let p = parts(30, 3)
    XCTAssertEqual(PartPlacement.book(p, input: i, startExactly: true)[p[0].id]?.start, at(1, 20))
    i.blocks = [Block(title: "Dinner", start: at(1, 20), end: at(1, 21))]
    let moved = PartPlacement.book(p, input: i, startExactly: true)[p[0].id]
    XCTAssertEqual(moved.map { cal.startOfDay(for: $0.start) }, at(2, 0))
  }

  func testOvernightHours() {
    var i = input { $0.hours = WorkHours(startMinute: 20 * 60, endMinute: 2 * 60) }
    i.interval = DateInterval(start: now, end: at(14, 0))
    let p = parts(120, 3)
    let found = blocks(p, PartPlacement.book(p, input: i))
    XCTAssertEqual(found.count, 3)
    for (a, b) in zip(found, found.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
  }
}
