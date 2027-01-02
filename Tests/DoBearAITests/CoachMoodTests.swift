import DoBearCore
import XCTest

@testable import DoBearAI

final class CoachMoodTests: XCTestCase {
  var cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }()
  lazy var day = cal.date(from: DateComponents(year: 2026, month: 11, day: 18))!
  func at(_ h: Int, _ m: Int = 0) -> Date { day.addingTimeInterval(Double(h * 3600 + m * 60)) }

  func testContexts() {
    for c: CoachMoodContext in [.planReview, .changeReview, .dailyReview, .weeklyReview, .applied, .chatIdle, .coachButton, .coachHeader] {
      XCTAssertEqual(CoachMood.for(context: c), .warm, "\(c)")
    }
    for c: CoachMoodContext in [.proposalReady, .lateStart, .notificationsOff, .thinking] {
      XCTAssertEqual(CoachMood.for(context: c), .alert, "\(c)")
    }
    XCTAssertEqual(CoachMood.for(context: .topThingNotStarted), .focused)
    XCTAssertEqual(CoachMood.for(context: .goalAtRisk), .focused)
  }

  func testHeadphonesOnlyWhileThinking() {
    for c in CoachMoodContext.allCases {
      XCTAssertEqual(CoachMood.headphones(for: c), c == .thinking, "\(c)")
    }
  }

  func testNudgeKinds() {
    XCTAssertEqual(CoachMood.for(nudge: .overdueTask, moves: 0), .focused)
    XCTAssertEqual(CoachMood.for(nudge: .repeatedReschedules, moves: 0), .focused)
    XCTAssertEqual(CoachMood.for(nudge: .goalBehind, moves: 0), .focused)
    XCTAssertEqual(CoachMood.for(nudge: .untouchedTopThing, moves: 0), .focused)
    XCTAssertEqual(CoachMood.for(nudge: .lateStart, moves: 0), .alert)
    XCTAssertEqual(CoachMood.for(nudge: .missedBlock, moves: 0), .alert, "first miss is news")
    XCTAssertEqual(CoachMood.for(nudge: .missedBlock, moves: 1), .focused, "missed after a reschedule")
    XCTAssertEqual(CoachMood.for(nudge: .noDailySync, moves: 0), .warm)
  }

  func testPutOffBeatsKind() {
    XCTAssertEqual(CoachMood.for(nudge: .lateStart, moves: 2), .alert)
    XCTAssertEqual(CoachMood.for(nudge: .lateStart, moves: 3), .focused)
    XCTAssertEqual(CoachMood.for(nudge: .overbookedDay, moves: 5), .focused)
  }

  func testNudgeReadsMoveCountsFromData() {
    var d = AppData()
    d.settings.focus.taskStart = .focus
    var b = Block(title: "Write", start: at(9), end: at(10))
    d.blocks = [b]
    let late = { NudgeRules.evaluate(NudgeContext(data: d, now: self.at(9, 20), calendar: self.cal)).first { $0.kind == .lateStart }! }
    XCTAssertEqual(CoachMood.for(nudge: late(), data: d), .alert)
    b.moveCount = 3
    d.blocks = [b]
    XCTAssertEqual(CoachMood.for(nudge: late(), data: d), .focused)
  }
}
