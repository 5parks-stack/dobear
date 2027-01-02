import DoBearCore
@testable import DoBearPlanner
import XCTest

final class HabitTasksTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    // Wednesday 2026-11-25 10:00 UTC
    lazy var wed = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10))!

    func testDailyCreatesOneTaskIdempotently() {
        let h = Habit(title: "Run", schedule: .daily)
        let first = HabitTasks.plan(habits: [h], tasks: [], today: wed, calendar: cal)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].habitId, h.id)
        XCTAssertEqual(first[0].dueDate, cal.startOfDay(for: wed))
        XCTAssertEqual(HabitTasks.plan(habits: [h], tasks: [], today: wed, calendar: cal).map(\.id), first.map(\.id), "deterministic")
        XCTAssertTrue(HabitTasks.plan(habits: [h], tasks: first, today: wed, calendar: cal).isEmpty, "no duplicates")
        var deleted = first[0]; deleted.deletedAt = wed
        XCTAssertTrue(HabitTasks.plan(habits: [h], tasks: [deleted], today: wed, calendar: cal).isEmpty, "deleted stays deleted")
        let thu = cal.date(byAdding: .day, value: 1, to: wed)!
        XCTAssertEqual(HabitTasks.plan(habits: [h], tasks: first, today: thu, calendar: cal).count, 1, "next day gets its own")
    }

    func testRestDaysWeekdaysAndMetDaysAreSkipped() {
        var rest = Habit(title: "Read")
        rest.skips = [cal.startOfDay(for: wed)]
        let weekdays = Habit(title: "Gym", schedule: .weekdays, weekdays: [2, 6]) // Mon, Fri
        var met = Habit(title: "Floss")
        met.completions[cal.startOfDay(for: wed)] = 1
        XCTAssertTrue(HabitTasks.plan(habits: [rest, weekdays, met], tasks: [], today: wed, calendar: cal).isEmpty)
        let fri = cal.date(byAdding: .day, value: 2, to: wed)!
        XCTAssertEqual(HabitTasks.plan(habits: [weekdays], tasks: [], today: fri, calendar: cal).count, 1)
    }

    func testTimesPerWeekFillsInboxUpToN() {
        let h = Habit(title: "Swim", schedule: .timesPerWeek, timesPerWeek: 3)
        let a = HabitTasks.plan(habits: [h], tasks: [], today: wed, calendar: cal)
        XCTAssertEqual(a.count, 3)
        XCTAssertEqual(Set(a.map(\.id)).count, 3)
        XCTAssertTrue(HabitTasks.plan(habits: [h], tasks: a, today: wed, calendar: cal).isEmpty)
        XCTAssertTrue(HabitTasks.plan(habits: [h], tasks: a, today: cal.date(byAdding: .day, value: 2, to: wed)!, calendar: cal).isEmpty, "same week")
        let nextWeek = cal.date(byAdding: .day, value: 7, to: wed)!
        XCTAssertEqual(HabitTasks.plan(habits: [h], tasks: a, today: nextWeek, calendar: cal).count, 3)
    }

    func testCompletedTaskCreditsItsDay() {
        let h = Habit(title: "Run")
        var t = HabitTasks.plan(habits: [h], tasks: [], today: wed, calendar: cal)[0]
        XCTAssertTrue(HabitTasks.credits(habit: h, tasks: [t], calendar: cal).isEmpty)
        t.completedAt = cal.date(byAdding: .hour, value: 30, to: wed) // finished the next day
        XCTAssertEqual(HabitTasks.credits(habit: h, tasks: [t], calendar: cal), [cal.startOfDay(for: wed): 1])
    }

    func testArchivedHabitsGenerateNothing() {
        let h = Habit(title: "Old", archived: true)
        XCTAssertTrue(HabitTasks.plan(habits: [h], tasks: [], today: wed, calendar: cal).isEmpty)
    }

    func testChangeSetHygieneDropsNoOps() {
        let b = Block(title: "A", start: wed, end: wed.addingTimeInterval(1800))
        var moved = b; moved.start += 900; moved.end += 900
        let noop = ChangeSet(source: .ai, title: "Plan", ops: [ChangeOp(kind: .move, before: b, after: b, reason: "")])
        XCTAssertNil(ChangeSetHygiene.effective(noop))
        let real = ChangeSet(source: .ai, title: "Plan", ops: [ChangeOp(kind: .move, before: b, after: b, reason: ""),
                                                                ChangeOp(kind: .move, before: b, after: moved, reason: "")])
        XCTAssertEqual(ChangeSetHygiene.effective(real)?.ops.count, 1)
        XCTAssertNil(ChangeSetHygiene.effective(ChangeSet(source: .rule, title: "", ops: [])))
    }
}

final class HabitInboxTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    lazy var wed = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10))!

    /// A 5×/week habit with five weekly instances; one scheduled today, one tomorrow, two unscheduled.
    func testHabitAppearsAtMostOncePerDay() {
        var h = Habit(title: "Workout", schedule: .timesPerWeek); h.timesPerWeek = 5
        let tasks = HabitTasks.plan(habits: [h], tasks: [], today: wed, calendar: cal)
        XCTAssertEqual(tasks.count, 5)
        XCTAssertEqual(Set(tasks.map(\.id)).count, 5, "each instance has its own id")
        let plain = TaskItem(title: "Email")
        let day = cal.dateInterval(of: .day, for: wed)!
        let tomorrow = wed.addingTimeInterval(86_400)
        let blocks = [Block(title: "Workout", taskId: tasks[1].id, start: wed, end: wed.addingTimeInterval(3600)),
                      Block(title: "Workout", taskId: tasks[2].id, start: tomorrow, end: tomorrow.addingTimeInterval(3600))]
        let unscheduled = [tasks[3], tasks[4], plain]
        // Scheduled today: the schedule shows it, the inbox doesn't.
        XCTAssertEqual(HabitTasks.inbox(unscheduled, allTasks: tasks + [plain], blocks: blocks, day: day).map(\.id), [plain.id])
        // Not scheduled today: one instance.
        let inbox = HabitTasks.inbox(unscheduled, allTasks: tasks + [plain], blocks: Array(blocks.dropFirst()), day: day)
        XCTAssertEqual(inbox.filter { $0.habitId == h.id }.count, 1)
        XCTAssertTrue(inbox.contains { $0.id == plain.id })
    }
}

extension HabitTasksTests {
    func testWeeklyTicksAndTasksAcrossNewYearAndWeekStarts() throws {
        let endOfYear = cal.date(from: DateComponents(year: 2026, month: 12, day: 31))!
        for first in [1, 2, 7] {
            cal.firstWeekday = first
            let week = try XCTUnwrap(cal.dateInterval(of: .weekOfYear, for: endOfYear))
            let last = cal.date(byAdding: .day, value: -1, to: week.end)!
            var habit = Habit(title: "चलना 🎧", schedule: .timesPerWeek, timesPerWeek: 3, now: endOfYear)
            let tasks = HabitTasks.plan(habits: [habit], tasks: [], today: endOfYear, calendar: cal)
            XCTAssertEqual(tasks.count, 3)
            XCTAssertTrue(tasks.allSatisfy { $0.dueDate == last })
            habit.completions[week.start] = 1
            habit.completions[last] = 1
            habit.skips.insert(cal.date(byAdding: .day, value: 1, to: week.start)!)
            let summary = HabitStats.streak(habit, auto: [:], today: week.end, calendar: cal)
            XCTAssertEqual(summary.current, 1)
            XCTAssertEqual(summary.thisWeek, 0)
            habit.title = "Read"
            habit.timesPerWeek = 2
            let fresh = HabitTasks.plan(habits: [habit], tasks: tasks, today: week.end, calendar: cal)
            XCTAssertEqual(fresh.count, 2)
            XCTAssertTrue(fresh.allSatisfy { $0.title == habit.title && $0.dueDate! >= week.end })
            XCTAssertTrue(Set(fresh.map(\.id)).isDisjoint(with: tasks.map(\.id)))
        }
    }
}

extension HabitTasksTests {
    func testDailyAndWeeklyStreaksAcrossAMissingMidnight() throws {
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Havana"))
        cal.firstWeekday = 1
        let days = (7...10).map { day in
            cal.startOfDay(for: cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: 12))!)
        }
        var h = Habit(title: "Read", now: days[0])
        for d in days { h.completions[d] = 1 }
        let today = days[3]
        let daily = HabitStats.streak(h, auto: [:], today: today, calendar: cal)
        XCTAssertEqual(daily.current, 4)
        XCTAssertEqual(daily.thisWeek, 3)
        let grid = HabitStats.grid(h, auto: [:], weeks: 1, today: today, calendar: cal)
        XCTAssertEqual(grid.filter { $0.state == .done }.map(\.date), Array(days.suffix(3)))
        h.schedule = .timesPerWeek
        h.timesPerWeek = 3
        XCTAssertEqual(HabitStats.streak(h, auto: [:], today: today, calendar: cal).current, 1)
    }
}
