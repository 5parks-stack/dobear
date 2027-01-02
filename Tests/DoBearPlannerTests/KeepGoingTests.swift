import XCTest
import DoBearCore
@testable import DoBearPlanner

final class KeepGoingTests: XCTestCase {
    let cal = AppCalendar.current
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ hour: Double, _ day: Int = 0) -> Date { cal.date(byAdding: .day, value: day, to: monday)!.addingTimeInterval(hour * 3600) }
    func block(_ t: TaskItem, _ hour: Double, pinned: Bool = false) -> Block {
        Block(title: t.title, taskId: t.id, start: at(hour), end: at(hour).addingTimeInterval(Double(t.estimateMinutes) * 60), isPinned: pinned)
    }
    func go(_ blocks: [Block], _ tasks: [TaskItem], events: [ExternalEvent] = [], sessions: [FocusSession] = [], now: Date? = nil) -> PlannerService.KeepGoing {
        let p = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020), bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
        let now = now ?? at(10), cal = cal
        return PlannerService(preferences: p, calendar: cal, now: now) { r in
            PlanningInput(interval: r, now: now, calendar: cal, preferences: p, tasks: tasks, blocks: blocks, events: events, sessions: sessions)
        }.keepGoing(blocks[0], minutes: 15)
    }
    func starts(_ r: PlannerService.KeepGoing) -> [Date]? { if case .plan(let p) = r { return p.ops.compactMap(\.after?.start) }; return nil }
    func blocker(_ r: PlannerService.KeepGoing) -> String? { if case .busy(let t, _) = r { return t }; return nil }
    let one = TaskItem(title: "One", estimateMinutes: 60), two = TaskItem(title: "Two", estimateMinutes: 30), three = TaskItem(title: "Three", estimateMinutes: 30)

    func testOnlyWhatIsInTheWayMoves() {
        XCTAssertEqual(starts(go([block(one, 9), block(two, 10), block(three, 11)], [one, two, three])), [at(9), at(10.25)])
        XCTAssertEqual(starts(go([block(one, 9), block(two, 10), block(three, 10.5)], [one, two, three])), [at(9), at(10.25), at(10.75)])
        XCTAssertEqual(starts(go([block(one, 9), block(two, 11)], [one, two])), [at(9)])
        // A few minutes late: the next task's time has begun, but nobody started it.
        XCTAssertEqual(starts(go([block(one, 9), block(two, 10)], [one, two], now: at(10.1))), [at(10.1), at(10.35)])
    }

    func testMeetingsPinnedBlocksAndRunningSessionsStay() {
        let call = ExternalEvent(id: "e", calendarId: "c", calendarTitle: "Work", title: "Call", start: at(10), end: at(11), isAllDay: false, isPrivate: false)
        XCTAssertEqual(blocker(go([block(one, 9)], [one], events: [call])), "Call")
        XCTAssertEqual(blocker(go([block(one, 9), block(two, 10, pinned: true)], [one, two])), "Two")
        let next = block(two, 10)
        XCTAssertEqual(blocker(go([block(one, 9), next], [one, two], sessions: [FocusSession(title: "Two", blockId: next.id, start: at(10), plannedMinutes: 30)])), "Two")
        // A meeting after the next task: that task goes to its next free time, and the meeting stays.
        let noon = ExternalEvent(id: "f", calendarId: "c", calendarTitle: "Work", title: "Call", start: at(10.5), end: at(11), isAllDay: false, isPrivate: false)
        XCTAssertEqual(starts(go([block(one, 9), block(two, 10)], [one, two], events: [noon])), [at(9), at(11)])
    }

    func testNothingIsMadeLate() {
        var due = two; due.dueDate = at(10.5)
        XCTAssertEqual(blocker(go([block(one, 9), block(due, 10)], [one, due])), "Two")
        // The end of the working day: the last task goes to tomorrow rather than into the evening.
        let last = block(two, 16.5)
        XCTAssertEqual(starts(go([block(one, 15.5), last], [one, two], now: at(16.5))), [at(15.5), at(9, 1)])
    }

    func testAProtectedWindowAroundTheWorkIsNotInItsWay() {
        let window = Block(title: "Deep work", kind: .protected, start: at(9), end: at(12))
        XCTAssertEqual(starts(go([block(one, 9), window], [one])), [at(9)])
    }
}
