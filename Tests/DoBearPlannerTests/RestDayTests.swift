import XCTest
import DoBearCore
@testable import DoBearPlanner

final class RestDayTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    // Monday 2026-11-23.
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(byAdding: .minute, value: day * 1440 + hour * 60 + minute, to: monday)!
    }
    func input(_ blocks: [Block], tasks: [TaskItem] = [], events: [ExternalEvent] = [], sessions: [FocusSession] = []) -> PlanningInput {
        PlanningInput(interval: DateInterval(start: monday, duration: 8 * 86400), now: at(0, 6), calendar: cal,
                      preferences: PlannerPreferences(bufferMinutes: 0, freezeHorizonMinutes: 0),
                      tasks: tasks, blocks: blocks, events: events, sessions: sessions)
    }

    func testMovesMovableKeepsFixedNoOverlaps() {
        let t1 = TaskItem(title: "Write"), t2 = TaskItem(title: "Edit"), habitTask = { var t = TaskItem(title: "Run"); t.habitId = UUID(); return t }()
        let a = Block(title: "Write", taskId: t1.id, start: at(0, 9), end: at(0, 11))
        let b = Block(title: "Edit", taskId: t2.id, start: at(0, 13), end: at(0, 14))
        let pinned = Block(title: "Pinned", start: at(0, 15), end: at(0, 16), isPinned: true)
        let protected = Block(title: "Lunch", kind: .protected, start: at(0, 12), end: at(0, 13))
        let habit = Block(title: "Run", taskId: habitTask.id, start: at(0, 16), end: at(0, 17))
        // Tuesday is almost full: only 16:00–18:00 is open.
        let busy = ExternalEvent(id: "e", calendarId: "c", calendarTitle: "Work", title: "Offsite", start: at(1, 9), end: at(1, 16), isAllDay: false, isPrivate: false)
        let existing = Block(title: "Existing", start: at(2, 9), end: at(2, 10))
        let all = [a, b, pinned, protected, habit, existing]
        let result = RestDay.propose(day: monday, input: input(all, tasks: [t1, t2, habitTask], events: [busy]))
        let cs = result.changeSet
        XCTAssertEqual(cs.restDay, monday)
        XCTAssertEqual(Set(cs.ops.compactMap { $0.before?.id }), [a.id, b.id], "fixed items untouched")
        XCTAssertTrue(cs.ops.allSatisfy { $0.kind == .move })
        let placed = cs.ops.compactMap(\.after)
        for p in placed {
            XCTAssertGreaterThanOrEqual(p.start, at(1, 0), "off the rest day")
            XCTAssertGreaterThanOrEqual(cal.component(.hour, from: p.start), 9)
            XCTAssertLessThanOrEqual(p.end, cal.date(bySettingHour: 18, minute: 0, second: 0, of: p.start)!, "within work hours")
            XCTAssertFalse(p.start < busy.end && p.end > busy.start, "no overlap with events")
        }
        let others = placed + [existing]
        for (i, x) in others.enumerated() { for y in others[(i + 1)...] { XCTAssertFalse(x.start < y.end && x.end > y.start, "no overlaps") } }
        XCTAssertEqual(placed.first { $0.id == a.id }?.duration, 7200)
    }

    func testOverdueWorkDoesNotWaitForAProtectedWindowDaysAway() {
        let goal = Goal(title: "Degree")
        var late = TaskItem(title: "Write introduction", goalId: goal.id, estimateMinutes: 30, dueDate: at(-2, 18))
        let window = Block(title: "Protected", kind: .protected, start: at(3, 10), end: at(3, 12))
        func moved(_ t: TaskItem) -> Date? {
            var i = input([Block(title: t.title, taskId: t.id, start: at(0, 10), end: at(0, 10, 30)), window], tasks: [t]); i.goals = [goal]
            return RestDay.propose(day: monday, input: i).changeSet.ops.first?.after?.start
        }
        XCTAssertEqual(moved(late).map { cal.startOfDay(for: $0) }, at(1, 0), "tomorrow is free")
        late.dueDate = nil
        XCTAssertEqual(moved(late), at(3, 10), "undated goal work still goes into protected time")
    }

    func testUnplaceableTaskGoesBackToInbox() {
        let t = TaskItem(title: "Huge")
        let a = Block(title: "Huge", taskId: t.id, start: at(0, 9), end: at(0, 18))
        let fill = (1...8).map { d in Block(title: "Full", start: at(d, 9), end: at(d, 18), isPinned: true) }
        let cs = RestDay.propose(day: monday, input: input([a] + fill, tasks: [t])).changeSet
        XCTAssertEqual(cs.ops.count, 1)
        XCTAssertEqual(cs.ops.first?.kind, .remove)
    }

    func testRestDayExcludedFromFreeTime() {
        var i = input([])
        i.preferences.restDays = [monday]
        XCTAssertTrue(FreeTime.intervals(input: i).allSatisfy { $0.start >= at(1, 0) })
        let plan = Planner.planWeek(input: { var j = i; j.tasks = [TaskItem(title: "x", estimateMinutes: 60)]; return j }())
        XCTAssertTrue(plan.changeSet.ops.allSatisfy { ($0.after?.start ?? .distantFuture) >= at(1, 0) })
    }

    func testRestDayNeutralForPaceAndStreaks() {
        let season = Season(title: "S", start: monday, end: at(10, 0))
        let goal = Goal(title: "G")
        let today = at(4, 12)
        let base = Analytics.trajectory(goal: goal, season: season, milestones: [], blocks: [], week: DateInterval(start: monday, duration: 7 * 86400), today: today, calendar: cal)
        let rested = Analytics.trajectory(goal: goal, season: season, milestones: [], blocks: [], week: DateInterval(start: monday, duration: 7 * 86400), today: today, calendar: cal, restDays: [at(2, 0)])
        XCTAssertLessThan(rested.expectedFraction, base.expectedFraction)

        var habit = Habit(title: "Read")
        habit.createdAt = at(0, 0)
        for d in [0, 1, 3] { habit.completions[at(d, 0)] = 1 }
        let broken = HabitStats.streak(habit, auto: [:], today: at(3, 12), calendar: cal)
        let kept = HabitStats.streak(HabitStats.withRest(habit, [at(2, 0)], calendar: cal), auto: [:], today: at(3, 12), calendar: cal)
        XCTAssertEqual(broken.current, 1)
        XCTAssertEqual(kept.current, 3)
    }

    func testApplyMarksRestDayAndUndoClears() {
        MainActor.assumeIsolated {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
            let store = DataStore(fileURL: url)
            var cs = ChangeSet(source: .rule, title: "Rest day", ops: [])
            cs.restDay = monday
            XCTAssertFalse(cs.isEmpty)
            store.apply(cs)
            XCTAssertTrue(store.settings.planner.isRestDay(at(0, 15), calendar: cal))
            store.undo()
            XCTAssertFalse(store.settings.planner.isRestDay(at(0, 15), calendar: cal))
        }
    }
}
