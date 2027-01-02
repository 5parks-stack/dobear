import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Goal-kind asks for Today's For today card: one rule per kind, the daily cap, dismissal and season scope.
final class GoalAsksTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }
    /// Day 1 = Monday 2026-11-02.
    func d(_ day: Int, _ hour: Double = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: 1 + day))!.addingTimeInterval(hour * 3600)
    }
    func goal(_ kind: GoalKind, _ title: String = "G", created: Int = 1, season: UUID? = nil) -> Goal {
        var g = Goal(seasonId: season, title: title, now: d(created))
        g.kind = kind
        return g
    }
    func asks(_ goals: [Goal], milestones: [Milestone] = [], log: [GoalLogEntry] = [], now: Date,
              season: UUID? = nil, dismissed: Set<String> = [], cap: Int = GoalAsks.dailyCap) -> [GoalAsk] {
        GoalAsks.today(goals: goals, milestones: milestones, tasks: [], blocks: [], sessions: [], log: log,
                       seasonID: season, now: now, calendar: cal, dismissed: dismissed, cap: cap)
    }

    func testStandardGoalsNeverAsk() {
        XCTAssertTrue(asks([goal(.standard, created: -30)], now: d(10, 12)).isEmpty)
    }

    func testOutcomeAsksForResultAfterExams() {
        var g = goal(.outcome, "Maths")
        g.resultDue = d(12)
        let exam = Milestone(goalId: g.id, title: "Paper 1", dueDate: d(5, 9), isPinned: true)
        XCTAssertTrue(asks([g], milestones: [exam], now: d(10, 12)).isEmpty, "Before the result date")
        let due = asks([g], milestones: [exam], now: d(12, 12))
        XCTAssertEqual(due.map(\.kind), [.result])
        XCTAssertEqual(due.first?.action, "Log result")
        g.result = GoalResult(text: "82%", percent: 82, hit: true, date: d(12))
        XCTAssertTrue(asks([g], milestones: [exam], now: d(13, 12)).isEmpty, "Logged results stop asking")
    }

    func testOutcomeFlagsExamWithinTwoDays() {
        let g = goal(.outcome, "Maths")
        let exam = Milestone(goalId: g.id, title: "Paper 1", dueDate: d(10, 9), isPinned: true)
        XCTAssertTrue(asks([g], milestones: [exam], now: d(7, 12)).isEmpty)
        XCTAssertEqual(asks([g], milestones: [exam], now: d(8, 12)).first?.title, "Paper 1 in 2 days")
        XCTAssertEqual(asks([g], milestones: [exam], now: d(9, 12)).first?.title, "Paper 1 tomorrow")
        XCTAssertEqual(asks([g], milestones: [exam], now: d(10, 7)).first?.title, "Paper 1 today")
    }

    func testKeepUpAsksAfterAWeekWithoutCheckIn() {
        let g = goal(.keepUp, "Sleep", created: 1)
        XCTAssertTrue(asks([g], now: d(5, 12)).isEmpty, "New goals get a week")
        XCTAssertEqual(asks([g], now: d(8, 12)).map(\.kind), [.checkIn])
        let check = GoalLogEntry(goalId: g.id, kind: .checkIn, date: d(6), value: 7)
        XCTAssertTrue(asks([g], log: [check], now: d(10, 12)).isEmpty)
        XCTAssertEqual(asks([g], log: [check], now: d(13, 12)).first?.detail, "Last check-in 7 days ago.")
    }

    func testStretchAsksPastMidweekWhenShort() {
        var g = goal(.stretch, "Speak up")
        g.targetValue = 2
        let one = GoalLogEntry(goalId: g.id, kind: .attempt, date: d(8, 10))
        XCTAssertTrue(asks([g], log: [one], now: d(9, 12)).isEmpty, "Tuesday is before midweek")
        XCTAssertEqual(asks([g], log: [one], now: d(11, 13)).first?.detail, "1 of 2 this week.")
        let two = GoalLogEntry(goalId: g.id, kind: .attempt, date: d(10, 10))
        XCTAssertTrue(asks([g], log: [one, two], now: d(11, 13)).isEmpty)
    }

    func testProjectAsksWhenStalled() {
        let g = goal(.project, "App", created: 1)
        XCTAssertEqual(asks([g], now: d(30, 12)).map(\.kind), [.stalled])
        var paused = g
        paused.pausedAt = d(20)
        XCTAssertTrue(asks([paused], now: d(30, 12)).isEmpty)
    }

    func testCapOrderDismissalAndSeason() {
        let s = UUID()
        let keep = goal(.keepUp, "Sleep", created: 1, season: s)
        let project = goal(.project, "App", created: 1, season: s)
        var outcome = goal(.outcome, "Maths", season: s)
        outcome.resultDue = d(12)
        let exam = Milestone(goalId: outcome.id, title: "Paper 1", dueDate: d(5, 9), isPinned: true)
        let all = asks([project, keep, outcome], milestones: [exam], now: d(30, 12), cap: 5)
        XCTAssertEqual(all.map(\.kind), [.result, .checkIn, .stalled])
        let capped = asks([project, keep, outcome], milestones: [exam], now: d(30, 12))
        XCTAssertEqual(capped.count, 2)
        let dismissed = asks([project, keep, outcome], milestones: [exam], now: d(30, 12), dismissed: [all[0].id])
        XCTAssertEqual(dismissed.map(\.kind), [.checkIn, .stalled])
        XCTAssertTrue(asks([keep], now: d(30, 12), season: UUID()).isEmpty, "Other seasons' goals stay quiet")
        // A dismissal lasts one day: the id changes tomorrow.
        XCTAssertNotEqual(asks([keep], now: d(30, 12)).first?.id, asks([keep], now: d(31, 12)).first?.id)
    }
}
