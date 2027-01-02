import DoBearCore
@testable import DoBearPlanner
import XCTest

/// Owner bugs: "A 2-hour task must stay 2 hours" and "the same habit scheduled 3× on one day".
final class BlockLengthHabitTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { monday.addingTimeInterval(Double(day * 1440 + hour * 60 + minute) * 60) }
    func day(_ d: Int) -> Date { at(d, 0) }

    func input(now: Date, tasks: [TaskItem] = [], blocks: [Block] = [], habits: [Habit] = [], days: Int = 7) -> PlanningInput {
        let p = PlannerPreferences(hours: WorkHours(startMinute: 8 * 60, endMinute: 20 * 60), bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
        var i = PlanningInput(interval: DateInterval(start: monday, duration: Double(days) * 86400), now: now, calendar: cal, preferences: p,
                              tasks: tasks, blocks: blocks)
        i.preferences.workDays = Set(1...7)
        i.habits = habits
        return i
    }
    func busy(_ d: Int, _ from: Int, _ to: Int) -> Block { Block(title: "Busy", start: at(d, from), end: at(d, to)) }

    // MARK: Bug 1: never squeezed

    /// Reproduces the owner store: planWeek split 120-minute units into 40 + 80 and 25 + 95 across small gaps.
    func testPlanWeekNeverSplitsTwoHourTaskAcrossSmallGaps() {
        let task = TaskItem(title: "Introductory Astronomy – Unit 5", estimateMinutes: 120)
        // Monday: 60-minute gaps at 8, 10 and 14, then a 4-hour gap from 16.
        let blocks = [busy(0, 9, 10), busy(0, 11, 14), busy(0, 15, 16)]
        let ops = Planner.planWeek(input: input(now: at(0, 7), tasks: [task], blocks: blocks, days: 1)).changeSet.ops
        let placed = ops.compactMap(\.after).filter { $0.taskId == task.id }
        XCTAssertEqual(placed.map(\.minutes), [120])
        XCTAssertEqual(placed.first?.start, at(0, 16), "the later gap that holds the whole block")
    }

    func testPlanWeekLeavesTaskUnplacedRatherThanSqueezed() {
        let task = TaskItem(title: "Garden", estimateMinutes: 120)
        let blocks = [busy(0, 9, 10), busy(0, 11, 20)]
        let r = Planner.planWeek(input: input(now: at(0, 7), tasks: [task], blocks: blocks, days: 1))
        XCTAssertTrue(r.changeSet.ops.isEmpty)
        XCTAssertEqual(r.infeasible, [task.id])
    }

    func testReplanKeepsExactLength() {
        let task = TaskItem(title: "Astronomy Units 1–2", estimateMinutes: 120)
        let missed = Block(title: task.title, taskId: task.id, start: at(0, 9), end: at(0, 11))
        var day = input(now: at(0, 12), tasks: [task], blocks: [missed, busy(0, 13, 14)], days: 1)
        day.interval = DateInterval(start: monday, duration: 86400)
        let after = Planner.replanDay(input: day).changeSet.ops.compactMap(\.after)
        XCTAssertEqual(after.map(\.minutes), [120])
        XCTAssertEqual(after.first?.start, at(0, 14))
    }

    // MARK: Bug 2: habits

    func habitTasks(_ habit: Habit, count: Int, due: Date) -> [TaskItem] {
        (0..<count).map { slot in
            var t = TaskItem(id: HabitTasks.taskId(habit: habit.id, day: monday, slot: slot, calendar: cal), title: habit.title,
                             estimateMinutes: 15, dueDate: due)
            t.habitId = habit.id
            return t
        }
    }

    /// Owner store: Workout 5× a week (reminder 21:00) had its backing tasks packed into one day.
    func testTimesPerWeekHabitSpreadAcrossDistinctDaysAtReminderTime() {
        let habit = Habit(title: "Workout", schedule: .timesPerWeek, timesPerWeek: 3, reminderMinute: 17 * 60 + 30)
        let tasks = habitTasks(habit, count: 3, due: day(6))
        let added = Planner.planWeek(input: input(now: at(0, 7), tasks: tasks, habits: [habit])).changeSet.ops.compactMap(\.after)
        XCTAssertEqual(added.count, 3)
        XCTAssertEqual(Set(added.map { cal.startOfDay(for: $0.start) }).count, 3, "one per day")
        XCTAssertTrue(added.allSatisfy { cal.component(.hour, from: $0.start) == 17 && cal.component(.minute, from: $0.start) == 30 })
        XCTAssertTrue(added.allSatisfy { $0.minutes == 15 })
    }

    /// Coordinator evidence: Workout is 5× a week. Five over Mon–Fri gives one each day; three over a week are spaced out.
    func testTimesPerWeekSpacing() {
        let five = Habit(title: "Workout", schedule: .timesPerWeek, timesPerWeek: 5)
        var i = input(now: at(0, 7), tasks: habitTasks(five, count: 5, due: day(6)), habits: [five])
        i.preferences.workDays = [2, 3, 4, 5, 6]
        let days = Planner.planWeek(input: i).changeSet.ops.compactMap(\.after).map { cal.component(.weekday, from: $0.start) }.sorted()
        XCTAssertEqual(days, [2, 3, 4, 5, 6])
        let three = Habit(title: "Run", schedule: .timesPerWeek, timesPerWeek: 3)
        let spaced = Planner.planWeek(input: input(now: at(0, 7), tasks: habitTasks(three, count: 3, due: day(6)), habits: [three]))
            .changeSet.ops.compactMap(\.after).map { cal.dateComponents([.day], from: monday, to: $0.start).day! }.sorted()
        XCTAssertEqual(spaced, [0, 2, 4])
    }

    func testHabitWithExistingBlockTodayGoesToAnotherDay() {
        let habit = Habit(title: "Workout", schedule: .timesPerWeek, timesPerWeek: 2)
        let tasks = habitTasks(habit, count: 2, due: day(6))
        let existing = Block(title: "Workout", taskId: tasks[0].id, start: at(0, 12), end: at(0, 12, 15))
        let added = Planner.planWeek(input: input(now: at(0, 7), tasks: tasks, blocks: [existing], habits: [habit])).changeSet.ops.compactMap(\.after)
        XCTAssertEqual(added.count, 1)
        XCTAssertFalse(cal.isDate(added[0].start, inSameDayAs: at(0, 0)))
    }

    /// A daily habit's missed tasks from earlier days are not piled onto today (3× on one day).
    func testDailyHabitStaleTasksNotPiledOntoToday() {
        let habit = Habit(title: "Stretch", schedule: .daily)
        let tasks = (0...2).map { d -> TaskItem in
            var t = TaskItem(id: HabitTasks.taskId(habit: habit.id, day: day(d), slot: 0, calendar: cal), title: "Stretch",
                             estimateMinutes: 15, dueDate: day(d))
            t.habitId = habit.id
            return t
        }
        let added = Planner.planWeek(input: input(now: at(2, 7), tasks: tasks, habits: [habit])).changeSet.ops.compactMap(\.after)
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(added.first?.taskId, tasks[2].id)
        XCTAssertTrue(cal.isDate(added[0].start, inSameDayAs: at(2, 0)))
    }

    func testDuplicateHabitBlocksOnOneDayAreCleanedUp() {
        let habit = Habit(title: "Workout", schedule: .timesPerWeek, timesPerWeek: 3)
        let tasks = habitTasks(habit, count: 3, due: day(6))
        let blocks = [
            Block(title: "Workout", taskId: tasks[0].id, start: at(1, 9), end: at(1, 9, 15)),
            Block(title: "Workout", taskId: tasks[1].id, start: at(1, 12), end: at(1, 12, 15)),
            Block(title: "Workout", taskId: tasks[2].id, start: at(1, 18), end: at(1, 18, 15)),
        ]
        let ops = Planner.planWeek(input: input(now: at(0, 7), tasks: tasks, blocks: blocks, habits: [habit])).changeSet.ops
        XCTAssertEqual(Set(ops.filter { $0.kind == .remove }.compactMap(\.before?.id)), [blocks[1].id, blocks[2].id])
        // The planner output (kept + added) has at most one Workout per day.
        let final = [blocks[0]] + ops.filter { $0.kind == .add }.compactMap(\.after)
        let perDay = Dictionary(grouping: final, by: { cal.startOfDay(for: $0.start) })
        XCTAssertTrue(perDay.values.allSatisfy { $0.count == 1 })
        XCTAssertEqual(final.count, 3)
    }

    func testReplanNeverMovesHabitOntoDayThatHasIt() {
        let habit = Habit(title: "Workout", schedule: .timesPerWeek, timesPerWeek: 2)
        let tasks = habitTasks(habit, count: 2, due: day(6))
        let missed = Block(title: "Workout", taskId: tasks[0].id, start: at(0, 9), end: at(0, 9, 15))
        let later = Block(title: "Workout", taskId: tasks[1].id, start: at(0, 18), end: at(0, 18, 15))
        var day0 = input(now: at(0, 12), tasks: tasks, blocks: [missed, later], habits: [habit])
        day0.interval = DateInterval(start: monday, duration: 86400)
        let after = Planner.replanDay(input: day0).changeSet.ops.compactMap(\.after)
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(cal.isDate(after[0].start, inSameDayAs: at(1, 0)), "Monday already has a Workout")
    }
}
