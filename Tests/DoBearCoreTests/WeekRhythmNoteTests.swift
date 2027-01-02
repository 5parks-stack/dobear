import XCTest
@testable import DoBearCore

final class WeekRhythmNoteTests: XCTestCase {
  private let week: Set<Int> = [2, 3, 4, 5, 6]
  private func note(_ n: Int, _ days: Set<Int>) -> String { WeekRhythm.daysNote(sessions: n, picked: days, workDays: week).text }

  func testThePickedDaysAreExplained() {
    XCTAssertEqual(note(3, week), "3 sessions, spread across these 5 days.")
    XCTAssertEqual(note(3, [2, 4, 6]), "3 sessions, one on each day you picked.")
    XCTAssertEqual(note(3, []), "3 sessions, on any of your working days.")
    XCTAssertEqual(note(1, [2, 4]), "1 session, on one of these 2 days.")
    XCTAssertEqual(note(1, [2]), "1 session, on this day.")
  }

  func testTooFewUsableDaysAsksForMore() {
    // Saturday and Sunday are off, so only Monday counts.
    let short = WeekRhythm.daysNote(sessions: 2, picked: [1, 2, 7], workDays: week)
    XCTAssertTrue(short.short)
    XCTAssertEqual(short.text, "Choose more days to fit all 2 sessions.")
    XCTAssertTrue(WeekRhythm.daysNote(sessions: 6, picked: [], workDays: week).short)
  }
}
