import DoBearCore
@testable import DoBearPlanner
import XCTest

/// Table-driven: every task state against every deterministic suggestion/planning path.
final class SuggestionRulesTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    /// Monday 2026-11-23 00:00 UTC.
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { monday.addingTimeInterval(Double(day * 1440 + hour * 60 + minute) * 60) }
    lazy var now = at(0, 8)

    // MARK: Fixture

    struct World {
        var goal: Goal
        var milestone: Milestone
        var target: TaskItem
        var tasks: [TaskItem]
        var goals: [Goal]
        var milestones: [Milestone]
        var blocks: [Block] = []
    }

    func world() -> World {
        let season = UUID()
        let goal = Goal(seasonId: season, title: "Mindset", priority: .must)
        let mark = Milestone(goalId: goal.id, title: "Habits", order: 0)
        var target = TaskItem(title: "Target", goalId: goal.id, milestoneId: mark.id, estimateMinutes: 60, dueDate: at(-1, 0))
        target.createdAt = at(-10, 0)
        return World(goal: goal, milestone: mark, target: target, tasks: [target], goals: [goal], milestones: [mark])
    }

    struct Case {
        let name: String
        let apply: (inout World, SuggestionRulesTests) -> Void
        /// Whether the target itself may be suggested / scheduled.
        let suggestable: Bool
        /// Top Thing may still pick a scheduled task.
        var topThingAllowed: Bool? = nil
    }

    lazy var cases: [Case] = [
        Case(name: "open", apply: { _, _ in }, suggestable: true),
        Case(name: "waiting", apply: { w, t in w.target = TaskRules.markWaiting(w.target, on: "Robin", until: t.at(3, 0)) }, suggestable: false),
        Case(name: "waiting, until passed", apply: { w, t in w.target = TaskRules.markWaiting(w.target, on: "Robin", until: t.at(-1, 0)) }, suggestable: true),
        Case(name: "locked", apply: { w, _ in
            let pre = TaskItem(title: "Pre", estimateMinutes: 30); w.tasks.append(pre); w.target.dependsOn = [pre.id]
        }, suggestable: false),
        Case(name: "unlocked (prereq done)", apply: { w, t in
            let pre = TaskItem(title: "Pre", completedAt: t.at(-1, 0)); w.tasks.append(pre); w.target.dependsOn = [pre.id]
        }, suggestable: true),
        Case(name: "skipped (sibling chosen)", apply: { w, t in
            let g = UUID(); var s = TaskItem(title: "Sib", completedAt: t.at(-1, 0)); s.choiceGroupId = g
            w.target.choiceGroupId = g; w.target.completedAt = t.at(-1, 0); w.target.skippedFor = s.id; w.tasks.append(s)
        }, suggestable: false),
        Case(name: "sibling already scheduled", apply: { w, t in
            let g = UUID(); var s = TaskItem(title: "Sib"); s.choiceGroupId = g; w.target.choiceGroupId = g; w.tasks.append(s)
            w.blocks.append(Block(title: "Sib", taskId: s.id, start: t.at(1, 9), end: t.at(1, 10)))
        }, suggestable: false),
        Case(name: "deleted", apply: { w, t in w.target.deletedAt = t.at(-1, 0) }, suggestable: false),
        Case(name: "done", apply: { w, t in w.target.completedAt = t.at(-1, 0) }, suggestable: false),
        Case(name: "goal tombstoned", apply: { w, t in w.goals[0].deletedAt = t.at(-1, 0) }, suggestable: false),
        Case(name: "milestone tombstoned", apply: { w, t in w.milestones[0].deletedAt = t.at(-1, 0) }, suggestable: false),
        Case(name: "already scheduled", apply: { w, t in
            w.blocks.append(Block(title: "Target", taskId: w.target.id, start: t.at(1, 9), end: t.at(1, 10)))
        }, suggestable: false, topThingAllowed: true),
        Case(name: "partly done", apply: { w, _ in w.target.progress = 0.5 }, suggestable: true),
    ]

    func build(_ c: Case) -> World {
        var w = world()
        c.apply(&w, self)
        w.tasks[0] = w.target
        return w
    }

    func input(_ w: World, interval: DateInterval? = nil) -> PlanningInput {
        var i = PlanningInput(interval: interval ?? DateInterval(start: monday, duration: 7 * 86400), now: now, calendar: cal,
                              preferences: PlannerPreferences(bufferMinutes: 0, freezeHorizonMinutes: 0),
                              tasks: w.tasks, goals: w.goals, blocks: w.blocks)
        i.milestones = w.milestones
        return i
    }

    // MARK: Core rule

    func testEligibilityTable() {
        for c in cases {
            let w = build(c)
            let rules = TaskRules.Eligibility(tasks: w.tasks, blocks: w.blocks, goals: w.goals, milestones: w.milestones, now: now)
            XCTAssertEqual(rules.suggestable(w.target), c.suggestable, c.name)
        }
    }

    // MARK: Top Thing and goal "Next"

    func testTopThingTable() {
        for c in cases {
            let w = build(c)
            let s = TopThingSuggester.suggest(goals: w.goals, milestones: w.milestones, tasks: w.tasks, progress: [:],
                                              today: now, freeMinutes: 480, calendar: cal, blocks: w.blocks)
            let expected = c.topThingAllowed ?? c.suggestable
            XCTAssertEqual(s?.taskId == w.target.id, expected, c.name)
        }
    }

    func testGoalNextLockedSuggestsPrerequisiteWithReason() {
        var w = world()
        let pre = TaskItem(title: "Book coach", estimateMinutes: 30)
        let deeper = TaskItem(title: "Get budget", estimateMinutes: 15)
        var preLocked = pre; preLocked.dependsOn = [deeper.id]
        w.target.dependsOn = [pre.id]
        w.tasks = [w.target, preLocked, deeper]
        let s = TopThingSuggester.suggest(goals: w.goals, milestones: w.milestones, tasks: w.tasks, progress: [:],
                                          today: now, freeMinutes: 480, calendar: cal)
        XCTAssertEqual(s?.taskId, deeper.id, "first unlocked prerequisite, depth first")
        XCTAssertEqual(s?.reason, "Unblocks Target")
        XCTAssertEqual(s?.unblocks, w.target.id)
        // A waiting prerequisite is never suggested.
        let waiting = TaskRules.markWaiting(deeper, on: "Bank", until: nil)
        XCTAssertNil(TopThingSuggester.suggest(goals: w.goals, milestones: w.milestones, tasks: [w.target, preLocked, waiting],
                                               progress: [:], today: now, freeMinutes: 480, calendar: cal))
    }

    func testTopThingPrefersPartlyDoneAndSkipsCompletedGoals() {
        var w = world()
        w.target.dueDate = nil
        var started = TaskItem(title: "Started", goalId: w.goal.id, milestoneId: w.milestone.id, estimateMinutes: 60)
        started.progress = 0.4; started.createdAt = at(0, 0)
        w.tasks = [w.target, started]
        let s = TopThingSuggester.suggest(goals: w.goals, milestones: w.milestones, tasks: w.tasks, progress: [:], today: now, freeMinutes: 480, calendar: cal)
        XCTAssertEqual(s?.taskId, started.id)
        var done = w.goals[0]; done.completedAt = at(-1, 0)
        XCTAssertNil(TopThingSuggester.suggest(goals: [done], milestones: w.milestones, tasks: w.tasks, progress: [:], today: now, freeMinutes: 480, calendar: cal))
    }

    // MARK: planWeek

    func testPlanWeekTable() {
        for c in cases {
            let w = build(c)
            let plan = Planner.planWeek(input: input(w))
            let placed = plan.changeSet.ops.compactMap(\.after).filter { $0.taskId == w.target.id }
            XCTAssertEqual(!placed.isEmpty, c.suggestable && c.name != "already scheduled", c.name)
            for b in placed {
                XCTAssertGreaterThanOrEqual(b.start, now, "never in the past (\(c.name))")
                XCTAssertTrue((2...6).contains(cal.component(.weekday, from: b.start)), "work day")
            }
            if c.name == "partly done" { XCTAssertEqual(placed.reduce(0) { $0 + $1.minutes }, 30, "remaining minutes") }
        }
    }

    func testPlanWeekOnePerChoiceGroupAndLockedPrereqScheduled() {
        let g = UUID()
        var a = TaskItem(title: "A", estimateMinutes: 30); a.choiceGroupId = g
        var b = TaskItem(title: "B", estimateMinutes: 30); b.choiceGroupId = g
        let pre = TaskItem(title: "Pre", estimateMinutes: 30)
        var locked = TaskItem(title: "Locked", estimateMinutes: 30); locked.dependsOn = [pre.id]
        var w = world(); w.tasks = [a, b, pre, locked]
        let ids = Set(Planner.planWeek(input: input(w)).changeSet.ops.compactMap(\.after?.taskId))
        XCTAssertEqual(ids.intersection([a.id, b.id]).count, 1)
        XCTAssertTrue(ids.contains(pre.id))
        XCTAssertFalse(ids.contains(locked.id))
    }

    func testPlanWeekRespectsRestDaysOvernightAndVisibleRangeIrrelevant() {
        var w = world(); w.target.dueDate = nil
        var i = input(w)
        i.preferences.restDays = [cal.startOfDay(for: now)]
        i.preferences.hours = WorkHours(startMinute: 22 * 60, endMinute: 2 * 60)
        i.preferences.lateHoursCountForPreviousDay = true
        let plan = Planner.planWeek(input: i)
        for b in plan.changeSet.ops.compactMap(\.after) {
            XCTAssertFalse(cal.isDate(b.start, inSameDayAs: now) && cal.component(.hour, from: b.start) >= 22, "not on the rest day")
            let h = cal.component(.hour, from: b.start)
            XCTAssertTrue(h >= 22 || h < 2, "inside overnight hours")
        }
        XCTAssertFalse(plan.changeSet.ops.isEmpty)
    }

    func testNoRoomGivesInfeasibleNotBadPlacement() {
        var w = world(); w.target.dueDate = nil
        w.blocks = (0..<7).map { Block(title: "Full", start: at($0, 9), end: at($0, 18), isPinned: true) }
        let plan = Planner.planWeek(input: input(w))
        XCTAssertTrue(plan.changeSet.ops.isEmpty)
        XCTAssertEqual(plan.infeasible, [w.target.id])
    }

    func testRolloverKeepsTopThingAndWaitingBlocks() {
        var w = world()
        var top = TaskItem(title: "Top", estimateMinutes: 60); top.topThingDay = cal.startOfDay(for: now)
        let waiting = TaskRules.markWaiting(TaskItem(title: "Wait"), on: "Robin", until: nil)
        let free = TaskItem(title: "Free", estimateMinutes: 60)
        w.tasks = [top, waiting, free]
        w.blocks = [Block(title: "Top", taskId: top.id, start: at(0, 15), end: at(0, 16)),
                    Block(title: "Wait", taskId: waiting.id, start: at(0, 16), end: at(0, 17)),
                    Block(title: "Free", taskId: free.id, start: at(0, 13), end: at(0, 14))]
        let moved = Set(Planner.rollover(input: input(w)).changeSet.ops.compactMap(\.before?.taskId))
        XCTAssertEqual(moved, [free.id])
    }

    // MARK: Rest day

    func testRestDayTable() {
        for c in cases where ["open", "waiting", "locked", "skipped (sibling chosen)"].contains(c.name) {
            var w = build(c)
            let block = Block(title: "Target", taskId: w.target.id, start: at(1, 10), end: at(1, 11))
            w.blocks.append(block)
            let cs = RestDay.propose(day: at(1, 0), input: input(w, interval: DateInterval(start: monday, duration: 9 * 86400))).changeSet
            let op = cs.ops.first { $0.before?.id == block.id }
            if c.suggestable {
                XCTAssertEqual(op?.kind, .move, c.name)
                XCTAssertFalse(cal.isDate(op!.after!.start, inSameDayAs: at(1, 0)), c.name)
            } else {
                // Waiting/locked go back to the inbox; a skipped (closed) task's block is left alone. Never moved.
                XCTAssertNotEqual(op?.kind, .move, "never scheduled elsewhere (\(c.name))")
                if c.name != "skipped (sibling chosen)" { XCTAssertEqual(op?.kind, .remove, c.name) }
            }
        }
    }

    // MARK: Recommendations

    func testRecommendationsTable() {
        for c in cases {
            let w = build(c)
            let history = DateInterval(start: at(-49, 0), end: now)
            let recs = InsightStats.recommendations(input: input(w), season: nil, milestones: w.milestones, history: history)
            let booked = recs.compactMap(\.changeSet).flatMap(\.ops).contains { $0.after?.taskId == w.target.id }
            XCTAssertEqual(booked, c.suggestable, c.name)
        }
    }

    func testCatchUpSkipsCompletedGoalsAndUsesPrereq() {
        let season = Season(title: "S", start: at(-60, 0), end: at(30, 0))
        var w = world()
        w.goals[0].seasonId = season.id
        w.goal = w.goals[0]
        w.blocks.append(Block(title: "Previous work", goalId: w.goal.id, start: at(-1, 9), end: at(-1, 10)))
        let pre = TaskItem(title: "Pre", estimateMinutes: 30)
        w.target.dependsOn = [pre.id]; w.target.dueDate = nil
        w.tasks = [w.target, pre]
        let history = DateInterval(start: at(-49, 0), end: now)
        let recs = InsightStats.recommendations(input: input(w), season: season, milestones: w.milestones, history: history)
        let catchUp = recs.first { $0.title.hasPrefix("Book time for") }
        XCTAssertNotNil(catchUp)
        XCTAssertEqual(catchUp?.changeSet?.ops.first?.after?.taskId, pre.id)
        XCTAssertTrue(catchUp?.detail.contains("unblocks Target") ?? false)
        w.goals[0].completedAt = at(-1, 0)
        let none = InsightStats.recommendations(input: input(w), season: season, milestones: w.milestones, history: history)
        XCTAssertNil(none.first { $0.title.hasPrefix("Book time for") })
    }

    /// Goal kinds: keep-up goals need a check-in, not a catch-up block, and stretch goals without a real task get no
    /// generic "Deep work" block; the goal log decides their status as it does on the goal page.
    func testCatchUpIsKindAware() {
        let season = Season(title: "S", start: at(-60, 0), end: at(30, 0))
        let history = DateInterval(start: at(-49, 0), end: now)
        var keep = Goal(seasonId: season.id, title: "Sleep")
        keep.kind = .keepUp
        keep.bandMin = 7
        let misses = [5.0, 6.0].enumerated().map {
            GoalLogEntry(goalId: keep.id, kind: .checkIn, date: at(-2 + $0.offset, 0), value: $0.element)
        }
        var stretch = Goal(seasonId: season.id, title: "Speak up")
        stretch.kind = .stretch
        stretch.targetValue = 3
        let attempt = GoalLogEntry(goalId: stretch.id, kind: .attempt, date: at(-20, 0))
        var w = world()
        w.goals = [keep, stretch]
        w.tasks = []
        w.milestones = []
        let recs = InsightStats.recommendations(input: input(w), season: season, milestones: [], history: history,
                                                log: misses + [attempt])
        XCTAssertNil(recs.first { $0.title.hasPrefix("Book time for") }, recs.map(\.title).joined(separator: ", "))
    }

    func testCatchUpNoRoomAndPrivacyFlag() {
        let season = Season(title: "S", start: at(-60, 0), end: at(30, 0))
        var w = world()
        w.goals[0].seasonId = season.id; w.goals[0].isPrivate = true
        w.tasks.append(TaskItem(title: "First step", goalId: w.goals[0].id, completedAt: at(-1, 9)))
        w.target.dueDate = nil
        let history = DateInterval(start: at(-49, 0), end: now)
        let recs = InsightStats.recommendations(input: input(w), season: season, milestones: w.milestones, history: history)
        XCTAssertTrue(recs.first { $0.title.hasPrefix("Book time for") }?.touchesPrivate ?? false, "private goal never reaches the coach")
        w.blocks = (0..<8).map { Block(title: "Full", start: at($0, 0), end: at($0 + 1, 0), isPinned: true) }
        let full = InsightStats.recommendations(input: input(w), season: season, milestones: w.milestones, history: history)
        XCTAssertNotNil(full.first { $0.title == "No free time this week" })
    }

    // MARK: Habits

    func testHabitTasksNotOnRestDays() {
        let h = Habit(title: "Run", schedule: .daily)
        XCTAssertTrue(HabitTasks.plan(habits: [h], tasks: [], today: now, calendar: cal, restDays: [cal.startOfDay(for: now)]).isEmpty)
        XCTAssertEqual(HabitTasks.plan(habits: [h], tasks: [], today: now, calendar: cal, restDays: []).count, 1)
    }
}
