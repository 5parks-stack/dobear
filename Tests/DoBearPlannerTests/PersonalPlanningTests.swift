import Foundation
import XCTest
import DoBearCore
import DoBearPlanner

final class PersonalPlanningTests: XCTestCase {
    private let cal = AppCalendar.current
    private var day: Date { cal.date(from: DateComponents(year: 2027, month: 2, day: 1))! }
    private func at(_ d: Int, _ h: Int) -> Date {
        cal.date(byAdding: .hour, value: h, to: cal.date(byAdding: .day, value: d, to: day)!)!
    }
    private func input(_ tasks: [TaskItem], _ goals: [Goal] = [], days: Int = 7) -> PlanningInput {
        .init(interval: .init(start: day, end: at(days, 0)), now: day, calendar: cal,
              preferences: .init(workDays: Set(1...7), bufferMinutes: 0), tasks: tasks, goals: goals)
    }
    private func blocks(_ i: PlanningInput) -> [Block] {
        Planner.planWeek(input: i).changeSet.ops.compactMap(\.after).sorted { $0.start < $1.start }
    }

    func testMustUnlessDeadlineTightAndManualWins() {
        let goal = Goal(title: "Must", priority: .must)
        let must = TaskItem(title: "Must", goalId: goal.id, estimateMinutes: 60)
        var minor = TaskItem(title: "Minor", estimateMinutes: 60, dueDate: at(5, 0))
        XCTAssertEqual(blocks(input([minor, must], [goal])).first?.taskId, must.id)
        minor.dueDate = at(0, 10)
        let i = input([must, minor], [goal])
        XCTAssertEqual(blocks(i).first?.taskId, minor.id)
        XCTAssertEqual(Planner.manualDay(i, orderedIDs: [must.id, minor.id]).ops.first?.after?.taskId, must.id)
    }

    func testWindowNeedsFourteenDistinctDaysAndRespectsOverride() {
        var i = input([])
        for d in -14 ... -2 {
            var s = FocusSession(title: "Work", start: at(d, 14), plannedMinutes: 180)
            s.end = at(d, 17)
            i.sessions.append(s)
        }
        func learned() -> WorkHours? {
            FocusHours.learned(preferences: i.preferences, sessions: i.sessions, blocks: i.blocks,
                               tasks: i.tasks, now: day, calendar: cal)
        }
        i.tasks = [TaskItem(title: "Work")]
        i.blocks = [Block(title: "Duplicate day", start: at(-2, 14), end: at(-2, 17), completedAt: at(-2, 17))]
        XCTAssertNil(learned())
        XCTAssertEqual(blocks(i).first?.start, at(0, 9))
        i.blocks.append(Block(title: "Tick", start: at(-1, 14), end: at(-1, 17), completedAt: at(-1, 17)))
        XCTAssertEqual(learned(), .init(startMinute: 840, endMinute: 1020))
        // Q13: learning is off, so planning keeps the user's own focus hours even when a window was learned.
        XCTAssertFalse(Defaults.learnFocusHours)
        XCTAssertEqual(blocks(i).first?.start, at(0, 9))
        i.preferences.focusMode = .custom
        XCTAssertNil(learned())
        XCTAssertEqual(blocks(i).first?.start, at(0, 9))
    }

    func testOvernightWindowUsesWorkDay() {
        var i = input([])
        i.preferences.hours = .init(startMinute: 1200, endMinute: 240)
        i.blocks = (-15 ... -2).map { d in
            Block(title: "Tick", start: at(d, 23), end: at(d + 1, 2), completedAt: at(d + 1, 2))
        }
        XCTAssertEqual(FocusHours.learned(preferences: i.preferences, sessions: [], blocks: i.blocks,
                                          tasks: [], now: day, calendar: cal), .init(startMinute: 1380, endMinute: 120))
    }

    func testEnergyWeightedWindowIgnoresRestDays() {
        let am = TaskItem(title: "Morning", energy: .draining)
        let pm = TaskItem(title: "Afternoon", energy: .energizing)
        var i = input([am, pm])
        for d in -14 ... -1 {
            for (task, hour) in [(am, 9), (pm, 15)] {
                i.blocks.append(Block(title: task.title, taskId: task.id, start: at(d, hour),
                                      end: at(d, hour + 2), completedAt: at(d, hour + 2)))
            }
        }
        func peak() -> WorkHours? {
            FocusHours.learned(preferences: i.preferences, sessions: [], blocks: i.blocks, tasks: i.tasks, now: day, calendar: cal)
        }
        XCTAssertEqual(peak(), WorkHours(startMinute: 900, endMinute: 1020))
        i.preferences.restDays = [at(-1, 0)]
        XCTAssertNil(peak())
    }

    func testLegacyHoursAndAskOnce() throws {
        func reload(_ p: PlannerPreferences) throws -> PlannerPreferences {
            try JSONDecoder().decode(PlannerPreferences.self, from: JSONEncoder().encode(p))
        }
        var p = try reload(.init(deepWorkStartMinute: 600))
        XCTAssertEqual(p.focusMode, .custom)
        XCTAssertFalse(p.planningAnswered)
        p.focusMode = .automatic
        p.answerPlanning()
        p = try reload(p)
        XCTAssertTrue(p.planningAnswered)
        XCTAssertEqual(p.focusMode, .automatic)
        XCTAssertEqual(p.workStyle, .mix)
        XCTAssertTrue(p.energyAware)
        var fresh = try reload(.init())
        XCTAssertEqual(fresh.focusMode, .automatic)
        fresh.answerPlanning(style: .finishFirst, energy: false)
        fresh = try reload(fresh)
        XCTAssertTrue(fresh.planningAnswered)
        XCTAssertFalse(fresh.energyAware)
        XCTAssertEqual(fresh.workStyle, .finishFirst)
    }

    func testMixAndFinishSameInput() {
        let a = Goal(title: "A"), b = Goal(title: "B")
        let tasks = [a,b,a,b].enumerated().map { index, goal in
            TaskItem(title: goal.title, goalId: goal.id, now: at(-1, index))
        }
        var i = input(tasks, [a,b], days: 2)
        let mixed = blocks(i)
        XCTAssertEqual(mixed.map(\.title), ["A","B","A","B"])
        XCTAssertEqual(mixed[2].start, at(1, 9))
        i.preferences.workStyle = .finishFirst
        let grouped = blocks(i)
        XCTAssertEqual(grouped.map(\.title), ["A","A","B","B"])
        XCTAssertEqual(grouped[0].end, grouped[1].start)
    }

    func testEnergySeparatesDrainingAndProtectsCapacity() {
        let tasks = [EnergyTag.draining, .draining, .energizing].enumerated().map { n, tag in
            TaskItem(title: String(n), estimateMinutes: 60, energy: tag, now: at(-1,n))
        }
        var i = input(tasks, days: 1)
        XCTAssertEqual(blocks(i).map(\.title), ["0","2","1"])
        XCTAssertEqual(blocks(i).map(\.start), [at(0, 9), at(0, 10), at(0, 11)])
        i.tasks[2].dueDate = at(0, 11)
        for end in 11...16 {
            i.preferences.hours.endMinute = end * 60
            i.preferences.energyAware = false
            let baseline = Planner.planWeek(input: i)
            i.preferences.energyAware = true
            let adjusted = Planner.planWeek(input: i)
            XCTAssertTrue(Set(adjusted.infeasible).isSubset(of: Set(baseline.infeasible)))
            XCTAssertLessThanOrEqual(blocks(i).first { $0.taskId == tasks[2].id }?.end ?? .distantFuture, at(0, 11))
        }
    }

    func testEnergyFallbackWhenSeparationWouldFragmentTheDay() {
        let tasks = [TaskItem(title: "Short", estimateMinutes: 60, energy: .draining, now: at(-1, 0)),
                     TaskItem(title: "Second", estimateMinutes: 60, energy: .draining, now: at(-1, 1)),
                     TaskItem(title: "Long", estimateMinutes: 180, now: at(-1, 2))]
        var i = input(tasks, days: 1)
        i.preferences.hours.endMinute = 14 * 60
        XCTAssertEqual(blocks(i).map(\.start), [at(0, 9), at(0, 10), at(0, 11)])
        XCTAssertTrue(Planner.planWeek(input: i).infeasible.isEmpty)
    }
}
