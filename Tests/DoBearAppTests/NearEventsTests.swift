import DoBearCore
import XCTest

@testable import DoBear

private final class DatedCalendar: CalendarService, @unchecked Sendable {
  var all: [ExternalEvent] = []
  func calendarAccess() -> AccessState { .granted }
  func requestCalendarAccess() async -> Bool { true }
  func calendars() -> [CalendarInfo] { [CalendarInfo(id: "c", title: "Work", sourceTitle: "", colorHex: "", isWritable: false)] }
  func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] {
    all.filter { $0.start < interval.end && $0.end > interval.start }
  }
  func ensureDoBearCalendar(existingId: String?) throws -> String { "d" }
  func upsertMirror(of block: Block, calendarId: String) throws -> String { "m" }
  func deleteMirror(eventId: String) throws {}
  func onChange(_ handler: @escaping @Sendable () -> Void) {}
}

/// The next two weeks of meetings are known whatever month the calendar shows.
@MainActor final class NearEventsTests: XCTestCase {
  func testTheNextTwoWeeksAreLoadedFromAnyMonth() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-near-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { AppClock.override = nil; try? FileManager.default.removeItem(at: folder) }
    let env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.remindersService = nil
    let cal = env.calendar
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    AppClock.override = at(2026, 12, 31, 9)
    let service = DatedCalendar()
    service.all = [at(2026, 12, 31, 15), at(2027, 1, 9, 11), at(2027, 1, 13, 10)].enumerated().map {
      ExternalEvent(id: "e\($0.offset)", calendarId: "c", calendarTitle: "Work", title: "Meeting", start: $0.element,
                    end: $0.element.addingTimeInterval(3600), isAllDay: false, isPrivate: false)
    }
    env.calendarService = service
    for shown in [at(2026, 12, 31, 9), at(2026, 6, 15, 9), at(2027, 3, 15, 9)] {
      env.events = []
      env.selectedDate = shown
      env.refreshEvents()
      for _ in 0..<40 where env.events.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
      XCTAssertEqual(env.events.map(\.id).sorted(), ["e0", "e1", "e2"], "\(shown)")
      XCTAssertEqual(env.input(DateInterval(start: AppClock.now, duration: 14 * 86_400)).events.count, 3)
    }
  }

  func testAPrivateEventNeverShowsItsName() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-near-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
    var e = ExternalEvent(id: "e", calendarId: "near-tests", calendarTitle: "", title: "Clinic", start: Date(), end: Date(), isAllDay: false, isPrivate: true)
    XCTAssertEqual(e.shownTitle(store), "Busy")
    e.isPrivate = false
    XCTAssertEqual(e.shownTitle(store), "Clinic")
  }

  func testHidingWeekendsNeverEmptiesTheWeek() {
    let cal = AppCalendar.current, day = Date()
    XCTAssertEqual(CalendarView.days(.week, on: day, only: [2, 4], calendar: cal).count, 2)
    XCTAssertEqual(CalendarView.days(.week, on: day, only: [], calendar: cal).count, 7)
    XCTAssertEqual(CalendarView.days(.week, on: day, only: nil, calendar: cal).count, 7)
    XCTAssertEqual(CalendarView.days(.three, on: day, only: [], calendar: cal).count, 3)
  }
}
