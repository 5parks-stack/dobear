import DoBearCore
import XCTest

@testable import DoBearPlanner

/// Weekly hours after setup, and the weekly review's workload answers.
final class WeekRulesTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; c.firstWeekday = 2; return c }
    /// Monday 12 January 2026.
    private var monday: Date { cal.date(from: DateComponents(year: 2026, month: 1, day: 12))! }
    private var week: DateInterval { DateInterval(start: monday, end: day(7)) }
    private func day(_ n: Int, _ hour: Int = 0) -> Date { cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: n, to: monday)!)! }
    private lazy var season = Season(title: "S", start: day(-14), end: day(60))

    private func goal(_ title: String, hours: Double? = nil, _ r: WeekRhythm? = nil, priority: GoalPriority = .must) -> Goal {
        var g = Goal(seasonId: season.id, title: title)
        g.weeklyHours = hours; g.weekRhythm = r; g.priority = priority
        return g
    }
    private func block(_ g: Goal?, _ start: Date, _ minutes: Int, task: TaskItem? = nil) -> Block {
        Block(title: g?.title ?? "Work", taskId: task?.id, goalId: g?.id, start: start, end: start.addingTimeInterval(Double(minutes) * 60))
    }
    private func service(_ goals: [Goal], tasks: [TaskItem] = [], blocks: [Block] = [], events: [ExternalEvent] = [], milestones: [Milestone] = []) -> PlannerService {
        var prefs = PlannerPreferences()
        prefs.hours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
        let now = day(-1, 12), cal = cal
        return PlannerService(preferences: prefs, calendar: cal, now: now) { range in
            var input = PlanningInput(interval: range, now: now, calendar: cal, preferences: prefs, tasks: tasks, goals: goals, blocks: blocks, events: events)
            input.milestones = milestones
            return input
        }
    }
    private func plan(_ s: PlannerService, light: Int? = nil) -> [Block] {
        s.week(week, seasons: [season], lighterThan: light).ops.compactMap(\.after)
    }
    private func minutes(_ b: [Block]) -> Int { b.reduce(0) { $0 + $1.minutes } }

    // MARK: Weekly hours

    func testGoalWithoutTasksGetsItsHoursAgain() {
        let g = goal("Learn Spanish", hours: 5)
        let added = plan(service([g]))
        XCTAssertEqual(minutes(added), 300)
        XCTAssertTrue(added.allSatisfy { $0.goalId == g.id && $0.taskId == nil })
        XCTAssertGreaterThan(Set(added.map { cal.startOfDay(for: $0.start) }).count, 2, "spread over the week")
    }

    func testOnlyTheMissingHoursAreAddedAndPressingAgainAddsNothing() {
        let g = goal("Learn Spanish", hours: 5)
        let booked = [block(g, day(0, 9), 120), block(g, day(1, 9), 60)]
        let added = plan(service([g], blocks: booked))
        XCTAssertEqual(minutes(added), 120)
        XCTAssertTrue(plan(service([g], blocks: booked + added)).isEmpty)
    }

    func testItsTasksCountTowardsTheHours() {
        let g = goal("Learn Spanish", hours: 5)
        let t = TaskItem(title: "Unit 4", goalId: g.id, estimateMinutes: 120)
        let added = plan(service([g], tasks: [t]))
        XCTAssertEqual(minutes(added), 300)
        XCTAssertEqual(minutes(added.filter { $0.taskId == t.id }), 120)
        // A block that only knows its task still counts for the task's goal.
        var linkless = block(nil, day(0, 9), 120, task: t); linkless.goalId = nil
        XCTAssertEqual(minutes(plan(service([g], tasks: [t], blocks: [linkless]))), 180)
    }

    func testSessionsKeepTheirLengthAndDays() {
        let g = goal("Gym", WeekRhythm(sessions: 3, minutes: 45, days: [2, 4, 6]))
        let added = plan(service([g]))
        XCTAssertEqual(added.map(\.minutes), [45, 45, 45])
        XCTAssertEqual(Set(added.map { cal.component(.weekday, from: $0.start) }), [2, 4, 6])
        let rest = plan(service([g], blocks: [block(g, day(0, 9), 45)]))
        XCTAssertEqual(Set(rest.map { cal.component(.weekday, from: $0.start) }), [4, 6])
    }

    func testGoalsThatTakeNoWorkAreLeftAlone() {
        var paused = goal("Paused", hours: 5); paused.pausedAt = day(-3)
        var done = goal("Done", hours: 5); done.completedAt = day(-3)
        var gone = goal("Old", hours: 5); gone.archived = true
        var keep = goal("Sleep", hours: 5); keep.kind = .keepUp
        var other = goal("Next season", hours: 5); other.startDate = day(20)
        XCTAssertTrue(plan(service([paused, done, gone, keep, other, goal("No hours")])).isEmpty)
    }

    func testPartWeekAtTheEndOfTheSeason() {
        season.end = day(2)
        let added = plan(service([goal("Learn Spanish", hours: 7)]))
        XCTAssertEqual(minutes(added), 180, accuracy: 5)
        XCTAssertTrue(added.allSatisfy { $0.end <= day(3) })
    }

    func testAFullWeekKeepsAFifthFreeAndCoreGoalsComeFirst() {
        let core = goal("Core", hours: 20), extra = goal("Extra", hours: 30, priority: .worth)
        let added = plan(service([extra, core]))
        let work = Int(FreeTime.intervals(input: service([]).input(week)).reduce(0) { $0 + $1.duration } / 60)
        XCTAssertLessThanOrEqual(minutes(added), work * 8 / 10)
        XCTAssertGreaterThanOrEqual(minutes(added.filter { $0.goalId == core.id }), 20 * 60 - 25)
        for (i, a) in added.enumerated() { for b in added[(i + 1)...] { XCTAssertFalse(a.start < b.end && a.end > b.start) } }
    }

    func testAnEmptyCoachPlanIsStillToppedUp() {
        let g = goal("Learn Spanish", hours: 5)
        let t = TaskItem(title: "Not chosen by the Coach", goalId: nil, estimateMinutes: 60)
        let set = service([g], tasks: [t]).week(week, seasons: [season], base: ChangeSet(source: .ai, title: "x", ops: []))
        XCTAssertEqual(set.source, .ai)
        XCTAssertEqual(minutes(set.ops.compactMap(\.after)), 300)
        XCTAssertFalse(set.ops.contains { $0.after?.taskId == t.id })
    }

    // MARK: Too much work

    func testLightenCutsAFifthAndKeepsWhatMatters() {
        let core = goal("Core"), extra = goal("Extra", priority: .worth)
        let due = TaskItem(title: "Due", goalId: extra.id, estimateMinutes: 120, dueDate: day(4))
        var top = TaskItem(title: "Top", goalId: extra.id, estimateMinutes: 60); top.topThingDay = day(1)
        var pinned = block(extra, day(2, 9), 60); pinned.isPinned = true
        let blocks = [block(core, day(0, 9), 120), block(extra, day(0, 13), 120, task: due), block(extra, day(1, 9), 60, task: top), pinned,
                      block(extra, day(3, 9), 120), block(core, day(4, 9), 120)]
        let set = service([core, extra], tasks: [due, top], blocks: blocks).lighten(week, after: 600)
        XCTAssertEqual(set.ops.map(\.kind), [.remove])
        XCTAssertEqual(set.ops.first?.before?.id, blocks[4].id, "the Secondary session goes first")
        XCTAssertTrue(service([core, extra], tasks: [due, top], blocks: Array(blocks.prefix(4))).lighten(week, after: 600).isEmpty)
        // However little is asked for, fixed work and a Core goal's first block stay.
        let all = service([core, extra], tasks: [due, top], blocks: blocks).lighten(week, after: 1)
        XCTAssertEqual(Set(all.ops.compactMap { $0.before?.id }), [blocks[4].id, blocks[5].id])
    }

    func testPlanningAfterTooMuchWorkStaysLighter() {
        let g = goal("Core", hours: 10), extra = goal("Extra", hours: 5, priority: .worth)
        let added = plan(service([g, extra]), light: 600)
        XCTAssertLessThanOrEqual(minutes(added), 480)
        XCTAssertGreaterThan(minutes(added.filter { $0.goalId == g.id }), 0)
    }

    func testCutsAreSharedAndNoGoalIsEmptiedFirst() {
        let a = goal("A", priority: .worth), b = goal("B", priority: .worth)
        let blocks = (0..<4).map { block(a, day($0, 9), 60) } + (0..<4).map { block(b, day($0, 11), 60) }
        let set = service([a, b], blocks: blocks).lighten(week, after: 300)
        let gone = set.ops.compactMap { $0.before?.goalId }
        XCTAssertEqual(gone.filter { $0 == a.id }.count, 2)
        XCTAssertEqual(gone.filter { $0 == b.id }.count, 2)
    }

    func testExamWorkIsNeverCut() {
        var exam = goal("Exam"); exam.kind = .outcome
        var paper = Milestone(goalId: exam.id, title: "Paper 1", order: 0, now: day(-10)); paper.isPinned = true; paper.dueDate = day(10, 9)
        let blocks = [block(exam, day(0, 9), 120), block(exam, day(1, 9), 120), block(exam, day(2, 9), 120)]
        XCTAssertTrue(service([exam], blocks: blocks, milestones: [paper]).lighten(week, after: 1).isEmpty)
    }

    // MARK: Low energy and pausing

    func testEveningOffAvoidsEventsAndIsNotAskedAbout() throws {
        let dinner = ExternalEvent(id: "e", calendarId: "c", calendarTitle: "Home", title: "Dinner", start: day(3, 19), end: day(3, 21), isAllDay: false, isPrivate: false)
        let set = try XCTUnwrap(service([], events: [dinner]).eveningOff(week))
        let hold = try XCTUnwrap(set.ops.first?.after)
        XCTAssertEqual(hold.kind, .hold)
        XCTAssertEqual(cal.component(.hour, from: hold.start), 18)
        XCTAssertFalse(cal.isDate(hold.start, inSameDayAs: day(3)))
        XCTAssertFalse(HoldRules.reminderDue(hold, now: hold.start.addingTimeInterval(-60)))
        XCTAssertTrue(EveningOff.isBooked([hold], in: week))
        let full = (0..<7).map { ExternalEvent(id: "\($0)", calendarId: "c", calendarTitle: "Home", title: "Busy", start: day($0, 18), end: day($0, 22), isAllDay: false, isPrivate: false) }
        XCTAssertNil(service([], events: full).eveningOff(week))
    }

    func testPausingClearsOnlyThatGoalsFlexibleBlocks() {
        let a = goal("A"), b = goal("B")
        var pinned = block(a, day(1, 9), 60); pinned.isPinned = true
        let mine = block(a, day(0, 9), 60)
        let set = service([a, b], blocks: [mine, pinned, block(b, day(2, 9), 60)]).clear(goal: a, from: week)
        XCTAssertEqual(set.ops.compactMap { $0.before?.id }, [mine.id])
    }

    // MARK: Mealtimes

    /// Planned around when on, ignored when off, and never in the way of something chosen by hand.
    func testMealtimesAreAvoidedNotBooked() throws {
        var p = PlannerPreferences()
        p.hours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
        XCTAssertFalse(p.avoidsMeals)
        p.avoidsMeals = true
        XCTAssertEqual(p.meals, Defaults.meals)
        let now = day(0, 9), cal = cal
        let lunch = DateInterval(start: day(0, 13), duration: 2700)
        func free(_ p: PlannerPreferences) -> [DateInterval] {
            FreeTime.intervals(input: PlanningInput(interval: DateInterval(start: day(0), end: day(1)), now: now, calendar: cal, preferences: p))
        }
        XCTAssertFalse(free(p).contains { $0.start < lunch.end && $0.end > lunch.start })
        let g = goal("Learn Spanish", hours: 20)
        let on = PlannerService(preferences: p, calendar: cal, now: day(-1)) { PlanningInput(interval: $0, now: self.day(-1), calendar: cal, preferences: p, goals: [g]) }
        for b in on.week(week, seasons: [season]).ops.compactMap(\.after) {
            let noon = cal.startOfDay(for: b.start).addingTimeInterval(12.5 * 3600)
            XCTAssertFalse(b.start < noon.addingTimeInterval(2700) && b.end > noon)
        }
        // "10 more minutes" into lunch is the owner's call.
        let block = Block(title: "Draft", start: day(0, 11), end: lunch.start)
        let service = PlannerService(preferences: p, calendar: cal, now: lunch.start) { PlanningInput(interval: $0, now: lunch.start, calendar: cal, preferences: p, blocks: [block]) }
        XCTAssertNotNil(service.keepGoing(block, minutes: 10).changeSet)
        var off = p
        off.avoidsMeals = false
        XCTAssertEqual(off.meals, p.meals, "the times are kept")
        XCTAssertTrue(free(off).contains { $0.start <= lunch.start && $0.end >= lunch.end })
        XCTAssertTrue(off.protectedMeals(in: week, calendar: cal).isEmpty)
    }

    func testOlderGoalsStillOpen() throws {
        var g = goal("A", hours: 3)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(g)) as! [String: Any]
        json["weekRhythm"] = nil
        let old = try JSONDecoder().decode(Goal.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.weekRhythm)
        XCTAssertEqual(old.weeklyMinutes, 180)
        g.weekRhythm = WeekRhythm(sessions: 3, minutes: 45, days: [2], time: "Later")
        XCTAssertEqual(try JSONDecoder().decode(Goal.self, from: JSONEncoder().encode(g)).weekRhythm, g.weekRhythm)
        XCTAssertEqual(g.weeklyMinutes, 135)
    }
}
