import XCTest
import DoBearCore
@testable import DoBearPlanner

final class CriticWeeksTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.firstWeekday = 2
        return c
    }
    var monday: Date { cal.date(from: DateComponents(year: 2027, month: 3, day: 8))! }
    var week: DateInterval { DateInterval(start: monday, end: cal.date(byAdding: .day, value: 7, to: monday)!) }
    func testPausedProjectInWeeklyPlan() {
        let s = Season(title: "Spring", start: monday-86400, end: week.end+86400)
        var g = Goal(seasonId: s.id, title: "Paused")
        g.kind = .project
        g.weeklyHours = 2
        g.pausedAt = monday-86400
        let p = PlanningInput(interval: week, now: monday, calendar: cal, goals: [g])
        let service = PlannerService(preferences: p.preferences, calendar: cal, now: monday) { _ in p }
        let added = service.week(week, seasons: [s]).ops.compactMap(\.after)
        XCTAssertEqual(added.reduce(0) { $0+$1.minutes }, 0)
    }


    // Human expectations written before running. Each row is exercised for a student, a night
    // worker, a private practice goal and a traveller during the DST change.
    func testFortyPlans() {
        for profile in ["student", "night", "private", "traveller"] {
            for scenario in ["exam","sick","double","six","wedding","flight","twenty","overdue","behind"] {
                var p = PlanningInput(interval: week, now: monday, calendar: cal)
                let s = Season(title: profile, start: monday-86400, end: week.end+86400)
                var g = Goal(seasonId: s.id, title: profile)
                g.isPrivate = profile == "private"
                let start = profile == "night" ? 18 : 9
                p.preferences.hours = WorkHours(startMinute: start*60, endMinute: (start+5)*60)
                let first = monday+Double(start*3600)
                func busy(_ from: Date, _ to: Date) {
                    var event = ExternalEvent(id: "busy", calendarId: "c", calendarTitle: "", title: scenario, start: from, end: to, isAllDay: scenario == "wedding", isPrivate: true)
                    event.busyAllDay = true
                    p.events.append(event)
                }
                func add(_ minutes: Int, _ due: Int) {
                    p.tasks.append(TaskItem(title: String(p.tasks.count), goalId: g.id, estimateMinutes: minutes, dueDate: monday+Double(due*86400), now: monday))
                }
                switch scenario {
                case "exam": add(180,3); p.goalLag[g.id] = 0.9 // start before exam
                case "sick": busy(monday,week.end); add(30,2) // leave sick week empty
                case "double": add(60,1); add(60,1) // both fit
                case "six": add(360,5) // split or flag, never overrun
                case "wedding": busy(monday,monday+86400); add(30,3) // wait until Tuesday
                case "flight": busy(first,first+13*3600); add(45,2) // avoid transit
                case "twenty": busy(first+1200,week.end); add(20,0) // never exceed 20
                case "overdue": add(30,-2); add(30,-3) // make some progress
                case "behind":
                    g.weeklyHours = 2
                default: XCTFail()
                }
                p.goals = [g]
                p.seasons = [s]
                if scenario == "behind" {
                    XCTAssertFalse(WeekTopUp.sessions(input: p, seasons: [s]).isEmpty)
                    continue
                }
                let result = Planner.planWeek(input: p)
                let blocks = result.changeSet.ops.compactMap(\.after)
                print(profile, scenario, blocks.map { $0.minutes }, result.infeasible.count)
                for b in blocks {
                    XCTAssertFalse(p.events.contains { $0.start < b.end && $0.end > b.start })
                    XCTAssertLessThanOrEqual(b.minutes, 300)
                }
                if scenario == "exam" { XCTAssertTrue(blocks.contains { $0.start < monday+3*86400 }) }
                if scenario == "double" { XCTAssertEqual(Set(blocks.compactMap(\.taskId)).count, 2) }
                if scenario == "overdue" { XCTAssertFalse(blocks.isEmpty) }
                if scenario == "twenty" { XCTAssertLessThanOrEqual(blocks.reduce(0) { $0+$1.minutes }, 20) }
            }
        }
    }
}
