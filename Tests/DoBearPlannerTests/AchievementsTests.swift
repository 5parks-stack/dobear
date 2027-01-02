import Foundation
import XCTest
import DoBearCore
import DoBearPlanner

final class AchievementsTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.firstWeekday = 2
        return c
    }
    private func d(_ day: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: day))!
    }
    private func marks(_ data: AppData, _ day: Int = 32) -> [Achievements.Mark] {
        Achievements.earned(data, through: d(day), calendar: cal)
    }

    func testEarliestHitAndShipmentOnly() {
        var data = AppData()
        var goal = Goal(title: "Exam")
        goal.kind = .outcome
        goal.result = GoalResult(text: "84%", hit: true, date: d(6))
        var project = Goal(title: "Release")
        project.kind = .project
        data.goals = [goal, project]
        data.goalLogList = [8, 3].map { GoalLogEntry(goalId: project.id, kind: .shipped, date: d($0)) }
        XCTAssertEqual(marks(data).map(\.id), [.shipped, .outcome])
        XCTAssertEqual(marks(data).map(\.date), [d(3), d(6)])
        XCTAssertTrue(marks(data)[1].evidence.contains("84%"))
        data.goals[0].result?.hit = false
        data.goalLogList[1].deletedAt = d(5)
        XCTAssertTrue(marks(data, 7).isEmpty)
        XCTAssertEqual(marks(data).first?.date, d(8))
        data.goals[1].deletedAt = d(9)
        XCTAssertTrue(marks(data).isEmpty)
    }

    func testFourDistinctReviewWeeks() {
        var data = AppData()
        data.reflections = [2, 3, 9, 16, 30].map { Reflection(kind: .weekly, date: d($0)) }
        XCTAssertTrue(marks(data, 29).isEmpty)
        XCTAssertEqual(marks(data).first?.date, d(30))
        data.reflections[2].deletedAt = d(20)
        XCTAssertTrue(marks(data).isEmpty)
    }

    func testTenEligibleDaysAcrossDST() {
        var data = AppData()
        for day in [1, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 14] {
            var s = FocusSession(title: "Write", start: d(day), plannedMinutes: 25)
            s.end = d(day).addingTimeInterval(day == 10 ? 1499 : 1500)
            data.sessions.append(s)
        }
        XCTAssertTrue(marks(data, 13).isEmpty)
        XCTAssertEqual(marks(data).first?.date, d(14))
    }

    func testClosedMonthRequiresContinuousWeeklyEvidence() {
        var data = AppData()
        var g = Goal(title: "Practice")
        g.kind = .keepUp
        g.bandMin = 2
        g.bandMax = 4
        data.goals = [g]
        data.goalLogList = [2, 9, 16, 23, 30].map { GoalLogEntry(goalId: g.id, kind: .checkIn, date: d($0), value: 4) }
        XCTAssertTrue(marks(data, 31).isEmpty)
        XCTAssertEqual(marks(data).first?.date, d(31))
        data.goalLogList[1].value = 5
        XCTAssertTrue(marks(data).isEmpty)
        data.goalLogList.remove(at: 1)
        XCTAssertTrue(marks(data).isEmpty)
    }
}
