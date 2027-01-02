import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Long work follows the work style while everything else fits, and nothing offers new time to an exam that has been.
final class LongWorkTests: XCTestCase {
    let cal: Calendar = { var c = AppCalendar.current; c.firstWeekday = 2; return c }()
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(bySettingHour: hour, minute: minute, second: 0, of: cal.date(byAdding: .day, value: day, to: monday)!)!
    }
    func plan(_ tasks: [TaskItem], _ style: WorkStyle, blocks: [Block] = [], now: Date? = nil, picked: Bool = false, leaveEvents: Bool = false) -> PlanResult {
        var p = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020),
                                   bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
        p.workStyle = style
        p.leavePastEventsAlone = leaveEvents
        let input = PlanningInput(interval: DateInterval(start: monday, end: at(7, 0)), now: now ?? at(0, 7), calendar: cal,
                                  preferences: p, tasks: tasks, blocks: blocks)
        return picked ? Planner.planPicked(input: input) : Planner.planWeek(input: input)
    }
    func booked(_ r: PlanResult, _ t: TaskItem) -> [Block] {
        r.changeSet.ops.compactMap(\.after).filter { $0.taskId == t.id }.sorted { $0.start < $1.start }
    }
    func days(_ blocks: [Block]) -> Set<Date> { Set(blocks.map { cal.startOfDay(for: $0.start) }) }

    func testMixedSplitsSixHoursOverTwoDaysBeforeItIsDue() {
        let essay = TaskItem(title: "Write the essay", estimateMinutes: 360, dueDate: at(3, 0))
        for picked in [false, true] {
            let r = plan([essay], .mix, picked: picked), parts = booked(r, essay)
            XCTAssertEqual(parts.map(\.minutes), [180, 180])
            XCTAssertEqual(days(parts).count, 2)
            XCTAssertTrue(parts.allSatisfy { $0.end <= at(4, 0) })
            XCTAssertTrue(r.changeSet.ops.allSatisfy { $0.partOf == essay.id && $0.resizeAllowed == true })
            XCTAssertNil(r.changeSet.splitQuestions)
        }
    }

    func testFinishOneThingFirstBooksItInOneGo() {
        let essay = TaskItem(title: "Write the essay", estimateMinutes: 360, dueDate: at(3, 0))
        XCTAssertEqual(booked(plan([essay], .finishFirst), essay).map(\.minutes), [360])
    }

    func testOneGoGivesWayWhenItWouldLeaveOtherWorkOut() {
        // Two days of 8 h: 6 h in one go leaves 2 h, too short for either 3 h job in time; 3 h a day leaves 5 h on both.
        let essay = TaskItem(title: "Write the essay", estimateMinutes: 360, dueDate: at(1, 0), now: at(-3, 9))
        let slides = TaskItem(title: "Slides", estimateMinutes: 300, dueDate: at(1, 0), now: at(-2, 9))
        let report = TaskItem(title: "Report", estimateMinutes: 300, dueDate: at(1, 0), now: at(-1, 9))
        let r = plan([essay, slides, report], .finishFirst)
        XCTAssertTrue(r.infeasible.isEmpty)
        XCTAssertEqual(booked(r, essay).map(\.minutes), [180, 180])
    }

    func testSplittingGivesWayWhenThereIsOnlyOneDay() {
        let essay = TaskItem(title: "Write the essay", estimateMinutes: 360, dueDate: at(0, 0))
        XCTAssertEqual(booked(plan([essay], .mix), essay).map(\.minutes), [360], "due today: one go is the only way")
    }

    func testWhatThePersonSetWins() {
        var whole = TaskItem(title: "Long run-through", estimateMinutes: 360, dueDate: at(3, 0)); whole.keepWhole = true
        XCTAssertEqual(booked(plan([whole], .mix), whole).map(\.minutes), [360])
        var answered = TaskItem(title: "Film the video", estimateMinutes: 360, dueDate: at(3, 0)); answered.splitChoice = .whole
        XCTAssertEqual(booked(plan([answered], .mix), answered).map(\.minutes), [360])
        let four = TaskItem(title: "Read the book", estimateMinutes: 240, dueDate: at(3, 0))
        XCTAssertEqual(booked(plan([four], .mix), four).map(\.minutes), [240], "4 h is still one sitting")
    }

    func testVeryLongWorkTakesMoreDaysAndAddsUp() {
        let thesis = TaskItem(title: "Edit the thesis", estimateMinutes: 610)
        let parts = booked(plan([thesis], .mix), thesis)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.minutes }, 610)
        XCTAssertEqual(days(parts).count, 3)
        XCTAssertTrue(parts.allSatisfy { $0.minutes <= Defaults.longTaskMinutes })
    }

    // MARK: Things that have already happened

    func testAnExamThatHasBeenIsNotOfferedNewTime() {
        let now = at(1, 12)
        func happened(_ title: String, due: Date? = nil) -> Bool {
            TaskRules.hasHappened(TaskItem(title: title, estimateMinutes: 30, dueDate: due ?? at(-3, 14)), now: now, calendar: cal, leavePastEventsAlone: true)
        }
        for title in ["Statistics – Final exam", "Sit Econ exam", "Take the maths exam", "Dentist appointment", "Exam: Economics",
                      "Physics exam (room 4)", "Interview", "Final exam 2"] { XCTAssertTrue(happened(title), title) }
        for title in ["Economics essay", "Revise for the final exam", "Book dentist appointment", "Second full mock exam", "Exam revision",
                      "Prepare for interview", "Pack and confirm exam details", "Confirm exam date and booking", "Notes from the interview",
                      "Mark the exam", "Resit exam"] { XCTAssertFalse(happened(title), title) }
        XCTAssertFalse(happened("Final exam", due: at(1, 0)), "today without a time may still be ahead")
        XCTAssertFalse(happened("Final exam", due: at(1, 11, 45)), "still on")
        XCTAssertFalse(happened("Final exam", due: at(3, 9)))
    }

    func testPlansLeaveThePastExamAndKeepTheLateEssay() {
        let exam = TaskItem(title: "Statistics – Final exam", estimateMinutes: 30, dueDate: at(-2, 14))
        let essay = TaskItem(title: "Statistics essay", estimateMinutes: 60, dueDate: at(-2, 14))
        for picked in [false, true] {
            let r = plan([exam, essay], .mix, picked: picked, leaveEvents: true)
            XCTAssertTrue(booked(r, exam).isEmpty); XCTAssertFalse(r.infeasible.contains(exam.id))
            XCTAssertEqual(booked(r, essay).count, 1)
        }
        // Booked and not ticked off: Replan leaves it where it was, and the review offers no new time.
        let sat = Block(title: exam.title, taskId: exam.id, start: at(-2, 14), end: at(-2, 14, 30))
        var input = PlanningInput(interval: DateInterval(start: at(0, 0), end: at(1, 0)), now: at(0, 10), calendar: cal, tasks: [exam], blocks: [sat])
        input.preferences.leavePastEventsAlone = true
        XCTAssertTrue(Planner.replanDay(input: input).changeSet.isEmpty)
        let row = MissedWork.items(input: input, since: at(-7, 0)).first
        XCTAssertNotNil(row); XCTAssertNil(row?.suggested); XCTAssertNil(row?.tomorrow)
    }
}

extension LongWorkTests {
    func testOnlyDatedEventsAreSkippedWhenEnabled() {
        let t = TaskItem(title: "Final exam", estimateMinutes: 30, dueDate: at(-1, 14))
        XCTAssertEqual(booked(plan([t], .mix, picked: true), t).count, 1)
        var input = PlanningInput(interval: DateInterval(start: monday, end: at(7, 0)), now: at(0, 9), calendar: cal)
        XCTAssertNotEqual(input.hardStop(for: t), .distantPast)
        input.preferences.leavePastEventsAlone = true
        XCTAssertEqual(input.hardStop(for: t), .distantPast)
        for title in ["Train to London", "Dentist", "Doctor", "GP"] {
            XCTAssertFalse(TaskRules.hasHappened(TaskItem(title: title, dueDate: at(-1, 14)), now: at(0, 9), leavePastEventsAlone: true))
        }
        let undated = TaskItem(title: "Final exam")
        input.tasks = [undated]
        input.blocks = [Block(title: undated.title, taskId: undated.id, start: at(-1, 14), end: at(-1, 15))]
        XCTAssertTrue(Planner.replanDay(input: input).changeSet.ops.contains { $0.after?.taskId == undated.id })
    }
}
