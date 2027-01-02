import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Round 5b: pomodoro phase math, habit streaks and auto-check, area aggregation, energy ranking.
final class Round5bTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }
    /// Day 1 = Monday 2026-11-02.
    func d(_ day: Int, _ hour: Double = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: 1 + day))!.addingTimeInterval(hour * 3600)
    }

    // MARK: Pomodoro

    func testClassicPhases() {
        let p = PomodoroConfig.classic
        XCTAssertEqual(p.phases.count, 7)            // 4 work + 3 short breaks, none after the last round
        XCTAssertEqual(p.totalMinutes, 4 * 25 + 3 * 5)
        XCTAssertEqual(p.phases.map(\.kind), [.work, .shortBreak, .work, .shortBreak, .work, .shortBreak, .work])
    }

    func testLongBreakEveryN() {
        let p = PomodoroConfig(workMinutes: 25, breakMinutes: 5, rounds: 3, longBreakMinutes: 15, longBreakEvery: 2)
        XCTAssertEqual(p.phases.map(\.kind), [.work, .shortBreak, .work, .longBreak, .work])
        XCTAssertEqual(p.totalMinutes, 75 + 5 + 15)
        XCTAssertEqual(p.phase(atElapsed: 26 * 60)?.kind, .shortBreak)
        XCTAssertEqual(p.phase(atElapsed: 26 * 60)?.round, 1)
        XCTAssertEqual(p.phase(atElapsed: 30 * 60)?.round, 2)
        XCTAssertEqual(p.phase(atElapsed: 60 * 60)?.kind, .longBreak)
        XCTAssertNil(p.phase(atElapsed: 95 * 60))
    }

    func testWorkSecondsAndRounds() {
        let p = PomodoroConfig.classic
        XCTAssertEqual(p.workSeconds(elapsed: 40 * 60), 35 * 60)
        XCTAssertEqual(p.workSeconds(elapsed: 10_000 * 60), 100 * 60)
        XCTAssertEqual(p.completedRounds(elapsed: 24 * 60), 0)
        XCTAssertEqual(p.completedRounds(elapsed: 56 * 60), 2)
    }

    func testFocusedHoursCountsWorkOnly() {
        var s = FocusSession(title: "Write", start: d(1, 9), plannedMinutes: 115)
        s.pomodoro = .classic
        s.end = d(1, 10)                             // 60 active minutes: 25 + 5 + 25 + 5
        XCTAssertEqual(InsightStats.focusedHours(s) * 60, 50, accuracy: 0.001)
        s.pomodoro = nil
        XCTAssertEqual(InsightStats.focusedHours(s) * 60, 60, accuracy: 0.001)
    }

    func testOldSessionJSONDecodes() throws {
        let s = FocusSession(title: "Old", plannedMinutes: 25)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var json = try JSONSerialization.jsonObject(with: e.encode(s)) as! [String: Any]
        json.removeValue(forKey: "pomodoro")
        let back = try dec.decode(FocusSession.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.pomodoro)
        var withPomo = s; withPomo.pomodoro = .long
        XCTAssertEqual(try dec.decode(FocusSession.self, from: e.encode(withPomo)).pomodoro, .long)
    }

    // MARK: Habit streaks

    func habit(_ schedule: HabitScheduleKind = .daily, done: [Int], skips: [Int] = [], created: Int = 1) -> Habit {
        var h = Habit(title: "Run", schedule: schedule, now: d(created))
        for day in done { h.completions[d(day)] = 1 }
        h.skips = Set(skips.map { d($0) })
        return h
    }

    func testDailyStreakWithSkip() {
        let h = habit(done: [1, 2, 3, 5], skips: [4])
        let s = HabitStats.streak(h, auto: [:], today: d(6, 12), calendar: cal)
        XCTAssertEqual(s.current, 4)                 // rest day neither counts nor breaks; unfinished today doesn't break
        XCTAssertEqual(s.best, 4)
        XCTAssertFalse(s.doneToday)
    }

    func testDailyMissBreaks() {
        let h = habit(done: [1, 2, 4])
        let s = HabitStats.streak(h, auto: [:], today: d(5, 12), calendar: cal)
        XCTAssertEqual(s.current, 1)
        XCTAssertEqual(s.best, 2)
    }

    func testWeekdayScheduleIgnoresOffDays() {
        var h = habit(.weekdays, done: [1, 3, 5, 8])  // Mon Wed Fri Mon
        h.weekdays = [2, 4, 6]
        let s = HabitStats.streak(h, auto: [:], today: d(9, 12), calendar: cal)
        XCTAssertEqual(s.current, 4)
        XCTAssertEqual(s.unit, .days)
    }

    func testTimesPerWeekStreak() {
        var h = habit(.timesPerWeek, done: [1, 3, 5, 8, 10, 15], skips: [12])
        h.timesPerWeek = 3
        // Week 1: 3 of 3. Week 2: 2 done + 1 rest → needs 2. Week 3 (current): 1 so far, still open.
        let s = HabitStats.streak(h, auto: [:], today: d(16, 12), calendar: cal)
        XCTAssertEqual(s.unit, .weeks)
        XCTAssertEqual(s.current, 2)
        XCTAssertEqual(s.thisWeek, 1)
        // A past short week resets.
        var short = habit(.timesPerWeek, done: [1, 3, 5, 8, 15, 16, 17])
        short.timesPerWeek = 3
        let s2 = HabitStats.streak(short, auto: [:], today: d(17, 12), calendar: cal)
        XCTAssertEqual(s2.current, 1)
        XCTAssertEqual(s2.best, 1)
    }

    func testCountTargetAndManualOverride() {
        var h = Habit(title: "Water", target: .count, targetValue: 3, now: d(1))
        h.completions[d(1)] = 2
        XCTAssertFalse(HabitStats.isMet(h, value: HabitStats.value(h, on: d(1), auto: [:])))
        h.completions[d(1)] = 3
        XCTAssertTrue(HabitStats.isMet(h, value: HabitStats.value(h, on: d(1), auto: [:])))
        h.completions[d(2)] = 0                      // manual 0 overrides an auto-check
        XCTAssertEqual(HabitStats.value(h, on: d(2), auto: [d(2): 5]), 0)
    }

    func testGridStates() {
        var h = habit(done: [1], skips: [2], created: 1)
        h.completions[d(3)] = 0
        let grid = HabitStats.grid(h, auto: [:], weeks: 2, today: d(9, 10), calendar: cal)
        XCTAssertEqual(grid.count, 14)
        XCTAssertEqual(grid.first?.date, d(1))
        XCTAssertEqual(grid[0].state, .done)
        XCTAssertEqual(grid[1].state, .skipped)
        XCTAssertEqual(grid[2].state, .missed)
        XCTAssertEqual(grid[9].state, .future)
    }

    // MARK: Auto-check

    func testMatching() {
        XCTAssertTrue(HabitStats.matches(link: "run", title: "Morning Run · 5k", goalTitle: nil))
        XCTAssertFalse(HabitStats.matches(link: "run", title: "Running errands", goalTitle: nil))
        XCTAssertTrue(HabitStats.matches(link: "Charity ride", title: "Intervals", goalTitle: "Charity Ride"))
        XCTAssertTrue(HabitStats.matches(link: "café", title: "Cafe writing", goalTitle: nil))
        XCTAssertFalse(HabitStats.matches(link: "  ", title: "anything", goalTitle: nil))
    }

    func testAutoValuesDedupe() {
        let task = TaskItem(title: "Morning run", estimateMinutes: 30, completedAt: d(2, 8))
        var block = Block(title: "Morning run", taskId: task.id, start: d(2, 7), end: d(2, 7.75)); block.completedAt = d(2, 7.75)
        var session = FocusSession(title: "Morning run", blockId: block.id, taskId: task.id, start: d(2, 7), plannedMinutes: 45)
        session.end = d(2, 7.5)
        let other = TaskItem(title: "Evening run", estimateMinutes: 20, completedAt: d(3, 19))
        var h = Habit(title: "Run", target: .minutes, targetValue: 20, link: "run", now: d(1))
        var auto = HabitStats.autoValues(habit: h, goals: [], tasks: [task, other], blocks: [block], sessions: [session], calendar: cal)
        XCTAssertEqual(auto[d(2)], 30)               // session minutes only, block and task not double counted
        XCTAssertEqual(auto[d(3)], 20)
        h.target = .check
        auto = HabitStats.autoValues(habit: h, goals: [], tasks: [task, other], blocks: [block], sessions: [session], calendar: cal)
        XCTAssertEqual(auto[d(2)], 1)
        let s = HabitStats.streak(h, auto: auto, today: d(3, 22), calendar: cal)
        XCTAssertEqual(s.current, 2)
        XCTAssertTrue(s.doneToday)
    }

    // MARK: Areas

    func testAreaInheritanceAndTotals() {
        let work = LifeArea.defaults[0], health = LifeArea.defaults[1]
        var g1 = Goal(title: "Ship", now: d(1)); g1.areaId = work.id
        let g2 = Goal(title: "Untagged", now: d(1))
        var b1 = Block(title: "Code", goalId: g1.id, start: d(1, 9), end: d(1, 11)); b1.completedAt = d(1, 11)
        var b2 = Block(title: "Gym", goalId: g1.id, start: d(1, 17), end: d(1, 18)); b2.areaId = health.id; b2.completedAt = d(1, 18)
        let b3 = Block(title: "Misc", goalId: g2.id, start: d(2, 9), end: d(2, 10))
        var s = FocusSession(title: "Code more", blockId: b3.id, start: d(2, 9), plannedMinutes: 60); s.end = d(2, 9.5); s.goalId = g1.id
        let week = DateInterval(start: d(1), end: d(8))
        let totals = AreaStats.totals(areas: LifeArea.defaults, goals: [g1, g2], tasks: [], blocks: [b1, b2, b3], sessions: [s], interval: week)
        func t(_ id: UUID?) -> AreaStats.Total? { totals.first { $0.areaId == id } }
        XCTAssertEqual(t(work.id)?.planned, 2)
        XCTAssertEqual(t(work.id)?.actual ?? 0, 2.5, accuracy: 0.001)   // b1 2h + session 0.5h (session goal → Work)
        XCTAssertEqual(t(health.id)?.actual, 1)                           // per-item override
        XCTAssertEqual(t(nil)?.planned, 1)                                // b3's goal has no area
        XCTAssertEqual(totals.last?.areaId, nil)
        let days = AreaStats.buckets(goals: [g1, g2], tasks: [], blocks: [b1, b2, b3], sessions: [s], interval: week,
                                     granularity: .day, calendar: cal)
        XCTAssertEqual(Set(days.map(\.bucket)), [d(1), d(2)])
        XCTAssertEqual(days.filter { $0.bucket == d(1) }.reduce(0) { $0 + $1.hours }, 3)
    }

    func testDeletedAreaFoldsIntoUnassigned() {
        var g = Goal(title: "Old", now: d(1)); g.areaId = UUID()
        var b = Block(title: "x", goalId: g.id, start: d(1, 9), end: d(1, 10)); b.completedAt = d(1, 10)
        let totals = AreaStats.totals(areas: LifeArea.defaults, goals: [g], tasks: [], blocks: [b], sessions: [], interval: DateInterval(start: d(1), end: d(8)))
        XCTAssertEqual(totals.first { $0.areaId == nil }?.actual, 1)
    }

    func testTargetStatus() {
        XCTAssertEqual(AreaStats.status(actual: 3, target: 5), .under)
        XCTAssertEqual(AreaStats.status(actual: 5, target: 5), .on)
        XCTAssertEqual(AreaStats.status(actual: 7, target: 5), .over)
        XCTAssertEqual(AreaStats.status(actual: 2.5, target: 5, elapsedFraction: 0.5), .on)
    }

    // MARK: Energy

    func testEnergyRankingAndThreshold() {
        let gA = Goal(title: "Build", now: d(1)), gB = Goal(title: "Admin", now: d(1))
        var tasks = [TaskItem]()
        for i in 0..<3 { tasks.append(TaskItem(title: "Prototype \(i)", goalId: gA.id, energy: .energizing)) }
        tasks.append(TaskItem(title: "Invoices", goalId: gB.id, energy: .energizing))   // overridden by the sync below
        tasks.append(TaskItem(title: "Expenses", goalId: gB.id, energy: .draining))
        var sync = Reflection(kind: .daily, date: d(3, 21)); sync.energy = [tasks[3].id: .draining]
        let few = EnergyReport.samples(tasks: Array(tasks.prefix(4)), blocks: [], goals: [gA, gB], reflections: [])
        XCTAssertFalse(EnergyReport.hasEnough(few))
        let samples = EnergyReport.samples(tasks: tasks, blocks: [], goals: [gA, gB], reflections: [sync])
        XCTAssertTrue(EnergyReport.hasEnough(samples))
        let ranks = EnergyReport.rank(samples, by: .goal, calendar: cal)
        XCTAssertEqual(ranks.first?.goalId, gA.id)
        XCTAssertEqual(ranks.first?.net, 3)
        XCTAssertEqual(ranks.last?.goalId, gB.id)
        XCTAssertEqual(ranks.last?.draining, 2)
        XCTAssertEqual(ranks.last?.net, -2)
    }

    func testEnergyTimeOfDayAndCheckIns() {
        let t1 = TaskItem(title: "Deep work", energy: .energizing)
        let t2 = TaskItem(title: "Email", energy: .draining)
        let blocks = [Block(title: "Deep work", taskId: t1.id, start: d(1, 9), end: d(1, 11)),
                      Block(title: "Email", taskId: t2.id, start: d(1, 16), end: d(1, 17))]
        var checkIn = Reflection(kind: .note, date: d(2, 9)); checkIn.energyLevel = 5
        let samples = EnergyReport.samples(tasks: [t1, t2], blocks: blocks, goals: [], reflections: [checkIn])
        XCTAssertEqual(samples.count, 3)
        let times = EnergyReport.rank(samples, by: .timeOfDay, calendar: cal)
        XCTAssertEqual(times.map(\.label), ["Morning", "Afternoon"])
        let hours = EnergyReport.byHour(samples, calendar: cal)
        XCTAssertEqual(hours.first { $0.index == 9 }?.average, 1)
        XCTAssertEqual(hours.first { $0.index == 16 }?.average, -1)
    }

    func testDrainersAndBatchSuggestion() {
        var tasks: [TaskItem] = (0..<3).map { _ in TaskItem(title: "Expense report", estimateMinutes: 20, energy: .draining, now: d(1)) }
        tasks += (0..<2).map { TaskItem(title: "Sketch \($0)", estimateMinutes: 30, energy: .energizing, now: d(1)) }
        let blocks = tasks.prefix(2).enumerated().map { i, t in Block(title: t.title, taskId: t.id, start: d(1 + i, 9), end: d(1 + i, 10)) }
        let samples = EnergyReport.samples(tasks: tasks, blocks: blocks, goals: [], reflections: [])
        let drainers = EnergyReport.drainers(samples, blocks: blocks, now: d(3), calendar: cal)
        XCTAssertEqual(drainers.first?.title, "Expense report")
        XCTAssertEqual(drainers.first?.scheduled, 2)
        // Open draining tasks (one is unscheduled) + one more → batch on a workday.
        let open = TaskItem(title: "Receipts", estimateMinutes: 15, energy: .draining, now: d(1))
        let input = PlanningInput(interval: DateInterval(start: d(8), end: d(15)), now: d(8), calendar: cal,
                                  tasks: tasks + [open], blocks: blocks)
        let suggestions = EnergyReport.suggestions(samples, input: input)
        let batch = suggestions.first { $0.title.hasPrefix("Group ") }
        XCTAssertNotNil(batch)
        XCTAssertEqual(batch?.changeSet.ops.count, 2)
        XCTAssertTrue(batch?.changeSet.ops.allSatisfy { $0.kind == .add } ?? false)
        // Deterministic: same input, same output.
        XCTAssertEqual(EnergyReport.suggestions(samples, input: input).map(\.title), suggestions.map(\.title))
    }
}
