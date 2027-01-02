import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Every planning button against a real library, not a tidy list: about 200 imported reminders, identical copies, work
/// long overdue, 17-hour days and a season that hasn't started. Replan once booked 58 of these.
final class MessyLibraryTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "Europe/London")!; return c }()
    func at(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    lazy var now = at(12, 24, 10)
    lazy var prefs = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 480, endMinute: 60),
                                        bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)

    struct Library { var tasks: [TaskItem] = [], goals: [Goal] = [], seasons: [Season] = [], blocks: [Block] = [] }

    func library(seasonStart: Date, missed: Bool = false) -> Library {
        var l = Library()
        for i in 0..<141 { l.tasks.append(TaskItem(title: "Reminder \(i)", estimateMinutes: 30, now: at(10, 1).addingTimeInterval(Double(i) * 60))) }
        for i in 0..<14 {
            var t = TaskItem(title: i % 2 == 0 ? "Workout" : "workout ", estimateMinutes: 60, now: at(11, 1))
            t.dueDate = cal.date(byAdding: .day, value: i, to: at(12, 6)); l.tasks.append(t)
        }
        for i in 0..<7 {
            var t = TaskItem(title: "Old exam \(i)", estimateMinutes: 90, now: at(9, 1)); t.dueDate = at(11, 20 + i); l.tasks.append(t)
        }
        let season = Season(title: "Winter", start: seasonStart, end: at(12, 31).addingTimeInterval(80 * 86_400))
        l.seasons = [season]
        for g in 0..<4 {
            var goal = Goal(seasonId: season.id, title: "Goal \(g)", now: at(12, 20))
            goal.weeklyHours = 4
            l.goals.append(goal)
            for i in 0..<9 {
                var t = TaskItem(title: "Goal \(g) step \(i)", goalId: goal.id, estimateMinutes: 60, now: at(12, 20))
                t.dueDate = cal.date(byAdding: .day, value: 3 + i * 7, to: seasonStart)
                l.tasks.append(t)
            }
        }
        if missed {
            for (i, h) in [8, 9].enumerated() {
                let t = l.tasks[i]
                l.blocks.append(Block(title: t.title, taskId: t.id, kind: .task, start: at(12, 24, h), end: at(12, 24, h, 30)))
            }
        }
        return l
    }
    func service(_ l: Library) -> PlannerService {
        PlannerService(preferences: prefs, calendar: cal, now: now) { [self] range in
            var p = PlanningInput(interval: range, now: now, calendar: cal, preferences: prefs, tasks: l.tasks, goals: l.goals, blocks: l.blocks)
            p.seasons = l.seasons
            return p
        }
    }
    func added(_ r: PlanResult) -> [Block] { r.changeSet.ops.filter { $0.kind == .add }.compactMap(\.after) }

    func testReplanOnlyMovesWhatWasMissed() {
        for scope in [PlannerService.Scope.today, .week(now)] {
            let quiet = service(library(seasonStart: at(12, 28))).plan(scope, .replan)
            XCTAssertTrue(quiet.changeSet.isEmpty)
            XCTAssertNil(quiet.changeSet.notPlaced)
            let result = service(library(seasonStart: at(12, 28), missed: true)).plan(scope, .replan)
            XCTAssertEqual(result.changeSet.ops.map(\.kind), [.move, .move])
            XCTAssertNil(result.changeSet.notPlaced)
        }
    }

    func testPlanButtonsLeaveTheLibraryAndTheFutureSeasonAlone() {
        let l = library(seasonStart: at(12, 28)), s = service(l)
        let week = cal.dateInterval(of: .weekOfYear, for: now)!
        for (scope, mode) in [(PlannerService.Scope.today, PlannerService.Mode.pick), (.week(now), .pick), (.range(week), .pick), (.day(at(12, 25)), .dayAhead)] {
            let result = s.plan(scope, mode)
            XCTAssertEqual(added(result).map { $0.title.lowercased().trimmingCharacters(in: .whitespaces) }, ["workout"], "\(scope)")
            XCTAssertNil(result.changeSet.notPlaced, "\(scope)")
        }
    }

    func testActiveSeasonIsBookedInOrderWithinItsHoursAndTheDay() {
        let l = library(seasonStart: at(12, 21))
        let blocks = added(service(l).plan(.week(now), .pick))
        for g in l.goals {
            let mine = blocks.filter { $0.goalId == g.id }
            XCTAssertEqual(mine.reduce(0) { $0 + $1.minutes }, 240)
            XCTAssertEqual(Set(mine.map(\.title)), Set((0..<4).map { "\(g.title) step \($0)" }), "the next steps, not later ones")
        }
        let days = Dictionary(grouping: blocks) { prefs.anchorDay(containing: $0.start, calendar: cal) }
        for (_, day) in days { XCTAssertLessThanOrEqual(day.reduce(0) { $0 + $1.minutes }, 480 + 240) }
        XCTAssertFalse(blocks.contains { $0.title.hasPrefix("Reminder") || $0.title.hasPrefix("Old exam") })
    }

    func testSeasonStartingMidweekWaitsForItsFirstDay() {
        let start = at(12, 26)
        let blocks = added(service(library(seasonStart: start)).plan(.week(now), .pick)).filter { $0.goalId != nil }
        XCTAssertFalse(blocks.isEmpty)
        XCTAssertTrue(blocks.allSatisfy { $0.start >= start })
    }

    func testAShortToDoListIsStillPlanned() {
        var l = Library()
        l.tasks = (0..<5).map { TaskItem(title: "Errand \($0)", estimateMinutes: 30, now: at(12, 20)) }
        XCTAssertEqual(added(service(l).plan(.today, .pick)).count, 5)
        l.tasks = (0..<100).map { TaskItem(title: "Errand \($0)", estimateMinutes: 30, now: at(12, 20)) }
        XCTAssertEqual(added(service(l).plan(.today, .pick)).count, 8, "a library with nothing else in it: the newest few")
    }

    func testLeftoversFromTheOldReplanNoLongerFillNotPlaced() {
        let l = library(seasonStart: at(12, 28))
        var week = service(l).input(cal.dateInterval(of: .weekOfYear, for: now)!)
        let items = l.tasks.map { NotPlaced.Item(task: $0, minutes: 30) }
        XCTAssertEqual(WorkPick.waiting(items, input: week).map { $0.task.title.lowercased().trimmingCharacters(in: .whitespaces) }, ["workout"])
        var kept = l.tasks[0]; kept.splitChoice = .notPlaced
        week.tasks[0] = kept
        XCTAssertEqual(WorkPick.waiting([.init(task: kept, minutes: 30)], input: week).map(\.id), [kept.id], "the person's own answer stays")
    }
}
