import XCTest
@testable import DoBearCore

final class LatePartTests: XCTestCase {
    /// A part ticked days late counts on the day it was booked, and only once.
    func testALatePartCountsOnItsBookedDay() {
        let booked = Date(timeIntervalSinceReferenceDate: 800_000_000), late = booked.addingTimeInterval(4 * 86_400)
        var part = Subtask(title: "Draft", estimateMinutes: 60)
        part.isDone = true
        part.completedAt = late
        let task = TaskItem(title: "Paper", subtasks: [part], estimateMinutes: 60)
        var block = Block(title: "Draft", taskId: task.id, start: booked, end: booked.addingTimeInterval(3600))
        block.subtaskId = part.id
        block.completedAt = late
        let entries = TimeCredit.entries(task, index: .init(blocks: [block], sessions: []))
        XCTAssertEqual(entries.map(\.interval), [DateInterval(start: block.start, end: block.end)])
        XCTAssertEqual(entries.reduce(0) { $0 + $1.seconds }, 3600, accuracy: 1)
        // Nothing booked: it counts when it was ticked.
        XCTAssertEqual(TimeCredit.entries(task, index: .init(blocks: [], sessions: [])).map(\.interval.end), [late])
    }
}
