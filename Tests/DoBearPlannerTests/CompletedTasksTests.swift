import XCTest
import DoBearCore
@testable import DoBearPlanner

final class CompletedTasksTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }
    private func at(_ day: Int, _ hour: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testNewestFirstGroupedByDayWithoutOpenOrDeletedTasks() {
        var deleted = TaskItem(title: "Deleted", completedAt: at(23, 12))
        deleted.deletedAt = at(23, 13)
        let groups = CompletedTasks.byDay(
            [
                TaskItem(title: "Monday", completedAt: at(21, 9)),
                TaskItem(title: "Wednesday early", completedAt: at(23, 0)),
                TaskItem(title: "Open"),
                deleted,
                TaskItem(title: "Wednesday late", completedAt: at(23, 23)),
            ], calendar: cal)
        XCTAssertEqual(groups.map(\.day), [at(23, 0), at(21, 0)])
        XCTAssertEqual(groups.map { $0.tasks.map(\.title) }, [["Wednesday late", "Wednesday early"], ["Monday"]])
        XCTAssertTrue(CompletedTasks.byDay([], calendar: cal).isEmpty)
    }
}
