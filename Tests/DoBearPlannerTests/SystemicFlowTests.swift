import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// The whole-class fixes from the audit (§3): one planner entry point, one completion flow, feedback read from the
/// data, the new-user defaults, and a planner run across awkward real-world calendars.
final class PlannerServiceScopeTests: XCTestCase {
    func cal(_ tz: String = "Europe/London", sundayStart: Bool = false) -> Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!; c.firstWeekday = sundayStart ? 1 : 2; return c
    }
    func date(_ c: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date { c.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    func service(_ p: PlannerPreferences, _ c: Calendar, now: Date) -> PlannerService {
        PlannerService(preferences: p, calendar: c, now: now) { PlanningInput(interval: $0, now: now, calendar: c, preferences: p) }
    }

    /// One row per scope and calendar: (case, preferences, now, scope, expected start, expected end).
    func testScopesAcrossCalendars() {
        let c = cal()
        var sunThu = PlannerPreferences(); sunThu.workDays = [1, 2, 3, 4, 5]
        var overnight = PlannerPreferences(hours: WorkHours(startMinute: 600, endMinute: 120))
        overnight.workDays = Set(1...7)
        overnight.lateHoursCountForPreviousDay = true
        var restTomorrow = PlannerPreferences()
        restTomorrow.restDays = [date(c, 2026, 12, 15)]
        let thu = date(c, 2026, 12, 17, 15), mon = date(c, 2026, 12, 14, 10)
        let rows: [(String, PlannerPreferences, Date, PlannerService.Scope, Date, Date)] = [
            // A work day is the whole calendar day, shifted by any hours that run past midnight.
            ("today", PlannerPreferences(), mon, .today, date(c, 2026, 12, 14), date(c, 2026, 12, 15)),
            ("Sun–Thu: after Thursday comes Sunday", sunThu, thu, .nextWorkDay(after: thu), date(c, 2026, 12, 20), date(c, 2026, 12, 21)),
            ("Mon–Fri: after Thursday comes Friday", PlannerPreferences(), thu, .nextWorkDay(after: thu), date(c, 2026, 12, 18), date(c, 2026, 12, 19)),
            ("rest day tomorrow is skipped", restTomorrow, mon, .nextWorkDay(after: mon), date(c, 2026, 12, 16), date(c, 2026, 12, 17)),
            ("01:00 still belongs to yesterday's overnight day", overnight, date(c, 2026, 12, 15, 1), .today,
             date(c, 2026, 12, 14, 2), date(c, 2026, 12, 15, 2)),
        ]
        for (name, p, now, scope, start, end) in rows {
            let r = service(p, c, now: now).interval(scope)
            XCTAssertEqual(r.start, start, name); XCTAssertEqual(r.end, end, name)
        }
    }

    func testWeekFollowsWeekStart() {
        let wed = date(cal(), 2026, 12, 16, 12)
        XCTAssertEqual(service(.init(), cal(), now: wed).interval(.week(wed)).start, date(cal(), 2026, 12, 14))
        let sun = cal(sundayStart: true)
        XCTAssertEqual(service(.init(), sun, now: wed).interval(.week(wed)).start, date(sun, 2026, 12, 13))
    }

    func testDSTWeekWorkDayKeepsClockTimes() {
        let c = cal()   // UK clocks go back on 25 Oct 2026
        let day = date(c, 2026, 10, 25, 12)
        let r = service(.init(), c, now: day).interval(.today)
        XCTAssertEqual(c.component(.hour, from: r.start), 0)
        XCTAssertEqual(r.duration, 25 * 3600)   // the day the clocks go back has 25 hours
        let window = PlannerPreferences().hours.window(on: r.start, calendar: c)
        XCTAssertEqual(c.component(.hour, from: window.start), 9)
        XCTAssertEqual(c.component(.hour, from: window.end), 18)
    }
}

final class CompletionFlowTests: XCTestCase {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func fixture() -> (AppData, TaskItem, Block) {
        var d = AppData()
        let g = Goal(title: "Example goal")
        let m = Milestone(goalId: g.id, title: "Only milestone")
        let t = TaskItem(title: "Write report", goalId: g.id, milestoneId: m.id, estimateMinutes: 60)
        let b = Block(title: t.title, taskId: t.id, goalId: g.id, start: now.addingTimeInterval(-3600), end: now)
        d.goals = [g]; d.milestones = [m]; d.tasks = [t]; d.blocks = [b]
        return (d, t, b)
    }

    /// Ticking the block and ticking the task leave the task and block in the same state.
    func testBlockAndTaskTickAgree() {
        var (a, t, b) = fixture()
        var bData = a
        CompletionFlow.setTaskDone(t.id, done: true, in: &a, now: now)
        CompletionFlow.setBlockDone(b.id, done: true, in: &bData, now: now)
        XCTAssertTrue(a.tasks[0].isDone); XCTAssertTrue(bData.tasks[0].isDone)
        XCTAssertNotNil(a.blocks[0].completedAt); XCTAssertNotNil(bData.blocks[0].completedAt)
        XCTAssertTrue(a.milestones[0].isDone); XCTAssertTrue(bData.milestones[0].isDone)
    }

    func testBlockTickCreditsTimeAndReopenRemovesIt() {
        var (d, _, b) = fixture()
        CompletionFlow.setBlockDone(b.id, done: true, in: &d, now: now)
        XCTAssertEqual(d.sessions.filter { $0.credited == true && $0.deletedAt == nil }.count, 1)
        CompletionFlow.setBlockDone(b.id, done: false, in: &d, now: now)
        XCTAssertEqual(d.sessions.filter { $0.credited == true && $0.deletedAt == nil }.count, 0)
        XCTAssertFalse(d.tasks[0].isDone)
    }

    func testAlreadyDoneBlockIsNotRedated() {
        var (d, _, b) = fixture()
        CompletionFlow.setBlockDone(b.id, done: true, in: &d, now: now)
        let first = d.blocks[0].completedAt
        CompletionFlow.setBlockDone(b.id, done: true, in: &d, now: now.addingTimeInterval(500))
        XCTAssertEqual(d.blocks[0].completedAt, first)
    }

    /// One undo step reverses the whole tick: task, block, milestone and credit.
    @MainActor func testOneUndoStepPerTick() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = DataStore(fileURL: url, buildTag: nil)
        let (d, _, b) = fixture()
        store.mutate(undoable: false) { $0 = d }
        store.mutate { CompletionFlow.setBlockDone(b.id, done: true, in: &$0, now: now) }
        XCTAssertTrue(store.data.tasks[0].isDone)
        store.undo()
        XCTAssertFalse(store.data.tasks[0].isDone)
        XCTAssertNil(store.data.blocks[0].completedAt)
        XCTAssertFalse(store.data.milestones[0].isDone)
        XCTAssertEqual(store.data.sessions.filter { $0.deletedAt == nil }.count, 0)
    }
}

final class CompletionDiffTests: XCTestCase {
    func testBiggestEventFirstAndBackgroundFieldsIgnored() {
        let now = Date()
        var before = AppData()
        let g = Goal(title: "G"); let m = Milestone(goalId: g.id, title: "M")
        let t = TaskItem(title: "T", goalId: g.id, milestoneId: m.id)
        before.goals = [g]; before.milestones = [m]; before.tasks = [t]
        var after = before
        CompletionFlow.setTaskDone(t.id, done: true, in: &after, now: now)
        let kinds = CompletionDiff.events(before: before, after: after).map(\.kind)
        XCTAssertEqual(kinds.first, .goal)
        XCTAssertTrue(kinds.contains(.task)); XCTAssertTrue(kinds.contains(.milestone))
        var renamed = before; renamed.tasks[0].title = "Renamed"
        XCTAssertTrue(CompletionDiff.events(before: before, after: renamed).isEmpty)
    }

    func testPartAndHabit() {
        var before = AppData()
        before.tasks = [TaskItem(title: "T", subtasks: [Subtask(title: "a"), Subtask(title: "b")])]
        var h = Habit(title: "Stretch"); h.target = .check; h.targetValue = 1
        before.habits = [h]
        var after = before
        after.tasks[0].subtasks[0].isDone = true
        let day = Calendar.current.startOfDay(for: Date())   // lint:ok fixed test day
        after.habits![0].completions[day] = 1
        let kinds = Set(CompletionDiff.events(before: before, after: after).map(\.kind))
        XCTAssertEqual(kinds, [.part, .habit])
    }
}

final class DefaultsAndLocaleTests: XCTestCase {
    func calendar(_ locale: String) -> Calendar {
        var c = Calendar(identifier: .gregorian); c.locale = Locale(identifier: locale); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }

    func testNewUserWorkDaysFollowTheLocalWeekend() {
        XCTAssertEqual(Defaults.workDays(calendar: calendar("en_GB")), [2, 3, 4, 5, 6])
        XCTAssertEqual(Defaults.workDays(calendar: calendar("de_DE")), [2, 3, 4, 5, 6])
        XCTAssertEqual(Defaults.workDays(calendar: calendar("ar_SA")), [1, 2, 3, 4, 5])   // Fri–Sat weekend
        XCTAssertEqual(Defaults.workDays(calendar: calendar("he_IL")), [1, 2, 3, 4, 5])
    }

    func testDefaultsAreNeutral() {
        XCTAssertEqual(Defaults.calendarName, "DoBear")
        XCTAssertEqual(WorkHours(), WorkHours(startMinute: 540, endMinute: 1080))
        XCTAssertTrue(PlannerPreferences().workDayShiftMinutes == 0)   // 9–18 has no overnight spill
        var late = PlannerPreferences(hours: WorkHours(startMinute: 600, endMinute: 120))
        XCTAssertEqual(late.workDayShiftMinutes, 0)   // off until the user turns it on
        late.lateHoursCountForPreviousDay = true
        XCTAssertEqual(late.workDayShiftMinutes, 120)
    }

    func testAppCalendarTodayFollowsAfterMidnight() {
        let saved = AppCalendar.preferences
        defer { AppCalendar.preferences = saved }
        AppCalendar.preferences = PlannerPreferences(hours: WorkHours(startMinute: 600, endMinute: 120), lateHoursCountForPreviousDay: true)
        let c = AppCalendar.current
        let oneAM = c.date(bySettingHour: 1, minute: 0, second: 0, of: Date())!
        XCTAssertEqual(AppCalendar.today(now: oneAM), c.date(byAdding: .day, value: -1, to: c.startOfDay(for: oneAM)))
        AppCalendar.preferences = PlannerPreferences()
        XCTAssertEqual(AppCalendar.today(now: oneAM), c.startOfDay(for: oneAM))
    }
}

/// The planner on awkward real-world setups: nothing crashes, nothing overlaps, everything stays inside work hours.
final class RealCalendarPlannerTests: XCTestCase {
    func run(_ p: PlannerPreferences, calendar c: Calendar, now: Date, tasks: Int, goals: Int) -> [Block] {
        let gs = (0..<goals).map { Goal(title: "Goal \($0)", colorIndex: $0 % 8) }
        let ts = (0..<tasks).map { i in TaskItem(title: "Task \(i)", goalId: gs.isEmpty ? nil : gs[i % gs.count].id, estimateMinutes: 30 + (i % 4) * 15) }
        let svc = PlannerService(preferences: p, calendar: c, now: now) { r in
            PlanningInput(interval: r, now: now, calendar: c, preferences: p, tasks: ts, goals: gs)
        }
        let plan = svc.plan(.week(now), .fill)
        return plan.changeSet.ops.compactMap(\.after)
    }

    func check(_ blocks: [Block], _ p: PlannerPreferences, _ c: Calendar, _ name: String) {
        let sorted = blocks.sorted { $0.start < $1.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, "\(name): overlap") }
        for b in blocks {
            // The hours after midnight belong to the evening before, whichever day they count for.
            let day = c.startOfDay(for: b.start), eve = c.date(byAdding: .day, value: -1, to: day)!
            XCTAssertTrue([day, eve].contains { d in
                let window = p.hours.window(on: d, calendar: c)
                return p.isWorking(d, calendar: c) && window.start <= b.start && b.end <= window.end
            }, "\(name): outside work hours or on a day off")
        }
    }

    func testAwkwardSetups() {
        var london = Calendar(identifier: .gregorian); london.timeZone = TimeZone(identifier: "Europe/London")!; london.firstWeekday = 2
        var sunday = london; sunday.firstWeekday = 1
        let monday = london.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8))!
        let dstMonday = london.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 8))!
        var sunThu = PlannerPreferences(); sunThu.workDays = [1, 2, 3, 4, 5]
        var overnight = PlannerPreferences(hours: WorkHours(startMinute: 600, endMinute: 120)); overnight.workDays = Set(1...7)
        var rest = PlannerPreferences(); rest.restDays = [london.date(from: DateComponents(year: 2026, month: 12, day: 15))!]
        let cases: [(String, PlannerPreferences, Calendar, Date, Int, Int)] = [
            ("empty store", .init(), london, monday, 0, 0),
            ("Sun–Thu week", sunThu, london, monday, 20, 3),
            ("Sunday week start", .init(), sunday, monday, 20, 3),
            ("overnight hours", overnight, london, monday, 20, 3),
            ("DST week", .init(), london, dstMonday, 20, 3),
            ("rest day tomorrow", rest, london, monday, 20, 3),
            ("300 tasks, 15 goals", .init(), london, monday, 300, 15),
        ]
        for (name, p, c, now, tasks, goals) in cases {
            let blocks = run(p, calendar: c, now: now, tasks: tasks, goals: goals)
            if tasks == 0 { XCTAssertTrue(blocks.isEmpty, name) } else { XCTAssertFalse(blocks.isEmpty, name) }
            check(blocks, p, c, name)
        }
    }
}

extension PlannerServiceScopeTests {
    func testRestDayAfterMidnightClockChange() {
        let c = cal("America/Santiago")
        let sunday = date(c, 2026, 9, 6, 12), monday = date(c, 2026, 9, 7)
        var p = PlannerPreferences()
        p.workDays = [2]
        p.restDays = [monday]
        let range = DateInterval(start: c.startOfDay(for: sunday), end: date(c, 2026, 9, 8))
        XCTAssertTrue(FreeTime.intervals(input: PlanningInput(interval: range, now: sunday, calendar: c, preferences: p)).isEmpty)
    }
}

extension RealCalendarPlannerTests {
    func testSeededCrowdedWeeks() {
        var seed: UInt64 = 105
        func roll(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % n
        }
        for i in 0..<24 {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: ["Europe/London", "America/New_York", "Asia/Kolkata"][i % 3])!
            c.firstWeekday = 1 + i % 2
            let (year, month, day) = [(2026, 12, 31), (2028, 2, 29), (2026, 3, 29), (2026, 11, 1)][i % 4]
            let now = c.date(from: DateComponents(year: year, month: month, day: day, hour: 8))!
            let week = c.dateInterval(of: .weekOfYear, for: now)!
            var p = PlannerPreferences()
            p.workDays = i == 0 ? [] : i % 3 == 1 ? [c.component(.weekday, from: now)] : Set(1...7)
            p.hours = i % 2 == 0 ? WorkHours(startMinute: 1200, endMinute: 120)
                : WorkHours(startMinute: 540, endMinute: i == 1 ? 555 : 720)
            let count = i == 1 ? 2000 : i == 2 ? 1 : 12
            let tasks = (0..<count).map { j in
                TaskItem(title: "Job \(j)", estimateMinutes: [15, 30, 60, 600][roll(4)], dueDate: j % 5 == 0 ? now - 3600 : nil, now: now)
            }
            let start = p.hours.window(on: now, calendar: c).start
            let events = (0..<(i == 1 ? 0 : 3)).map { j in
                ExternalEvent(id: String(j), calendarId: "c", calendarTitle: "c", title: "Busy",
                              start: start + Double(roll(60)) * 60, end: start + 5400, isAllDay: false, isPrivate: false)
            }
            let pin = Block(title: "Fixed", start: start + 6000, end: start + 7200, isPinned: true)
            var input = PlanningInput(interval: week, now: now, calendar: c, preferences: p, tasks: tasks, blocks: [pin], events: events)
            let plan = Planner.planWeek(input: input).changeSet
            let added = plan.ops.compactMap(\.after)
            XCTAssertTrue(plan.ops.allSatisfy { $0.before == nil })
            if i == 1 { XCTAssertEqual(added.count, 1) }
            check(added, p, c, "week \(i)")
            for b in added {
                XCTAssertTrue(b.start >= now && b.end <= week.end)
                XCTAssertTrue(b.start >= pin.end || b.end <= pin.start)
                XCTAssertFalse(events.contains { $0.start < b.end && $0.end > b.start })
            }
            for t in tasks {
                XCTAssertLessThanOrEqual(added.filter { $0.taskId == t.id }.reduce(0) { $0 + $1.minutes }, t.estimateMinutes)
            }
            XCTAssertEqual(added.map(\.id), Planner.planWeek(input: input).changeSet.ops.compactMap { $0.after?.id })
            input.blocks += added
            XCTAssertTrue(Planner.planWeek(input: input).changeSet.ops.isEmpty, "week \(i)")
        }
    }
}

extension PlannerServiceScopeTests {
    func testAutomaticReplanCannotPushAnUpcomingStep() {
        let c = cal(), now = date(c, 2026, 12, 31, 11)
        let a = TaskItem(title: "Draft", estimateMinutes: 60)
        var b = TaskItem(title: "Send", estimateMinutes: 30)
        b.dependsOn = [a.id]
        let missed = Block(title: a.title, taskId: a.id, start: now - 7200, end: now - 3600)
        let next = Block(title: b.title, taskId: b.id, start: now + 1800, end: now + 3600)
        let tasks = [a, b]
        let svc = PlannerService(preferences: .init(), calendar: c, now: now) {
            PlanningInput(interval: $0, now: now, calendar: c, tasks: tasks, blocks: [missed, next])
        }
        let plan = svc.plan(.today, .automatic(rollover: false))
        XCTAssertFalse(plan.changeSet.ops.contains { $0.before?.id == next.id })
        XCTAssertTrue(plan.changeSet.ops.compactMap(\.after).allSatisfy { $0.end <= next.start })
        let rollover = svc.plan(.today, .automatic(rollover: true))
        XCTAssertFalse(rollover.changeSet.ops.contains { $0.after?.taskId == a.id })

        let later = Block(title: b.title, taskId: b.id, start: now + 14400, end: now + 16200)
        let room = PlannerService(preferences: .init(), calendar: c, now: now) {
            PlanningInput(interval: $0, now: now, calendar: c, tasks: tasks, blocks: [missed, later])
        }
        let moved = room.plan(.today, .automatic(rollover: false)).changeSet.ops.compactMap(\.after)
        XCTAssertEqual(moved.map(\.id), [missed.id])
        XCTAssertTrue(moved.allSatisfy { $0.end <= later.start })
    }
}
