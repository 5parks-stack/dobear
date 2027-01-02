import XCTest
@testable import DoBearAI
import DoBearCore
import DoBearPlanner

final class AvailabilityFactsTests: XCTestCase {
  var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
  func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: h, minute: m))! }

  func testGapsBetweenCommitments() {
    var prefs = PlannerPreferences(); prefs.workDays = Set(1...7)  // 9–18
    let busy = [DateInterval(start: at(11), end: at(12)), DateInterval(start: at(12, 5), end: at(13)), DateInterval(start: at(16), end: at(17))]
    let a = ContextGateway.availability(now: at(10), prefs: prefs, busy: busy, cal: cal)
    XCTAssertEqual(a.gaps.map { Int($0.duration / 60) }, [60, 180, 60], "a 5-minute gap isn't worth listing")
    XCTAssertEqual(a.freeMinutes, 305, "but it is free time, as on Today")
    let load = DayLoad(work: DateInterval(start: at(9), end: at(18)), blocks: busy.map { Block(title: "B", start: $0.start, end: $0.end) }, events: [], now: at(10))
    XCTAssertEqual(a.freeMinutes, load.free)
    XCTAssertFalse(a.busyNow)
    XCTAssertEqual(a.nextBusy, at(11))
  }

  func testAfterHoursAndDueWords() {
    var prefs = PlannerPreferences(); prefs.workDays = Set(1...7)
    let a = ContextGateway.availability(now: at(19), prefs: prefs, busy: [], cal: cal)
    XCTAssertEqual(a.freeMinutes, 0)
    XCTAssertEqual(ContextGateway.dueWords(at(8), now: at(19), cal: cal), "today")
    XCTAssertEqual(ContextGateway.dueWords(at(8).addingTimeInterval(-2 * 86400), now: at(19), cal: cal), "overdue by 2 days")
    XCTAssertEqual(ContextGateway.dueWords(at(8).addingTimeInterval(86400), now: at(19), cal: cal), "tomorrow")
  }
}

final class ChatFollowUpTests: XCTestCase {
  func testSingleTarget() {
    XCTAssertTrue(ChatIntent.singleTarget("schedule it"))
    XCTAssertTrue(ChatIntent.singleTarget("move that to tomorrow"))
    XCTAssertFalse(ChatIntent.singleTarget("schedule all of them"))
    XCTAssertFalse(ChatIntent.singleTarget("plan my week"))
  }

  func testTimesMatch() {
    let cal = Calendar.current
    let start = cal.date(bySettingHour: 11, minute: 0, second: 0, of: Date())!
    let b = Block(title: "Essay", start: start, end: start.addingTimeInterval(1800))
    XCTAssertTrue(SkillValidator.timesMatch("Booked at 11:00 until 11:30", [b]))
    XCTAssertTrue(SkillValidator.timesMatch("Fits the morning", [b]))
    XCTAssertFalse(SkillValidator.timesMatch("Moves to Tue 15:30", [b]))
    XCTAssertFalse(SkillValidator.timesMatch("at 9:15 pm", [b]))
  }

  func testWeekCheckInSharesData() {
    let s = CoachScope.suggested(for: "How’s my week going?", goals: [])
    XCTAssertTrue(s.shares.isSuperset(of: [.tasks, .schedule, .goals]))
  }
}
