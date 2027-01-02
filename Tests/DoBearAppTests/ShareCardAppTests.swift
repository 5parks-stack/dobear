import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

@MainActor final class ShareCardAppTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

  override func setUp() { TimeFormat.styleOverride = .twelve }
  override func tearDown() { TimeFormat.styleOverride = nil }

  private func clock(hour: Int, days: Int = 12) -> ShareCard {
    let today = utc.startOfDay(for: now)
    return .clock(BearClock(sessions: (1...days).map { d in
      var s = FocusSession(title: "Secret task", start: utc.date(byAdding: .hour, value: hour - 24 * d, to: today)!, plannedMinutes: 25)
      s.end = s.start.addingTimeInterval(3600)
      return s
    }, through: now, calendar: utc))
  }

  private func climb(weeks: Int = 12, daysAgo: Int, done: Int, open: Int = 1) -> ShareCard {
    let start = utc.date(byAdding: .day, value: -daysAgo, to: utc.startOfDay(for: now))!
    let season = Season(title: "Secret season", start: start, end: utc.date(byAdding: .day, value: weeks * 7, to: start)!)
    let goal = Goal(seasonId: season.id, title: "Secret goal")
    let milestones = (0..<done + open).map { i in
      var m = Milestone(goalId: goal.id, title: "Secret milestone", order: i)
      if i < done { m.isDone = true; m.completedAt = start.addingTimeInterval(3600) }
      return m
    }
    return .climb(SeasonClimb(season: season, goals: [goal], milestones: milestones, now: now, calendar: utc)!)
  }

  func testPostLines() {
    XCTAssertEqual(clock(hour: 23).postLine, "Apparently I’m a Night Bear. What are you?")
    XCTAssertEqual(clock(hour: 6).postLine, "Apparently I’m a Dawn Bear. What are you?")
    XCTAssertEqual(clock(hour: 11).postLine, "Apparently I’m a Day Bear. What are you?")
    XCTAssertEqual(clock(hour: 18).postLine, "Apparently I’m a Dusk Bear. What are you?")
    XCTAssertEqual(clock(hour: 18, days: 4).postLine, "My first-week focus clock. Which bear will I be?")
    XCTAssertEqual(climb(daysAgo: 100, done: 9).postLine, "12 weeks, 9 flags. This was my climb.")
    XCTAssertEqual(climb(weeks: 1, daysAgo: 20, done: 1).postLine, "1 week, 1 flag. This was my climb.")
    XCTAssertEqual(climb(daysAgo: 2, done: 1).postLine, "1 week in, 1 flag up. Still climbing.")
    XCTAssertEqual(climb(daysAgo: 38, done: 5).postLine, "6 weeks in, 5 flags up. Still climbing.")
    XCTAssertEqual(climb(daysAgo: 38, done: 5, open: 0).postLine, "6 weeks, 5 flags. I’m at the top.")
    XCTAssertEqual(climb(daysAgo: 1, done: 0).postLine, "At base camp. The climb starts here.")
    XCTAssertEqual(climb(daysAgo: 100, done: 0).postLine, "Back at base camp, planning the next climb.")
  }

  func testWordsArePrivatePlainAndHonest() {
    XCTAssertEqual(ShareClockButton.waiting(1), "1 more focus day until your focus clock")
    XCTAssertEqual(ShareClockButton.waiting(3), "3 more focus days until your focus clock")
    XCTAssertEqual(ShareCard.hours(from: 22), "10 PM to 2 AM")
    for card in [clock(hour: 23), clock(hour: 9, days: 3), climb(daysAgo: 38, done: 5), climb(daysAgo: 100, done: 3), climb(daysAgo: 1, done: 0)] {
      for text in [card.postLine, card.note, card.spoken, card.panelTitle, card.fileName] {
        XCTAssertFalse(text.contains("Secret"), text)
        XCTAssertFalse(text.contains("—") || text.localizedCaseInsensitiveContains("best") || text.localizedCaseInsensitiveContains("peak"), text)
      }
    }
    XCTAssertTrue(clock(hour: 23).note.contains("shows roughly when you work"))
  }

  func testFormats() throws {
    XCTAssertEqual(ShareFormat.allCases.map(\.rawValue), ["Story", "Square", "Transparent"])
    for card in [clock(hour: 23), climb(daysAgo: 38, done: 5)] {
      for format in ShareFormat.allCases {
        let image = try XCTUnwrap(ShareRender.image(card, format))
        XCTAssertEqual([image.width, image.height], format == .story ? [1080, 1920] : [1080, 1080])
        // The corner of the transparent one is empty; the others are covered.
        let rep = NSBitmapImageRep(cgImage: image)
        XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: 2, y: 2)).alphaComponent, format == .sticker ? 0 : 1)
      }
    }
  }

  func testPicturesAreRepeatableAndCarryNoMetadata() throws {
    for card in [clock(hour: 23), climb(daysAgo: 100, done: 5)] {
      let png = try XCTUnwrap(ShareRender.png(card, .square))
      for format in ShareFormat.allCases {
        let first = ShareRender.png(card, format)
        for _ in 0..<5 { XCTAssertEqual(first, ShareRender.png(card, format)) }
      }
      XCTAssertNotNil(NSImage(data: png))
      let bytes = [UInt8](png)
      var at = 8, names = Set<String>()
      while at + 12 <= bytes.count {
        names.insert(String(bytes: bytes[at + 4..<at + 8], encoding: .ascii)!)
        at += 12 + bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
      }
      XCTAssertTrue(names.isSubset(of: ["IHDR", "PLTE", "tRNS", "sRGB", "gAMA", "cHRM", "IDAT", "IEND"]), "\(names)")
      XCTAssertTrue(names.isSuperset(of: ["IHDR", "IDAT", "IEND"]))
    }
  }

  /// Names appear only when asked for, so the two pictures must differ.
  func testGoalNamesAreOffByDefault() throws {
    let card = climb(daysAgo: 38, done: 5)
    XCTAssertEqual(ShareRender.png(card, .story), ShareRender.png(card, .story, showNames: false))
    XCTAssertNotEqual(ShareRender.png(card, .story), ShareRender.png(card, .story, showNames: true))
  }
}
