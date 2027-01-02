import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Catching up, copies and evenings off never cost someone a deadline, and nothing due is left out in silence.
final class DueWorkFirstTests: XCTestCase {
    let cal: Calendar = { var c = AppCalendar.current; c.firstWeekday = 2; return c }()
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    lazy var week = DateInterval(start: monday, end: at(7, 0))
    func at(_ day: Int, _ hour: Double) -> Date {
        let minutes = Int((hour * 60).rounded())
        return cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: cal.date(byAdding: .day, value: day, to: monday)!)!
    }
    func service(_ now: Date, _ tasks: [TaskItem], goals: [Goal] = [], blocks: [Block] = [], end: Int = 1020) -> PlannerService {
        let p = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: end),
                                   bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
        return PlannerService(preferences: p, calendar: cal, now: now) { [cal] r in
            PlanningInput(interval: r, now: now, calendar: cal, preferences: p, tasks: tasks, goals: goals, blocks: blocks)
        }
    }
    func slots(_ r: PlanResult, _ t: TaskItem) -> [Block] { r.changeSet.ops.compactMap(\.after).filter { $0.taskId == t.id } }
    func missed(_ t: TaskItem, _ day: Int = 0, _ hour: Double = 9) -> Block {
        Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(day, hour), end: at(day, hour + Double(t.estimateMinutes) / 60))
    }

    // MARK: Missed work

    func testMissedWorkThatCanWaitLeavesTodaysTimeToWorkDueToday() {
        let old = TaskItem(title: "Sort the photos", estimateMinutes: 120, now: at(-5, 9))
        let due = TaskItem(title: "Send the form", estimateMinutes: 120, dueDate: at(0, 0), now: at(-1, 9))
        let s = service(at(0, 15), [old, due], blocks: [missed(old)])
        for scope in [PlannerService.Scope.today, .week(at(0, 15))] {
            let r = s.plan(scope, .pick)
            XCTAssertEqual(slots(r, due).map(\.start), [at(0, 15)], "\(scope)")
            XCTAssertFalse(slots(r, old).contains { $0.start < at(1, 0) }, "\(scope)")
        }
        // Replan books no new work, but keeps the time that work needs.
        let r = s.plan(.today, .replan)
        XCTAssertTrue(slots(r, due).isEmpty)
        XCTAssertEqual(slots(r, old).map(\.start), [at(1, 9)])
    }

    func testMissedWorkWithALaterDateWaitsForTheEarlierOne() {
        let later = TaskItem(title: "Slides", estimateMinutes: 120, dueDate: at(4, 0), now: at(-5, 9))
        let sooner = TaskItem(title: "Send the form", estimateMinutes: 120, dueDate: at(0, 0), now: at(-1, 9))
        let r = service(at(0, 15), [later, sooner], blocks: [missed(later)]).plan(.week(at(0, 15)), .pick)
        XCTAssertEqual(slots(r, sooner).map(\.start), [at(0, 15)])
        XCTAssertEqual(slots(r, later).count, 1)
        XCTAssertTrue(slots(r, later).allSatisfy { $0.end <= at(5, 0) })
    }

    func testMissedWorkStillComesTodayWhenDueWorkFitsAnyway() {
        let old = TaskItem(title: "Sort the photos", estimateMinutes: 60, now: at(-5, 9))
        let due = TaskItem(title: "Send the form", estimateMinutes: 60, dueDate: at(2, 0), now: at(-1, 9))
        let r = service(at(0, 15), [old, due], blocks: [missed(old)]).plan(.today, .replan)
        XCTAssertEqual(slots(r, old).map(\.start), [at(0, 15)])
    }

    func testMissedGoalWorkAndAnErrand() {
        let goal = Goal(title: "Thesis")
        func chapter(_ day: Int) -> TaskItem { TaskItem(title: "Chapter 2", goalId: goal.id, estimateMinutes: 120, now: at(day - 5, 9)) }
        func form(_ day: Int) -> TaskItem { TaskItem(title: "Send the form", estimateMinutes: 120, dueDate: at(day, 0), now: at(-1, 9)) }
        // The errand fits tomorrow, so the goal gets today; an errand due today goes first when the goal fits tomorrow.
        var (a, b) = (chapter(0), form(1))
        var r = service(at(0, 15), [a, b], goals: [goal], blocks: [missed(a)]).plan(.week(at(0, 15)), .pick)
        XCTAssertEqual(slots(r, a).map(\.start), [at(0, 15)])
        XCTAssertTrue(slots(r, b).contains { $0.end <= at(2, 0) })
        b = form(0)
        r = service(at(0, 15), [a, b], goals: [goal], blocks: [missed(a)]).plan(.week(at(0, 15)), .pick)
        XCTAssertEqual(slots(r, b).map(\.start), [at(0, 15)])
        XCTAssertEqual(slots(r, a).map(\.start), [at(1, 9)])
        // Friday afternoon, room for one: the goal, and the errand is named, never left out in silence.
        (a, b) = (chapter(4), form(4))
        r = service(at(4, 15), [a, b], goals: [goal], blocks: [missed(a, 4)]).plan(.today, .pick)
        XCTAssertEqual(slots(r, a).map(\.start), [at(4, 15)])
        XCTAssertEqual(r.changeSet.notPlaced, [b.id])
        // Goal work that is due comes before goal work that isn't.
        b.goalId = goal.id
        r = service(at(4, 15), [a, b], goals: [goal], blocks: [missed(a, 4)]).plan(.today, .pick)
        XCTAssertEqual(slots(r, b).map(\.start), [at(4, 15)])
    }

    func testADueStepKeepsRoomAroundWorkThatIsAlreadyBooked() {
        // Only Tuesday 9 to 12 is open before Wednesday; the missed job may not take it.
        let old = TaskItem(title: "Sort the photos", estimateMinutes: 180, now: at(-5, 9))
        let due = TaskItem(title: "Report", estimateMinutes: 180, dueDate: at(1, 0), now: at(-1, 9))
        let busy = Block(title: "Workshop", start: at(1, 12), end: at(1, 17), isPinned: true)
        let r = service(at(0, 16), [old, due], blocks: [missed(old), busy]).plan(.week(at(0, 16)), .pick)
        XCTAssertEqual(slots(r, due).map(\.start), [at(1, 9)])
        XCTAssertEqual(slots(r, old).map(\.start), [at(2, 9)])
    }

    // MARK: Errands with the same name

    func testTwoErrandsWithOneNameAreBothPlannedSoonestFirst() {
        for notes in [("school", "client"), ("", "")] {
            let school = TaskItem(title: "Call", notes: notes.0, estimateMinutes: 20, dueDate: at(0, 12), now: at(-1, 9))
            let client = TaskItem(title: "Call", notes: notes.1, estimateMinutes: 20, dueDate: at(4, 12), now: at(-1, 9))
            let r = service(at(0, 8), [client, school]).plan(.week(at(0, 8)), .pick)
            XCTAssertTrue(slots(r, school).contains { $0.end <= at(0, 12) }, "\(notes)")
            XCTAssertTrue(slots(r, client).contains { $0.end <= at(4, 12) }, "\(notes)")
            XCTAssertEqual(slots(service(at(0, 8), [client, school]).plan(.today, .pick), school).count, 1)
            // One already booked never hides the other.
            let booked = Block(title: "Call", taskId: client.id, start: at(2, 9), end: at(2, 9.5))
            XCTAssertEqual(slots(service(at(0, 8), [client, school], blocks: [booked]).plan(.today, .pick), school).count, 1)
        }
    }

    func testAMissedRepeatingReminderStillCountsOnce() {
        let missed = (1...6).map { TaskItem(title: $0 % 2 == 0 ? "Workout" : "workout ", estimateMinutes: 45, dueDate: at(-$0, 0), now: at(-20, 9)) }
        let r = service(at(0, 8), missed).plan(.week(at(0, 8)), .pick)
        XCTAssertEqual(Set(r.changeSet.ops.compactMap { $0.after?.taskId }), [missed[0].id], "the newest only")
        // Today's stands in for the ones that went by, and next week's waits its turn.
        let today = TaskItem(title: "Workout", estimateMinutes: 45, dueDate: at(0, 0), now: at(-20, 9))
        let next = TaskItem(title: "Workout", estimateMinutes: 45, dueDate: at(9, 0), now: at(-20, 9))
        let s = service(at(0, 8), missed + [today, next]).plan(.week(at(0, 8)), .pick)
        XCTAssertEqual(Set(s.changeSet.ops.compactMap { $0.after?.taskId }), [today.id])
        // The same errand typed twice is one errand.
        let twice = (0..<2).map { _ in TaskItem(title: "Pay rent", estimateMinutes: 15, dueDate: at(2, 0), now: at(-1, 9)) }
        XCTAssertEqual(service(at(0, 8), twice).plan(.week(at(0, 8)), .pick).changeSet.ops.count, 1)
    }

    // MARK: Evening off

    func testAnEveningOffNeverTakesWorkThatWouldThenBeLate() {
        let proposal = TaskItem(title: "Proposal", estimateMinutes: 120, dueDate: at(2, 21), now: at(-1, 9))
        let classes = [0, 1, 3, 4].map { Block(title: "Class", start: at($0, 18), end: at($0, 21.5), isPinned: true) }
        let free = [5, 6].map { Block(title: "Trip", start: at($0, 9), end: at($0, 22), isPinned: true) }
        let work = Block(title: "Proposal", taskId: proposal.id, start: at(2, 18), end: at(2, 20))
        XCTAssertNil(service(at(-2, 9), [proposal], blocks: classes + free + [work], end: 1320).eveningOff(week))
        // Something that can wait still makes way.
        var someday = proposal; someday.dueDate = nil
        let set = service(at(-2, 9), [someday], blocks: classes + free + [work], end: 1320).eveningOff(week)
        XCTAssertEqual(set?.ops.map(\.kind), [.remove, .add])
        // With the weekend free, that is the evening off.
        let other = service(at(-2, 9), [proposal], blocks: classes + [work], end: 1320).eveningOff(week)
        XCTAssertEqual(other?.ops.map(\.kind), [.add])
    }
}
