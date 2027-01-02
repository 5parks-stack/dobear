import DoBearCore
import EventKit
import XCTest
@testable import DoBear
@testable import DoBearIntegrations

/// Editing an event keeps the days it covers. These events exist only in memory: nothing is saved and no access is asked for.
final class AllDayEventTests: XCTestCase {
  private let store = EKEventStore()
  private let cal = AppCalendar.current
  private func at(_ day: Int, _ hour: Int = 0) -> Date { cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))! }

  /// An event as EventKit hands it back: all day, it ends at the last second of its last day.
  private func event(_ first: Int, _ last: Int) -> EKEvent {
    let e = EKEvent(eventStore: store)
    e.isAllDay = true; e.startDate = at(first); e.endDate = at(last + 1).addingTimeInterval(-1)
    return e
  }
  private func edited(_ e: EKEvent, _ change: (inout EventDraft) -> Void) throws -> EKEvent {
    let seen = ExternalEvent(id: "e", calendarId: "c", calendarTitle: "Home", title: "Trip", start: e.startDate, end: e.endDate, isAllDay: e.isAllDay, isPrivate: false)
    var draft = EventCreation.draft(from: seen, calendar: cal)
    change(&draft)
    EventKitCalendarService.setTimes(of: e, to: try EventCreation.normalized(draft, calendar: cal))
    return e
  }
  private func check(_ e: EKEvent, _ start: Date, _ end: Date, allDay: Bool, line: UInt = #line) {
    XCTAssertEqual(e.startDate, start, line: line)
    XCTAssertEqual(e.endDate.timeIntervalSince(end), 0, accuracy: 0.5, line: line)
    XCTAssertEqual(e.isAllDay, allDay, line: line)
  }

  func testARenamedAllDayEventKeepsItsDays() throws {
    check(try edited(event(5, 5)) { $0.title = "New" }, at(5), at(6).addingTimeInterval(-1), allDay: true)
    check(try edited(event(5, 7)) { $0.title = "New" }, at(5), at(8).addingTimeInterval(-1), allDay: true)
  }

  func testAllDayToATimeAndBack() throws {
    let e = try edited(event(5, 5)) { $0.isAllDay = false; $0.start = at(5, 10); $0.end = at(5, 11) }
    check(e, at(5, 10), at(5, 11), allDay: false)
    check(try edited(e) { $0.isAllDay = true }, at(5), at(6).addingTimeInterval(-1), allDay: true)
  }

  func testAReminderDueOnADayHasNoTime() {
    let day = EventKitRemindersService.dueComponents(at(5)), time = EventKitRemindersService.dueComponents(at(5, 17))
    XCTAssertNil(day.hour)
    XCTAssertEqual([day.year, day.month, day.day], [2027, 1, 5])
    XCTAssertEqual([time.day, time.hour, time.minute], [5, 17, 0])
    // Read back, it is the same moment, so the next sync has nothing to do.
    XCTAssertEqual(cal.date(from: day), at(5))
    XCTAssertEqual(cal.date(from: time), at(5, 17))
  }

  func testMovingAnAllDayEvent() throws {
    check(try edited(event(14, 15)) { $0.start = at(5); $0.end = at(6) }, at(5), at(7).addingTimeInterval(-1), allDay: true)
    check(try edited(event(5, 5)) { $0.start = at(14); $0.end = at(14) }, at(14), at(15).addingTimeInterval(-1), allDay: true)
  }
}
