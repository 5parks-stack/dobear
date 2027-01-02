import XCTest
import DoBearCore
@testable import DoBearPlanner

final class BearClockTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }
    private var now: Date { at(20, 12) }

    /// A time in January 2027 (no clock change).
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }
    private func session(_ start: Date, minutes: Double, paused: Double = 0) -> FocusSession {
        var s = FocusSession(title: "x", start: start, plannedMinutes: 25)
        s.end = start.addingTimeInterval(minutes * 60)
        s.pausedSeconds = paused * 60
        return s
    }
    private func clock(_ sessions: [FocusSession]) -> BearClock { BearClock(sessions: sessions, through: now, calendar: cal) }
    private func hours(_ list: [Int: Int]) -> [Int] { (0..<24).map { list[$0] ?? 0 } }

    func testStages() {
        func days(_ n: Int) -> BearClock { clock((0..<n).map { session(at($0 + 1, 9), minutes: 25) }) }
        XCTAssertEqual(clock([]).stage, .soon(daysLeft: 3))
        XCTAssertEqual(days(2).stage, .soon(daysLeft: 1))
        XCTAssertEqual(days(3).stage, .first)
        XCTAssertEqual(days(9).stage, .first)
        XCTAssertEqual(days(10).stage, .typed(.day, start: 8))
        XCTAssertEqual(days(9).petals[9], 1)
        XCTAssertEqual(clock([]).petals, Array(repeating: 0, count: 24))
    }

    func testTypeArrivesWithTheTenFocusDaysMark() {
        for n in [9, 10] {
            var data = AppData()
            data.sessions = (0..<n).map { session(at($0 + 1, 9), minutes: 25) }
            let earned = Achievements.earned(data, through: now, calendar: cal).contains { $0.id == .focus }
            var typed = false
            if case .typed = clock(data.sessions).stage { typed = true }
            XCTAssertEqual(earned, typed)
            XCTAssertEqual(typed, n == 10)
        }
    }

    func testOnlyLiveFinishedFocusCounts() {
        var credited = session(at(1, 20), minutes: 300); credited.credited = true
        var deleted = session(at(2, 20), minutes: 300); deleted.deletedAt = now
        var running = session(at(3, 20), minutes: 300); running.end = nil
        let future = session(at(25, 20), minutes: 300)
        let real = session(at(4, 9), minutes: 30)
        let result = clock([credited, deleted, running, future, real, real])
        XCTAssertEqual(result.focusDays, 1)
        XCTAssertEqual(result.petals.enumerated().filter { $0.element > 0 }.map(\.offset), [9])
    }

    func testPausesComeOutEvenlyAndHoursSplit() {
        // 9:30 to 10:30 with half of it paused: a quarter of an hour in each.
        let seconds = BearClock.secondsByHour([session(at(4, 9, 30), minutes: 60, paused: 30)], through: now, calendar: cal)
        XCTAssertEqual(seconds[9], 900)
        XCTAssertEqual(seconds[10], 900)
        // Past midnight.
        let late = BearClock.secondsByHour([session(at(4, 23, 30), minutes: 60)], through: now, calendar: cal)
        XCTAssertEqual([late[23], late[0]], [1800, 1800])
    }

    func testStretchWrapsPastMidnight() {
        XCTAssertEqual(BearClock.stretchStart(hours([22: 50, 23: 60, 0: 60, 1: 50, 10: 40])), 22)
        XCTAssertEqual(BearClock.kind(start: 22), .night)
        // Late focus that the old six-to-eleven window never saw.
        XCTAssertEqual(BearClock.stretchStart(hours([1: 60, 2: 60, 3: 60, 4: 60, 9: 100])), 1)
        XCTAssertNil(BearClock.stretchStart(hours([:])))
    }

    func testTiesAreSettledTheSameWayEveryTime() {
        // One hour sits in four stretches. The two that keep it in the middle win, then the later one.
        XCTAssertEqual(BearClock.stretchStart(hours([9: 60])), 8)
        // Two equal blocks: the later in the day.
        XCTAssertEqual(BearClock.stretchStart(hours([8: 60, 9: 60, 18: 60, 19: 60])), 17)
        XCTAssertEqual(BearClock.stretchStart(Array(repeating: 60, count: 24)), 23)
        // The order of the sessions doesn't matter.
        let list = (0..<12).map { session(at($0 + 1, $0 % 2 == 0 ? 8 : 20, 10), minutes: 47.3) }
        XCTAssertEqual(clock(list), clock(list.reversed()))
    }

    func testEveryStartHasAType() {
        let kinds = (0..<24).map(BearClock.kind(start:))
        XCTAssertEqual(kinds.enumerated().filter { $0.element == .dawn }.map(\.offset), Array(3...7))
        XCTAssertEqual(kinds.enumerated().filter { $0.element == .day }.map(\.offset), Array(8...14))
        XCTAssertEqual(kinds.enumerated().filter { $0.element == .dusk }.map(\.offset), Array(15...18))
        XCTAssertEqual(kinds.enumerated().filter { $0.element == .night }.map(\.offset), [0, 1, 2] + Array(19...23))
    }

    func testClockChangeNight() {
        // 31 October 2027 has two 1 AMs in London.
        let start = cal.date(from: DateComponents(year: 2027, month: 10, day: 31, hour: 0))!
        let seconds = BearClock.secondsByHour([session(start, minutes: 240)], through: start.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(seconds.reduce(0, +), 240 * 60)
        XCTAssertEqual(seconds[1], 7200)
    }
}

final class SeasonClimbTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }
    private var start: Date { cal.date(from: DateComponents(year: 2026, month: 9, day: 7))! }
    private func day(_ n: Int, hour: Int = 12) -> Date { cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: n, to: start)!)! }
    private func season(weeks: Int = 12) -> Season {
        Season(title: "S", start: start, end: cal.date(byAdding: .day, value: weeks * 7, to: start)!)
    }
    private func milestone(_ goal: Goal, done: Int? = nil, weight: Double? = nil, order: Int = 0, due: Int? = nil) -> Milestone {
        var m = Milestone(goalId: goal.id, title: "m", dueDate: due.map { day($0) }, order: order)
        m.weight = weight
        if let done { m.isDone = true; m.completedAt = day(done) }
        return m
    }

    func testBaseCamp() throws {
        let s = season(), g = Goal(seasonId: s.id, title: "A")
        let climb = try XCTUnwrap(SeasonClimb(season: s, goals: [g], milestones: [milestone(g, due: 1), milestone(g)], now: day(3), calendar: cal))
        XCTAssertTrue(climb.isBaseCamp)
        XCTAssertEqual(climb.height, 0)
        XCTAssertEqual(climb.weeks, 1)
        XCTAssertEqual(climb.quietWeeks, [])
    }

    func testNoClimbWithoutMilestones() {
        let s = season(), g = Goal(seasonId: s.id, title: "A")
        XCTAssertNil(SeasonClimb(season: s, goals: [g], milestones: [], now: day(3), calendar: cal))
        XCTAssertNil(SeasonClimb(season: s, goals: [], milestones: [], now: day(3), calendar: cal))
    }

    func testPrivateArchivedDeletedSupportAndOtherSeasonsAreLeftOut() throws {
        let s = season(), kept = Goal(seasonId: s.id, title: "Kept")
        var deleted = Goal(seasonId: s.id, title: "Deleted"); deleted.deletedAt = day(1)
        let out = [Goal(seasonId: s.id, title: "Private", isPrivate: true), Goal(seasonId: s.id, title: "Support", isSupportArea: true),
                   Goal(seasonId: s.id, title: "Archived", archived: true), Goal(seasonId: UUID(), title: "Other season"), deleted]
        var gone = milestone(kept, done: 2); gone.deletedAt = day(3)
        let milestones = out.map { milestone($0, done: 2) } + [milestone(kept, done: 4), milestone(kept), gone]
        let climb = try XCTUnwrap(SeasonClimb(season: s, goals: out + [kept], milestones: milestones, now: day(10), calendar: cal))
        XCTAssertEqual(climb.goals.map(\.title), ["Kept"])
        XCTAssertEqual(climb.flags.count, 1)
        XCTAssertEqual(climb.height, 0.5, accuracy: 1e-9)
        XCTAssertNil(SeasonClimb(season: s, goals: out, milestones: milestones, now: day(10), calendar: cal))
    }

    func testGoalsCountTheSameAndSplittingGainsNothing() throws {
        let s = season(), a = Goal(seasonId: s.id, title: "A"), b = Goal(seasonId: s.id, title: "B")
        let whole = try XCTUnwrap(SeasonClimb(season: s, goals: [a, b], milestones: [milestone(a, done: 5), milestone(b)], now: day(20), calendar: cal))
        let split = try XCTUnwrap(SeasonClimb(season: s, goals: [a, b], milestones: (0..<8).map { milestone(a, done: 5 + $0, order: $0) } + [milestone(b)],
                                              now: day(20), calendar: cal))
        XCTAssertEqual(whole.height, 0.5, accuracy: 1e-9)
        XCTAssertEqual(split.height, 0.5, accuracy: 1e-9)
        XCTAssertEqual(split.flags.count, 8)
    }

    func testWeights() throws {
        let s = season(), g = Goal(seasonId: s.id, title: "A")
        func height(_ list: [Milestone]) throws -> Double {
            try XCTUnwrap(SeasonClimb(season: s, goals: [g], milestones: list, now: day(20), calendar: cal)).height
        }
        // 20 is set, the other two share the remaining 80.
        XCTAssertEqual(try height([milestone(g, done: 1, weight: 20), milestone(g, done: 2), milestone(g)]), 0.6, accuracy: 1e-9)
        // Weights that don't add up to 100 still reach the top.
        XCTAssertEqual(try height([milestone(g, done: 1, weight: 10), milestone(g, done: 2, weight: 30)]), 1)
        XCTAssertEqual(try height([milestone(g, done: 1, weight: 90), milestone(g, weight: 90)]), 0.5, accuracy: 1e-9)
        // All zero: count them.
        XCTAssertEqual(try height([milestone(g, done: 1, weight: 0), milestone(g, weight: 0)]), 0.5, accuracy: 1e-9)
    }

    func testTheTrailNeverFalls() throws {
        let s = season(), goals = (0..<4).map { Goal(seasonId: s.id, title: "\($0)", colorIndex: $0) }
        let milestones = goals.enumerated().flatMap { i, g in (0..<5).map { milestone(g, done: ($0 * 17 + i * 23) % 80, weight: $0 == 1 ? 40 : nil, order: $0) } }
        let climb = try XCTUnwrap(SeasonClimb(season: s, goals: goals, milestones: milestones.reversed(), now: day(90), calendar: cal))
        XCTAssertEqual(climb.flags.count, 20)
        XCTAssertEqual(climb.height, 1)
        XCTAssertTrue(climb.isAtTop && climb.isFinished)
        XCTAssertEqual(climb.time, 1)
        XCTAssertTrue(zip(climb.flags, climb.flags.dropFirst()).allSatisfy { $0.height <= $1.height && $0.time <= $1.time })
        XCTAssertEqual(climb, SeasonClimb(season: s, goals: goals, milestones: milestones, now: day(90), calendar: cal))
    }

    func testManyFlagsOnOneDay() throws {
        let s = season(), g = Goal(seasonId: s.id, title: "A")
        let climb = try XCTUnwrap(SeasonClimb(season: s, goals: [g], milestones: (0..<6).map { milestone(g, done: 9, order: $0) } + [milestone(g, order: 9)],
                                              now: day(9, hour: 20), calendar: cal))
        XCTAssertEqual(climb.flags.count, 6)
        XCTAssertEqual(Set(climb.flags.map(\.time)).count, 1)
        XCTAssertEqual(climb.flags[0].time, climb.time)
        XCTAssertEqual(climb.height, 6.0 / 7, accuracy: 1e-9)
    }

    func testLongSeasonKeepsLateFlagsAndQuietWeeks() throws {
        let s = season(weeks: 30), g = Goal(seasonId: s.id, title: "A")
        let climb = try XCTUnwrap(SeasonClimb(season: s, goals: [g], milestones: [milestone(g, done: 3), milestone(g, done: 200)], now: day(300), calendar: cal))
        XCTAssertEqual(climb.weeks, 30)
        XCTAssertEqual(climb.flags.count, 2)
        XCTAssertEqual(climb.flags[1].time, 200.5 / 210, accuracy: 1e-9)
        XCTAssertEqual(climb.quietWeeks.count, 28)
    }

    func testOnlyFullPastWeeksAreQuiet() throws {
        let s = season(), g = Goal(seasonId: s.id, title: "A")
        // Day 17 is in week three: week one had a flag, week two didn't, and week three isn't over.
        let climb = try XCTUnwrap(SeasonClimb(season: s, goals: [g], milestones: [milestone(g, done: 2), milestone(g)], now: day(17), calendar: cal))
        XCTAssertEqual(climb.weeks, 3)
        XCTAssertEqual(climb.quietWeeks, [10.5 / 84])
    }

    func testDatesOutsideTheSeason() throws {
        let s = season(), g = Goal(seasonId: s.id, title: "A")
        // Finished before the season began: planted at the start. Finished after it ended: not part of this climb.
        let climb = try XCTUnwrap(SeasonClimb(season: s, goals: [g], milestones: [milestone(g, done: -4), milestone(g, done: 90)], now: day(100), calendar: cal))
        XCTAssertEqual(climb.flags.map(\.time), [0.5 / 84])
        XCTAssertEqual(climb.height, 0.5, accuracy: 1e-9)
        // A season that hasn't started, and one with no length.
        XCTAssertEqual(SeasonClimb(season: s, goals: [g], milestones: [milestone(g)], now: day(-5), calendar: cal)?.time, 0)
        let empty = Season(title: "S", start: start, end: start)
        var h = g; h.seasonId = empty.id
        let point = try XCTUnwrap(SeasonClimb(season: empty, goals: [h], milestones: [milestone(h, done: 0)], now: day(1), calendar: cal))
        XCTAssertTrue(point.time.isFinite && point.weeks == 1)
    }
}
