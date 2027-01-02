import XCTest
import DoBearCore
@testable import DoBearPlanner

final class ForecastClampTests: XCTestCase {
    let cal = Calendar(identifier: .gregorian)
    func day(_ n: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 9, day: 1))!.addingTimeInterval(Double(n) * 86400) }

    func testAheadClampsAtHundredAndStopsAtFinish() {
        let season = Season(title: "S", start: day(0), end: day(84))
        let goal = Goal(title: "G", targetValue: 10, progressValue: 5)
        let f = InsightStats.forecast(goal: goal, season: season, milestones: [], today: day(7), calendar: cal)
        XCTAssertEqual(f.projectedAtEnd, 1)
        XCTAssertTrue(f.willFinish)
        XCTAssertEqual(f.projectedFinish!.timeIntervalSince(day(14)), 0, accuracy: 1)
        XCTAssertEqual(f.projectionEnd.fraction, 1)
        XCTAssertEqual(f.projectionEnd.date.timeIntervalSince(day(14)), 0, accuracy: 1)
        XCTAssertLessThanOrEqual(f.actual.map(\.fraction).max()!, 1)
    }

    func testBehindProjectsToSeasonEndBelowHundred() {
        let season = Season(title: "S", start: day(0), end: day(84))
        let goal = Goal(title: "G", targetValue: 10, progressValue: 2)
        let f = InsightStats.forecast(goal: goal, season: season, milestones: [], today: day(42), calendar: cal)
        XCTAssertFalse(f.willFinish)
        XCTAssertNil(f.projectedFinish)
        XCTAssertEqual(f.projectedAtEnd, 0.4, accuracy: 0.001)
        XCTAssertEqual(f.projectionEnd.date, day(84))
        XCTAssertEqual(f.neededFractionPerWeek, 0.8 / 6, accuracy: 0.001)
        XCTAssertEqual(f.neededPerWeek, 8.0 / 6, accuracy: 0.001)
    }

    func testOverTargetNeverExceedsHundred() {
        let season = Season(title: "S", start: day(0), end: day(84))
        let goal = Goal(title: "G", targetValue: 10, progressValue: 14)
        let f = InsightStats.forecast(goal: goal, season: season, milestones: [], today: day(20), calendar: cal)
        XCTAssertEqual(f.projectedAtEnd, 1)
        XCTAssertEqual(f.projectionEnd.fraction, 1)
        XCTAssertEqual(f.neededPerWeek, 0)
        XCTAssertLessThanOrEqual(f.projectionEnd.date, day(20))
    }
}
