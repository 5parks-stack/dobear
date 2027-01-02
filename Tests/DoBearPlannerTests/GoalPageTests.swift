import DoBearCore
@testable import DoBearPlanner
import XCTest

/// Goal page data: burn-up, display titles, shared due day, countdowns and "Coming up".
final class GoalPageTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func day(_ d: Int, _ hour: Double = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 24))!.addingTimeInterval(Double(d) * 86400 + hour * 3600) }
    lazy var season = Season(title: "Season 1", start: day(0), end: day(21))

    func testEmptyDataGivesFlatLineAndNoCrash() {
        let goal = Goal(seasonId: season.id, title: "Empty")
        let b = GoalPage.burnUp(goal: goal, season: season, milestones: [], tasks: [], blocks: [], sessions: [], today: day(4, 10), calendar: cal)
        XCTAssertEqual(b.actual.count, 6)  // days 0–4 plus a point for today's partial day
        XCTAssertTrue(b.actual.allSatisfy { $0.hours == 0 })
        XCTAssertTrue(b.pace.isEmpty)
        XCTAssertEqual(b.target, 0)
        XCTAssertEqual(b.deadline, season.end)
        XCTAssertEqual(b.paceHours(on: day(10)), 0)
    }

    func testBurnUpAccumulatesSessionsAndBlocksAndPacesToPinnedExam() {
        let goal = Goal(seasonId: season.id, title: "Introductory Astronomy")
        let units = Milestone(goalId: goal.id, title: "Units 1–2", dueDate: day(13), order: 0)
        let exam = Milestone(goalId: goal.id, title: "Final exam · Wed 9 Dec", dueDate: day(15), isPinned: true, order: 1)
        let tasks = (0..<5).map { TaskItem(title: "Introductory Astronomy – Unit \($0)", goalId: goal.id, milestoneId: units.id, estimateMinutes: 120) }
        let block = Block(title: "Revise", goalId: goal.id, start: day(1, 9), end: day(1, 11), completedAt: day(1, 11))
        var s = FocusSession(title: "Read", goalId: goal.id, start: day(2, 14), plannedMinutes: 90)
        s.end = day(2, 15.5)
        let other = Block(title: "Other goal", goalId: UUID(), start: day(1, 12), end: day(1, 14), completedAt: day(1, 14))
        let b = GoalPage.burnUp(goal: goal, season: season, milestones: [units, exam], tasks: tasks, blocks: [block, other],
                                sessions: [s], today: day(3, 12), calendar: cal)
        XCTAssertEqual(b.target, 10, accuracy: 0.001)
        XCTAssertEqual(b.deadline, day(15))
        XCTAssertEqual(b.markers, [day(15)])
        XCTAssertEqual(b.actual.map(\.hours), [0, 0, 2, 3.5, 3.5])
        XCTAssertEqual(b.doneHours, 3.5, accuracy: 0.001)
        XCTAssertEqual(b.pace.last?.hours, 10)
        XCTAssertEqual(b.paceHours(on: day(7, 12)), 5, accuracy: 0.001)
        // Monotonic.
        XCTAssertEqual(b.actual.map(\.hours), b.actual.map(\.hours).sorted())
    }

    func testTargetHoursPrefersExplicitThenEstimatesThenWeekly() {
        var g = Goal(title: "G")
        XCTAssertEqual(GoalPage.targetHours(goal: g, milestones: [], tasks: [], weeks: 3), 0)
        g.weeklyHours = 4
        XCTAssertEqual(GoalPage.targetHours(goal: g, milestones: [], tasks: [], weeks: 3), 12)
        let t = TaskItem(title: "x", goalId: g.id, estimateMinutes: 90)
        XCTAssertEqual(GoalPage.targetHours(goal: g, milestones: [], tasks: [t], weeks: 3), 1.5)
        g.targetHours = 40
        XCTAssertEqual(GoalPage.targetHours(goal: g, milestones: [], tasks: [t], weeks: 3), 40)
    }

    func testTaskTitleStripsGoalPrefixOnly() {
        XCTAssertEqual(GoalPage.taskTitle("Introductory Astronomy – Units 1–2 · Intro", goalTitle: "Introductory Astronomy"), "Units 1–2 · Intro")
        XCTAssertEqual(GoalPage.taskTitle("Introductory Astronomy: Revise", goalTitle: "Introductory Astronomy"), "Revise")
        XCTAssertEqual(GoalPage.taskTitle("Introductory Astronomy", goalTitle: "Introductory Astronomy"), "Introductory Astronomy")
        XCTAssertEqual(GoalPage.taskTitle("Internationalise the app", goalTitle: "International"), "Internationalise the app")
        XCTAssertEqual(GoalPage.taskTitle("Timed past paper", goalTitle: "Introductory Astronomy"), "Timed past paper")
    }

    func testMilestoneTitleDropsTrailingDate() {
        let g = UUID()
        XCTAssertEqual(GoalPage.milestoneTitle(Milestone(goalId: g, title: "Final exam · Wed 9 Dec", dueDate: day(15))), "Final exam")
        XCTAssertEqual(GoalPage.milestoneTitle(Milestone(goalId: g, title: "Final exam · Wed 9 Dec")), "Final exam · Wed 9 Dec")
        XCTAssertEqual(GoalPage.milestoneTitle(Milestone(goalId: g, title: "Units 1–2 · Intro & moon phases", dueDate: day(13))), "Units 1–2 · Intro & moon phases")
        XCTAssertEqual(GoalPage.milestoneTitle(Milestone(goalId: g, title: "Unit 7 · Planting plans", dueDate: day(13))), "Unit 7 · Planting plans")
    }

    func testCommonDueDay() {
        let g = UUID()
        let same = (0..<3).map { Milestone(goalId: g, title: "\($0)", dueDate: day(13, 8.5), order: $0) }
        let exam = Milestone(goalId: g, title: "Exam", dueDate: day(15), isPinned: true)
        XCTAssertEqual(GoalPage.commonDueDay(same + [exam], calendar: cal), day(13))
        let mixed = [Milestone(goalId: g, title: "a", dueDate: day(1)), Milestone(goalId: g, title: "b", dueDate: day(2))]
        XCTAssertNil(GoalPage.commonDueDay(mixed, calendar: cal))
        XCTAssertNil(GoalPage.commonDueDay([], calendar: cal))
    }

    func testCountdown() {
        XCTAssertEqual(GoalPage.countdown(to: day(4, 8), from: day(4, 20), calendar: cal), "Today")
        XCTAssertEqual(GoalPage.countdown(to: day(5, 8), from: day(4, 23), calendar: cal), "Tomorrow")
        XCTAssertEqual(GoalPage.countdown(to: day(15), from: day(4), calendar: cal), "in 11 days")
        XCTAssertEqual(GoalPage.countdown(to: day(1), from: day(4), calendar: cal), "3 days ago")
        XCTAssertEqual(GoalPage.daysUntil(day(1), from: day(4), calendar: cal), 0)
    }

    func testComingUpPutsExamsFirstAndSkipsDoneAndPast() {
        let a = Goal(title: "A"), b = Goal(title: "B")
        var done = Goal(title: "Done"); done.completedAt = day(0)
        let ms = [
            Milestone(goalId: a.id, title: "Unit", dueDate: day(5)),
            Milestone(goalId: a.id, title: "Exam A", dueDate: day(15), isPinned: true),
            Milestone(goalId: b.id, title: "Exam B", dueDate: day(16), isPinned: true),
            Milestone(goalId: b.id, title: "Past", dueDate: day(1)),
            Milestone(goalId: b.id, title: "Ticked", dueDate: day(6), isDone: true),
            Milestone(goalId: done.id, title: "Hidden", dueDate: day(7), isPinned: true),
            Milestone(goalId: b.id, title: "Undated"),
        ]
        let list = GoalPage.comingUp(goals: [a, b, done], milestones: ms, now: day(4), limit: 4, calendar: cal)
        XCTAssertEqual(list.map(\.title), ["Exam A", "Exam B", "Unit"])
        XCTAssertEqual(GoalPage.comingUp(goals: [a, b], milestones: ms, now: day(4), limit: 1, calendar: cal).map(\.title), ["Exam A"])
    }

    func testDailyHoursSevenDays() {
        let g = Goal(title: "G")
        var s = FocusSession(title: "x", goalId: g.id, start: day(3, 9), plannedMinutes: 60); s.end = day(3, 10)
        let hours = GoalPage.dailyHours(goal: g.id, blocks: [], sessions: [s], today: day(4, 12), calendar: cal)
        XCTAssertEqual(hours.count, 7)
        XCTAssertEqual(hours[5], 1, accuracy: 0.001)
        XCTAssertEqual(hours.reduce(0, +), 1, accuracy: 0.001)
    }

    func testNextMilestoneSkipsPinnedUntilLast() {
        let g = UUID()
        let exam = Milestone(goalId: g, title: "Exam", isPinned: true, order: 0)
        let unit = Milestone(goalId: g, title: "Unit", order: 1)
        XCTAssertEqual(GoalPage.nextMilestone([exam, unit])?.title, "Unit")
        var doneUnit = unit; doneUnit.isDone = true
        XCTAssertEqual(GoalPage.nextMilestone([exam, doneUnit])?.title, "Exam")
    }
}
