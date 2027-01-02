import DoBearCore
import XCTest

@testable import DoBearPlanner

/// The weekly review's "Plan next week": missed work comes back, and a goal's sessions sit on different days.
final class NextWeekTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; c.firstWeekday = 2; return c }
    /// Monday 18 January 2027.
    private var monday: Date { cal.date(from: DateComponents(year: 2027, month: 1, day: 18))! }
    private var week: DateInterval { DateInterval(start: monday, end: at(7, 0)) }
    private func at(_ day: Int, _ hour: Double) -> Date { cal.date(byAdding: .day, value: day, to: monday)!.addingTimeInterval(hour * 3600) }
    private lazy var season = Season(title: "S", start: at(-14, 0), end: at(70, 0))

    private func goal(_ title: String, hours: Double? = nil, sessions: Int = 0) -> Goal {
        var g = Goal(seasonId: season.id, title: title, now: at(-14, 0))
        g.weeklyHours = hours
        if sessions > 0 { g.weekRhythm = WeekRhythm(sessions: sessions, minutes: 60) }
        return g
    }
    private func task(_ title: String, _ g: Goal?, _ minutes: Int, due: Date? = nil) -> TaskItem {
        TaskItem(title: title, goalId: g?.id, estimateMinutes: minutes, dueDate: due, now: at(-14, 0))
    }
    private func booking(_ t: TaskItem, _ start: Date, _ minutes: Int? = nil) -> Block {
        Block(title: t.title, taskId: t.id, goalId: t.goalId, start: start, end: start.addingTimeInterval(Double(minutes ?? t.estimateMinutes) * 60))
    }
    private func plan(_ goals: [Goal], _ tasks: [TaskItem], _ blocks: [Block], habits: [Habit] = [], sessions: [FocusSession] = [], style: WorkStyle = .mix) -> ChangeSet {
        var p = PlannerPreferences()
        p.workDays = [2, 3, 4, 5, 6]; p.hours = WorkHours(startMinute: 540, endMinute: 1080); p.bufferMinutes = 10; p.workStyle = style
        let now = at(-1, 18), cal = cal, season = season
        return PlannerService(preferences: p, calendar: cal, now: now) { range in
            var i = PlanningInput(interval: range, now: now, calendar: cal, preferences: p, tasks: tasks, goals: goals, blocks: blocks, events: [], sessions: sessions)
            i.seasons = [season]; i.habits = habits
            return i
        }.week(week, seasons: [season])
    }
    private func days(_ set: ChangeSet, _ ids: [UUID]) -> [Date] {
        set.ops.compactMap(\.after).filter { $0.taskId.map(ids.contains) ?? false }.map { cal.startOfDay(for: $0.start) }
    }

    func testSlippedWorkGetsANewTimeNextWeek() throws {
        for style in [WorkStyle.mix, .finishFirst] {
            let g = goal("Customers", hours: 8), slipped = task("Write the referral email", g, 45), loose = task("Renew the permit", nil, 15), other = task("Set up the shop", g, 90)
            let old = booking(slipped, at(-3, 14.5)), oldLoose = booking(loose, at(-4, 10))
            let set = plan([g], [slipped, loose, other], [old, oldLoose], style: style)
            for (t, b) in [(slipped, old), (loose, oldLoose)] {
                let ops = set.ops.filter { $0.before?.taskId == t.id || $0.after?.taskId == t.id }
                XCTAssertEqual(ops.count, 1, "moved once, never booked twice")
                let op = try XCTUnwrap(ops.first)
                XCTAssertEqual(op.kind, .move)
                XCTAssertEqual(op.before?.id, b.id)
                XCTAssertEqual(op.after?.id, b.id)
                XCTAssertEqual(op.after?.minutes, t.estimateMinutes)
                XCTAssertTrue(op.reason.hasPrefix("Missed "), op.reason)
                XCTAssertTrue(op.after.map { week.contains($0.start) && $0.end <= week.end } ?? false)
            }
            XCTAssertEqual(days(set, [other.id]).count, 1)
        }
    }

    func testATaskMissedTwiceIsBookedOnce() {
        for first in [-4, -12] {
            let g = goal("Customers", hours: 8), t = task("Quotes", g, 60)
            let old = booking(t, at(first, 9)), last = booking(t, at(-3, 9))
            let ops = plan([g], [t], [old, last]).ops.filter { $0.before != nil || $0.after?.taskId == t.id }
            XCTAssertEqual(ops.filter { $0.kind == .move }.map { $0.before?.id }, [last.id])
            XCTAssertEqual(ops.filter { $0.kind == .remove }.map { $0.before?.id }, [old.id])
            XCTAssertEqual(ops.count, 2)
        }
    }

    func testWorkThatDidNotSlipIsLeftAlone() {
        let g = goal("Customers", hours: 8)
        var done = task("Done", g, 60); done.completedAt = at(-3, 12)
        let again = task("Booked again", g, 60), ticked = task("Ticked", g, 60), old = task("Weeks ago", g, 60)
        var tickedBlock = booking(ticked, at(-3, 9)); tickedBlock.completedAt = at(-3, 10)
        let blocks = [booking(done, at(-3, 11)), booking(again, at(-4, 9)), booking(again, at(1, 9)), tickedBlock, booking(old, at(-20, 9))]
        let set = plan([g], [done, again, ticked, old], blocks)
        XCTAssertTrue(days(set, [done.id, again.id, ticked.id, old.id]).isEmpty)
        XCTAssertTrue(set.ops.allSatisfy { $0.before == nil })
    }

    func testOnlyTheTimeLeftOnSlippedWorkIsBooked() throws {
        let g = goal("Customers", hours: 8), t = task("Quotes", g, 60), b = booking(t, at(-3, 9))
        var s = FocusSession(title: t.title, blockId: b.id, taskId: t.id, goalId: g.id, start: b.start, plannedMinutes: 60, now: b.start)
        s.end = b.start.addingTimeInterval(40 * 60)
        let op = try XCTUnwrap(plan([g], [t], [b], sessions: [s]).ops.first { $0.after?.taskId == t.id })
        XCTAssertEqual(op.after?.minutes, 20)
    }

    func testSlippedWorkFillsTheWeeksHoursOnce() {
        let g = goal("Customers", hours: 3), t = task("Quotes", g, 60)
        let set = plan([g], [t], [booking(t, at(-3, 9))])
        XCTAssertEqual(set.ops.compactMap(\.after).filter { $0.goalId == g.id }.reduce(0) { $0 + $1.minutes }, 180)
    }

    func testSessionsOfAWeeklyTargetAreOnDifferentDays() {
        for style in [WorkStyle.mix, .finishFirst] {
            let gym = goal("Get stronger", sessions: 3), work = goal("Customers", hours: 8)
            let lifts = ["A", "B", "C"].map { task("Strength session " + $0, gym, 60) }
            let calls = (0..<5).map { task("Call \($0)", work, 90) }
            let booked = days(plan([work, gym], calls + lifts, [], style: style), lifts.map(\.id))
            XCTAssertEqual(booked.count, 3)
            XCTAssertEqual(Set(booked).count, 3, "\(style)")
        }
    }

    func testTonightsHabitIsNotNextWeeksWork() {
        let habit = Habit(title: "Read ten pages")
        var tonight = task("Read ten pages", nil, 15, due: at(-1, 0)); tonight.habitId = habit.id
        let set = plan([], [tonight], [], habits: [habit])
        XCTAssertTrue(set.ops.isEmpty)
        XCTAssertTrue((set.notPlaced ?? []).isEmpty, "a habit for today can't be missing from next week")
    }
}

extension NextWeekTests {
    func testLastTwoMinutesOfMissedWork() {
        let t = task("Quotes", nil, 60), b = booking(t, at(-3, 9))
        var s = FocusSession(title: t.title, blockId: b.id, taskId: t.id, start: b.start, plannedMinutes: 60, now: b.start)
        s.end = b.start.addingTimeInterval(58 * 60)
        XCTAssertEqual(plan([], [t], [b], sessions: [s]).ops.compactMap(\.after).map(\.minutes), [2])
    }
}

extension NextWeekTests {
    func testRepeatedMissesHaveStableReviewOrder() {
        let tasks = (0..<6).map { task("Job \($0)", nil, 30) }
        let blocks = tasks.enumerated().flatMap { i, t in
            [booking(t, at(-4, Double(9 + i))), booking(t, at(-3, Double(9 + i)))]
        }
        func order() -> [UUID] { plan([], tasks, blocks).ops.compactMap { $0.before?.id } }
        let first = order()
        XCTAssertEqual(Array(first.suffix(tasks.count)), blocks.filter { $0.start < at(-3, 0) }.map(\.id))
        XCTAssertEqual(first.count, blocks.count)
        XCTAssertTrue((0..<8).allSatisfy { _ in order() == first })
    }
}
