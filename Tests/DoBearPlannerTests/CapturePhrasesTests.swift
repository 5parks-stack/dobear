import DoBearCore
import XCTest
@testable import DoBearPlanner

/// What people type into quick capture, at three in the afternoon on Wednesday 30 December 2026.
final class CapturePhrasesTests: XCTestCase {
  private var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }()
  private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 15))! }

  /// "title | do it on | due | minutes", with "-" for nothing.
  private func read(_ text: String, upcoming: Bool = true) -> String {
    let p = QuickCaptureParser.parse(text, now: now, calendar: cal, upcoming: upcoming)
    func day(_ d: Date?) -> String {
      guard let d else { return "-" }
      let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
      let time = c.hour == 0 && c.minute == 0 ? "" : String(format: " %d:%02d", c.hour!, c.minute!)
      return "\(c.day!)/\(c.month!)/\(c.year!)" + time
    }
    return [p.title, day(p.date), day(p.dueDate), p.durationMinutes.map(String.init) ?? "-"].joined(separator: " | ")
  }
  private func check(_ cases: [(String, String)], line: UInt = #line) {
    for (text, expected) in cases { XCTAssertEqual(read(text), expected, text, line: line) }
  }

  func testADateWithoutAYearIsTheNextOne() {
    check([("Dentist Jan 5", "Dentist | 5/1/2027 | - | -"), ("Dentist 5 Jan", "Dentist | 5/1/2027 | - | -"),
           ("Dentist on the 5th of January at 9am", "Dentist | 5/1/2027 9:00 | - | -"), ("Dentist, 5 Jan, 10:30", "Dentist | 5/1/2027 10:30 | - | -"),
           ("Submit essay due Jan 5", "Submit essay | - | 5/1/2027 | -"), ("Dec 31 party", "party | 31/12/2026 | - | -"),
           ("Dec 5 receipts", "receipts | 5/12/2026 | - | -"), ("Exam 29 Feb", "Exam | 29/2/2028 | - | -"),
           ("Flight Feb 30", "Flight Feb 30 | - | - | -"), ("Sync on 2027-02-03", "Sync | 3/2/2027 | - | -")])
    XCTAssertEqual(read("jan 5", upcoming: false), " | 5/1/2026 | - | -", "Search looks back")
  }

  func testUnknownGoalTagsStayWholeEvenWhenTheyLookLikeDatesOrDurations() {
    check([("File #tomorrow #30m #5pm", "File #tomorrow #30m #5pm | - | - | -"),
           ("Read #fri #2h tomorrow for 15 min", "Read #fri #2h | 31/12/2026 | - | 15")])
    let goal = Goal(title: "Tomorrow")
    let parsed = QuickCaptureParser.parse("File #tomorrow #5pm at 4pm", goals: [goal], now: now, calendar: cal)
    XCTAssertEqual(parsed.goalID, goal.id)
    XCTAssertEqual(parsed.title, "File #5pm")
    XCTAssertEqual(parsed.date, cal.date(byAdding: .hour, value: 1, to: now))
  }

  func testLengths() {
    check([("Write report 1.5 hours", "Write report | - | - | 90"), ("Write report 1,5h", "Write report | - | - | 90"),
           ("Revise 2-3 hours", "Revise | - | - | 180"), ("Chapter 5 2-3 hours", "Chapter 5 | - | - | 180"),
           ("Read 2 hours 10 pages", "Read 10 pages | - | - | 120"), ("Gym 1h 14:00", "Gym | 30/12/2026 14:00 | - | 60"),
           ("Gym 1h 30 tomorrow", "Gym | 31/12/2026 | - | 90"), ("Film 1:30h", "Film 1:30h | - | - | -"),
           ("Swim 400m", "Swim 400m | - | - | -"), ("9999h", "9999h | - | - | -"), ("0 min", "0 min | - | - | -")])
  }

  func testDueAndDoing() {
    check([("Submit essay due tomorrow 5pm", "Submit essay | - | 31/12/2026 17:00 | -"), ("Essay by Friday", "Essay | - | 1/1/2027 | -"),
           ("Send it by 5pm", "Send it | - | 30/12/2026 17:00 | -"), ("Send it by 5pm friday", "Send it | - | 1/1/2027 17:00 | -"),
           ("Slides thursday 2pm due fri", "Slides | 31/12/2026 14:00 | 1/1/2027 | -"),
           ("Dentist on Friday at 3pm for 45 min", "Dentist | 1/1/2027 15:00 | - | 45"), ("Friday: dentist", "dentist | 1/1/2027 | - | -")])
  }

  func testTimes() {
    check([("Call Sam 5.30pm", "Call Sam | 30/12/2026 17:30 | - | -"), ("Lunch 12-1pm", "Lunch | 30/12/2026 12:00 | - | 60"),
           ("Lunch 11-1pm", "Lunch | 30/12/2026 11:00 | - | 120"), ("Meet from 3pm to 4pm", "Meet | 30/12/2026 15:00 | - | 60"),
           ("Night shift 10pm-2am", "Night shift | 30/12/2026 22:00 | - | 240"), ("Class 14:00-15:30 Tue", "Class | 5/1/2027 14:00 | - | 90")])
  }

  func testOrdinaryWordsStay() {
    for text in ["Read The Sun", "I sat with Mum", "Buy sun cream", "Read today’s paper", "Gym every monday", "Email about last friday",
                 "Trip Fri-Sun", "5 may be late", "Stand by me", "Run 5k", "Plan May 2027 trip"] {
      XCTAssertEqual(read(text), text + " | - | - | -")
    }
    check([("Drop by Sam’s tomorrow", "Drop by Sam’s | 31/12/2026 | - | -"), ("Pay £1.50 today", "Pay £1.50 | 30/12/2026 | - | -")])
  }
}

extension CapturePhrasesTests {
  func testDurationsDoNotComeFromInsideACode() {
    check([("Check the A3M", "Check the A3M | - | - | -"),
           ("Replace CR2H for 30 min", "Replace CR2H | - | - | 30"),
           ("Read chapter2h 1h", "Read chapter2h | - | - | 60")])
  }
}

extension CapturePhrasesTests {
  func testInSoManyHoursIsNotALength() {
    check([("In 2 hours call the bank", "In 2 hours call the bank | - | - | -"), ("Run 10k in 50 min", "Run 10k | - | - | 50"),
           ("Meeting (30 min) at 3pm", "Meeting | 30/12/2026 15:00 | - | 30")])
  }

  func testEveningsAndTimesAlreadyGone() {
    check([("Call Mum tonight at 10", "Call Mum | 30/12/2026 22:00 | - | -"), ("Film at 8 tonight", "Film | 30/12/2026 20:00 | - | -"),
           ("Film 8:30 tonight", "Film | 30/12/2026 20:30 | - | -"), ("Call Mum tonight", "Call Mum | 30/12/2026 20:00 | - | -"),
           ("Read tonight at 21:30", "Read | 30/12/2026 21:30 | - | -"), ("Tonight look at 3 flats", "look at 3 flats | 30/12/2026 20:00 | - | -"),
           ("Call Sam at 5:30", "Call Sam | 30/12/2026 17:30 | - | -"), ("Class 5:30-6:30", "Class | 30/12/2026 17:30 | - | 60"),
           ("Run 5:30 tomorrow", "Run | 31/12/2026 5:30 | - | -"), ("Run 05:30", "Run | 30/12/2026 5:30 | - | -"),
           ("Standup 9:15", "Standup | 30/12/2026 9:15 | - | -"), ("Sleep 11:30-1:30 tonight", "Sleep | 30/12/2026 23:30 | - | 120")])
  }

  func testDayNamesInsideWebAddressesStay() {
    check([("Book Monday.com demo", "Book Monday.com demo | - | - | -"), ("Post it on Monday. Then rest", "Post it . Then rest | 4/1/2027 | - | -")])
  }
}
