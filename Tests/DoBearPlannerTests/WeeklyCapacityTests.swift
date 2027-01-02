import XCTest
import DoBearCore
import DoBearPlanner

final class WeeklyCapacityTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        c.firstWeekday = 2
        return c
    }
    private let monday = Date(timeIntervalSince1970: 4 * 86400)
    private func at(_ minute: Int) -> Date { monday.addingTimeInterval(Double(minute * 60)) }
    private func block(_ a: Int, _ b: Int) -> Block { Block(title: "Work", start: at(a), end: at(b)) }
    private var input: PlanningInput {
        var p = PlannerPreferences(workDays: [2], hours: WorkHours(startMinute: 540, endMinute: 840))
        p.bufferMinutes = 0
        return PlanningInput(interval: DateInterval(start: monday, duration: 604800), now: at(800),
                             calendar: calendar, preferences: p)
    }
    private func add(_ b: Block) -> ChangeSet {
        ChangeSet(source: .rule, title: "Plan", ops: [.init(kind: .add, before: nil, after: b, reason: "")])
    }

    func testStrictThresholdAndClipping() {
        XCTAssertNil(WeeklyCapacity.warning(for: add(block(400, 780)), input: input))
        XCTAssertEqual(WeeklyCapacity.warning(for: add(block(400, 781)), input: input)?.bufferMinutes, 59)
        var snapshot = input
        snapshot.preferences.restDays = [monday]
        XCTAssertNil(WeeklyCapacity.warning(for: add(block(400, 900)), input: snapshot))
    }

    func testConflictAndOverlappingCommitments() {
        var snapshot = input
        snapshot.blocks = [block(540, 650), block(620, 700)]
        snapshot.events = [ExternalEvent(id: "e", calendarId: "c", calendarTitle: "", title: "",
                                         start: at(690), end: at(750), isAllDay: false, isPrivate: false)]
        XCTAssertNil(WeeklyCapacity.warning(for: add(block(740, 840)), input: snapshot))
        XCTAssertEqual(WeeklyCapacity.warning(for: add(block(750, 800)), input: snapshot)?.bufferMinutes, 40)
    }

    func testPartialMoveAndRemoval() {
        var snapshot = input
        let old = block(540, 660), other = block(660, 800)
        snapshot.blocks = [old, other]
        var moved = old
        moved.start = at(800)
        moved.end = at(920)
        let move = ChangeOp(kind: .move, before: old, after: moved, reason: "")
        let remove = ChangeOp(kind: .remove, before: other, after: nil, reason: "")
        var plan = add(block(540, 660))
        plan.ops += [move, remove]
        XCTAssertNil(WeeklyCapacity.warning(for: plan, input: snapshot))
        XCTAssertNil(WeeklyCapacity.warning(for: plan, only: [move.id], input: snapshot))
        XCTAssertEqual(WeeklyCapacity.warning(for: plan, only: [move.id, plan.ops[0].id], input: snapshot)?.bufferMinutes, 0)
    }

    func testOvernightAtWeekBoundary() {
        var snapshot = input
        snapshot.preferences.workDays = [1]
        snapshot.preferences.hours = WorkHours(startMinute: 1320, endMinute: 120)
        snapshot.preferences.lateHoursCountForPreviousDay = true
        snapshot.preferences.bufferMinutes = 5
        let warning = WeeklyCapacity.warning(for: add(block(-120, 80)), input: snapshot)
        XCTAssertEqual(warning?.weekStart, at(-7 * 1440))
        XCTAssertEqual(warning?.bufferMinutes, 40)
    }
}
