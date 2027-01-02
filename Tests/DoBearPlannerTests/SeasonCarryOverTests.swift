import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Carrying unfinished goals into a new season, the season-ended check and the recap's per-kind line.
final class SeasonCarryOverTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    func d(_ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 1 + day))! }
    func goal(_ kind: GoalKind, _ title: String, season: UUID) -> Goal {
        var g = Goal(seasonId: season, title: title, now: d(0))
        g.kind = kind
        return g
    }

    func testCandidatesPreselectKeepUpAndRunningProjects() {
        let old = UUID()
        let keep = goal(.keepUp, "Sleep", season: old)
        let project = goal(.project, "App", season: old)
        var pausedProject = goal(.project, "Book", season: old)
        pausedProject.pausedAt = d(3)
        let standard = goal(.standard, "Run", season: old)
        let outcome = goal(.outcome, "Maths", season: old)
        var resolved = goal(.outcome, "Physics", season: old)
        resolved.result = GoalResult(text: "A", date: d(5))
        var done = goal(.standard, "Done", season: old)
        done.completedAt = d(4)
        var archived = goal(.keepUp, "Old", season: old)
        archived.archived = true
        let elsewhere = goal(.keepUp, "Other", season: UUID())
        let list = SeasonCarryOver.candidates(
            from: old, goals: [outcome, standard, pausedProject, project, keep, resolved, done, archived, elsewhere])
        XCTAssertEqual(list.map(\.goal.title), ["Sleep", "App", "Book", "Run", "Maths"])
        XCTAssertEqual(list.filter(\.preselected).map(\.goal.title), ["Sleep", "App"])
        XCTAssertTrue(SeasonCarryOver.candidates(from: nil, goals: [keep]).isEmpty)
    }

    func testApplyMovesChosenGoalsAndClearsOldDates() {
        let old = Season(title: "S1", start: d(0), end: d(84))
        let new = Season(title: "S2", start: d(84), end: d(168))
        var keep = goal(.keepUp, "Sleep", season: old.id)
        keep.startDate = d(10)
        keep.endDate = d(200)
        let stay = goal(.standard, "Run", season: old.id)
        var data = AppData()
        data.goals = [keep, stay]
        let moved = SeasonCarryOver.apply([keep.id], to: new, in: &data, now: d(85))
        XCTAssertEqual(moved, [keep.id])
        XCTAssertEqual(data.goals[0].seasonId, new.id)
        XCTAssertNil(data.goals[0].startDate, "A start before the new season is cleared")
        XCTAssertEqual(data.goals[0].endDate, d(200), "A later end date is kept")
        XCTAssertEqual(data.goals[0].updatedAt, d(85))
        XCTAssertEqual(data.goals[1].seasonId, old.id)
        // Already there: nothing to do.
        XCTAssertTrue(SeasonCarryOver.apply([keep.id], to: new, in: &data, now: d(86)).isEmpty)
    }

    func testPreviousSeasonAndSeasonEnded() {
        let s1 = Season(title: "S1", start: d(0), end: d(84))
        let s2 = Season(title: "S2", start: d(84), end: d(168))
        XCTAssertEqual(SeasonCarryOver.previousSeason(before: d(84), seasons: [s2, s1])?.title, "S1")
        XCTAssertNil(SeasonCarryOver.previousSeason(before: d(0), seasons: [s1]))
        XCTAssertFalse(SeasonCarryOver.seasonEnded(s1, seasons: [s1], now: d(50)))
        XCTAssertTrue(SeasonCarryOver.seasonEnded(s1, seasons: [s1], now: d(90)))
        XCTAssertFalse(SeasonCarryOver.seasonEnded(s1, seasons: [s1, s2], now: d(90)), "A live season takes over")
        XCTAssertFalse(SeasonCarryOver.seasonEnded(nil, seasons: [], now: d(90)))
    }

    func testRecapLinePerKind() {
        let season = DateInterval(start: d(0), end: d(84))
        let s = UUID()
        let standard = goal(.standard, "Run", season: s)
        XCTAssertEqual(GoalKindRules.recapLine(goal: standard, season: season, log: [], hours: 12.5, fraction: 0.4),
                       TimeFormat.duration(hours: 12.5) + " · 40%")

        var outcome = goal(.outcome, "Maths", season: s)
        XCTAssertTrue(GoalKindRules.recapLine(goal: outcome, season: season, log: [], hours: 3, fraction: 0)
            .hasPrefix("Awaiting result"))
        outcome.targetText = "80%"
        outcome.result = GoalResult(text: "82%", percent: 82, hit: true, date: d(60))
        XCTAssertEqual(GoalKindRules.recapLine(goal: outcome, season: season, log: [], hours: 3, fraction: 0),
                       "Hit · 82% (target 80%)")

        var keep = goal(.keepUp, "Sleep", season: s)
        keep.bandMin = 7; keep.bandMax = 8
        let checks = [7.5, 6, 8, 9].enumerated().map {
            GoalLogEntry(goalId: keep.id, kind: .checkIn, date: d(1 + $0.offset), value: $0.element)
        }
        let outside = GoalLogEntry(goalId: keep.id, kind: .checkIn, date: d(100), value: 7)
        XCTAssertEqual(GoalKindRules.recapLine(goal: keep, season: season, log: checks + [outside], hours: 0, fraction: 0),
                       "In range 2 of 4")
        XCTAssertEqual(GoalKindRules.recapLine(goal: keep, season: season, log: [], hours: 0, fraction: 0), "No check-ins")

        let stretch = goal(.stretch, "Speak", season: s)
        let attempts = (1...3).map { GoalLogEntry(goalId: stretch.id, kind: .attempt, date: d($0)) }
        XCTAssertTrue(GoalKindRules.recapLine(goal: stretch, season: season, log: attempts, hours: 1, fraction: 0)
            .hasPrefix("3 attempts"))

        let project = goal(.project, "App", season: s)
        let shipped = GoalLogEntry(goalId: project.id, kind: .shipped, date: d(5), text: "v1")
        XCTAssertEqual(GoalKindRules.recapLine(goal: project, season: season, log: [shipped], hours: 20, fraction: 0),
                       "Shipped 1 · " + TimeFormat.duration(hours: 20))
    }
}
