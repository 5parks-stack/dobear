import XCTest
import DoBearCore
import DoBearPlanner

final class DailyCommitmentTests: XCTestCase {
    private func fixture() -> PlanningInput {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = Date(timeIntervalSince1970: 1_728_000_000)
        var input = PlanningInput(interval: DateInterval(start: day, duration: 86400),
                                  now: day.addingTimeInterval(-3600), calendar: cal)
        input.preferences.workDays = Set(1...7)
        input.preferences.hours = WorkHours(startMinute: 540, endMinute: 720)
        input.preferences.bufferMinutes = 0
        let task = TaskItem(title: "Draft", estimateMinutes: 60)
        input.tasks = [task]
        var block = Block(title: task.title, taskId: task.id, start: day.addingTimeInterval(32400), end: day.addingTimeInterval(36000))
        block.carryCount = 3
        input.blocks = [block]
        return input
    }

    func testDurationNotCount() {
        var input = fixture()
        let day = input.interval.start
        input.events = ["1", "2"].map {
            ExternalEvent(id: $0, calendarId: "a", calendarTitle: "", title: "", start: day.addingTimeInterval(39600),
                          end: day.addingTimeInterval(43200), isAllDay: false, isPrivate: true)
        }
        for i in 1...12 {
            var task = TaskItem(title: String(i), estimateMinutes: 5)
            task.dueDate = day
            input.tasks.append(task)
        }
        let result = DailyCommitment(input: input, top: input.tasks[0].id)
        XCTAssertEqual(result.available, 120)
        XCTAssertEqual(result.booked, 60)
        XCTAssertEqual(result.unplaced, 60)
        XCTAssertEqual(result.shortfall, 0)
        input.tasks[1].estimateMinutes = 35
        XCTAssertEqual(DailyCommitment(input: input, top: nil).shortfall, 30)
        input.preferences.restDays = [day]
        XCTAssertEqual(DailyCommitment(input: input, top: nil).shortfall, 150)
    }

    /// The review's free time is the calendar's: the gap kept around meetings doesn't make it smaller.
    func testFreeTimeMatchesTheCalendar() {
        var input = fixture()
        let day = input.interval.start
        input.preferences.bufferMinutes = 15
        input.events = [ExternalEvent(id: "1", calendarId: "a", calendarTitle: "", title: "", start: day.addingTimeInterval(37800),
                                      end: day.addingTimeInterval(39600), isAllDay: false, isPrivate: false)]
        let load = DayLoad(day: day, now: nil, preferences: input.preferences, blocks: input.blocks, events: input.events, calendar: input.calendar)
        let review = DailyCommitment(input: input, top: nil)
        XCTAssertEqual(load.free, 90)
        XCTAssertEqual(review.free, load.free)
        XCTAssertEqual(review.available, load.open)
    }

    func testReviewedOptions() throws {
        var input = fixture()
        let block = input.blocks[0]
        let split = try XCTUnwrap(DailyCommitment(input: input, top: nil).proposal(.split, block: block)?.edits?.first)
        XCTAssertEqual(split.subtasks?.count, 2)
        XCTAssertNil(split.parts)
        let drop = try XCTUnwrap(DailyCommitment(input: input, top: nil).proposal(.drop, block: block))
        XCTAssertEqual(drop.ops.first?.kind, .remove)
        XCTAssertNil(drop.edits)
        let later = try XCTUnwrap(DailyCommitment(input: input, top: nil).proposal(.later, block: block)?.ops.first?.after)
        XCTAssertEqual(later.id, block.id)
        XCTAssertEqual(later.duration, block.duration)
        XCTAssertGreaterThanOrEqual(later.start, input.interval.end)
        input.tasks[0].keepWhole = true
        input.tasks[0].dueDate = input.interval.start
        XCTAssertNil(DailyCommitment(input: input, top: nil).proposal(.later, block: block))
        XCTAssertNil(DailyCommitment(input: input, top: nil).proposal(.split, block: block))
    }

    func testPartiallyBookedTopAndOvernightWindow() {
        var input = fixture()
        let anchor = input.interval.start
        input.preferences.lateHoursCountForPreviousDay = true
        input.preferences.hours = WorkHours(startMinute: 22 * 60, endMinute: 120)
        input.interval = input.preferences.workDay(for: anchor, calendar: input.calendar)
        input.blocks[0].start = anchor.addingTimeInterval(86400)
        input.blocks[0].end = anchor.addingTimeInterval(88200)
        input.tasks[0].dueDate = anchor
        let load = DailyCommitment(input: input, top: input.tasks[0].id)
        XCTAssertEqual(load.available, 240)
        XCTAssertEqual(load.booked, 30)
        XCTAssertEqual(load.unplaced, 30)
        XCTAssertEqual(load.shortfall, 0)
    }

    func testMoveThresholdAndSafety() {
        var input = fixture()
        input.blocks[0].carryCount = 2
        XCTAssertTrue(DailyCommitment(input: input, top: nil).repeated.isEmpty)
        input.blocks[0].carryCount = 3
        input.blocks[0].isPinned = true
        XCTAssertTrue(DailyCommitment(input: input, top: nil).repeated.isEmpty)
        input.blocks[0].isPinned = false
        input.blocks[0].completedAt = input.now
        XCTAssertTrue(DailyCommitment(input: input, top: nil).repeated.isEmpty)
    }
}

extension DailyCommitmentTests {
    func testProtectedWindowOnlyReleasesForOtherTasksWhenMatchingWorkCannotFit() throws {
        var input = fixture()
        let matching = try XCTUnwrap(input.tasks.first)
        let other = TaskItem(title: "Different task", estimateMinutes: 30)
        let start = input.interval.start.addingTimeInterval(9 * 3600)
        var window = Block(title: "Protected", kind: .protected, start: start, end: start.addingTimeInterval(3600))
        window.protectedTaskId = matching.id
        window.releasesUnusedTime = true
        input.tasks.append(other)
        input.blocks = [window]

        XCTAssertTrue(ProtectedWindows.gaps(for: other, input: input).isEmpty)
        XCTAssertEqual(ProtectedWindows.gaps(for: matching, input: input).first?.duration, 3600)
        input.tasks[0].estimateMinutes = 90
        XCTAssertEqual(ProtectedWindows.gaps(for: other, input: input).first?.duration, 3600)
        input.blocks[0].releasesUnusedTime = nil
        XCTAssertTrue(ProtectedWindows.gaps(for: other, input: input).isEmpty)
    }
}
