import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Owner rule: Replan also takes unticked blocks off previous days. Each moves to the earliest free slot from now
/// (exact length, never split); with no room in the horizon it goes back to the inbox (a remove op; the task stays).
@MainActor final class ReplanPastDaysTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; c.firstWeekday = 2; return c }()
    func ist(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))! }

    /// Thu 26 Nov 2026, 14:00, hours 11:00–19:00 Mon–Fri, no buffer or freeze.
    func input(_ tasks: [TaskItem], _ blocks: [Block], now: Date? = nil) -> (day: PlanningInput, week: PlanningInput) {
        var prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 660, endMinute: 1140))
        prefs.bufferMinutes = 0; prefs.freezeHorizonMinutes = 0; prefs.minChunkMinutes = 25
        let now = now ?? ist(26, 14)
        let wd = prefs.workDay(for: prefs.anchorDay(containing: now, calendar: cal), calendar: cal)
        let day = PlanningInput(interval: wd, now: now, calendar: cal, preferences: prefs, tasks: tasks, blocks: blocks)
        var week = day; week.interval = cal.dateInterval(of: .weekOfYear, for: now)!
        return (day, week)
    }
    func item(_ title: String, _ a: Date, _ b: Date) -> (TaskItem, Block) {
        let t = TaskItem(title: title, estimateMinutes: Int(b.timeIntervalSince(a) / 60))
        return (t, Block(title: title, taskId: t.id, kind: .task, start: a, end: b))
    }

    func testUntickedBlockFromYesterdayMovesToTodaysFreeSlot() {
        // The year shows only for another year, so the day this runs on must not matter.
        TimeFormat.nowOverride = ist(26, 14)
        defer { TimeFormat.nowOverride = nil }
        let (t, b) = item("Essay", ist(25, 15), ist(25, 16))
        let (day, week) = input([t], [b])
        for result in [Planner.replanDay(input: day), Planner.replanWeek(day: day, week: week)] {
            let op = result.changeSet.ops.first { $0.before?.id == b.id }
            XCTAssertEqual(op?.kind, .move)
            XCTAssertEqual(op?.after?.start, ist(26, 14))
            XCTAssertEqual(op?.after?.duration, b.duration)
            XCTAssertEqual(op?.reason, "Missed Wed 25 Nov")
        }
    }

    func testPinnedPastBlockIsOfferedAsAMove() {
        var (t, b) = item("Pinned", ist(25, 15), ist(25, 16)); b.isPinned = true
        let op = Planner.replanDay(input: input([t], [b]).day).changeSet.ops.first
        XCTAssertEqual(op?.kind, .move); XCTAssertEqual(op?.before?.id, b.id)
    }

    func testPastBeforeTodayOldestFirst() {
        let old = item("Old", ist(23, 12), ist(23, 13)), yest = item("Yesterday", ist(25, 12), ist(25, 13))
        let today = item("Today", ist(26, 12), ist(26, 13))
        let ops = Planner.replanDay(input: input([old.0, yest.0, today.0], [today.1, yest.1, old.1]).day).changeSet.ops
        XCTAssertEqual(ops.map { $0.before!.title }, ["Old", "Yesterday", "Today"])
        XCTAssertEqual(ops.map { $0.after!.start }, [ist(26, 14), ist(26, 15), ist(26, 16)])
    }

    /// Deadline first, then Core goals, then Secondary goals, then loose tasks, however early each was missed.
    func testMissedCoreGoalWorkGoesBeforeSecondaryAndLooseWork() {
        let core = Goal(title: "Degree", priority: .must), side = Goal(title: "Piano", priority: .worth)
        let loose = item("Loose", ist(23, 12), ist(23, 13))
        var second = item("Secondary", ist(23, 14), ist(23, 15))
        var first = item("Core", ist(25, 12), ist(25, 13)), due = item("Due", ist(25, 14), ist(25, 15))
        second.0.goalId = side.id; second.1.goalId = side.id
        first.0.goalId = core.id; first.1.goalId = nil // the task alone names the goal
        due.0.dueDate = ist(28, 0)
        var day = input([loose.0, second.0, first.0, due.0], [loose.1, second.1, first.1, due.1]).day
        day.goals = [side, core]
        let ops = Planner.replanDay(input: day).changeSet.ops
        XCTAssertEqual(ops.filter { $0.after != nil }.sorted { $0.after!.start < $1.after!.start }.map { $0.before!.title }, ["Due", "Core", "Secondary", "Loose"])
    }

    /// Focus hours 15:00–17:00: a new plan puts tiring work and Core work there, not simply in the first gap.
    func testNewPlansPutHardWorkInFocusHours() {
        for week in [false, true] {
            let core = Goal(title: "Degree", priority: .must)
            var hard = TaskItem(title: "Hard", estimateMinutes: 60); hard.goalId = core.id; hard.energy = .draining
            let d = input([hard], [], now: ist(26, 11))
            var i = week ? d.week : d.day; i.goals = [core]
            i.preferences.deepWorkStartMinute = 900; i.preferences.deepWorkEndMinute = 1020
            let plan = week ? Planner.planWeek(input: i) : Planner.planDay(input: i)
            XCTAssertEqual(plan.changeSet.ops.compactMap(\.after).map(\.start), [ist(26, 15)], week ? "week" : "day")
        }
    }

    /// The Plan today and Plan week buttons, each over its own period: tiring and Core work get the focus hours (15:00 to
    /// 17:00), a small errand stays out of them, and Plan today uses today's other hours too.
    func testPlanButtonsKeepFocusHoursForGoalWork() {
        let core = Goal(title: "Degree", priority: .must), side = Goal(title: "Piano", priority: .worth)
        func task(_ title: String, _ goal: Goal?, _ minutes: Int = 60, _ energy: EnergyTag? = nil, _ n: Double) -> TaskItem {
            var t = TaskItem(title: title, estimateMinutes: minutes, now: ist(20, 9).addingTimeInterval(n)); t.goalId = goal?.id; t.energy = energy; return t
        }
        let tasks = [task("Errand", nil, 30, nil, 0), task("Side", side, 60, nil, 1), task("Core", core, 60, nil, 2), task("Hard core", core, 60, .draining, 3)]
        for today in [true, false] {
            let d = input(tasks, [], now: ist(26, 11))
            var a = d.day; a.goals = [side, core]
            a.preferences.deepWorkStartMinute = 900; a.preferences.deepWorkEndMinute = 1020
            var b = a; if !today { b.interval = d.week.interval }
            let plan = Planner.replanWeek(day: a, week: b, picked: true, todayOnly: today)
            let at = Dictionary(plan.changeSet.ops.compactMap(\.after).map { ($0.title, $0.start) }, uniquingKeysWith: { x, _ in x })
            XCTAssertEqual(at["Hard core"], ist(26, 15))
            // The mixed style gives one goal several days when it has the week.
            XCTAssertEqual(at["Core"], today ? ist(26, 16) : ist(27, 15))
            XCTAssertEqual(at.count, 4)
            XCTAssertFalse((15..<17).contains(cal.component(.hour, from: at["Errand"]!)), "errands leave the focus hours alone")
            if today { XCTAssertTrue(at.values.allSatisfy { cal.isDate($0, inSameDayAs: ist(26, 11)) }) }
        }
        // With no goal work to make room for, an errand may use them; a longer loose task always may.
        var alone = input([tasks[0]], [], now: ist(26, 11)).day
        alone.preferences.deepWorkStartMinute = 900; alone.preferences.deepWorkEndMinute = 1020
        XCTAssertEqual(Planner.replanWeek(day: alone, week: alone, picked: true, todayOnly: true).changeSet.ops.first?.after?.start, ist(26, 15))
    }

    /// Research that an introduction due today is waiting for comes first thing, so there is time left to write it.
    func testWorkATaskDueTodayWaitsForComesEarly() {
        let core = Goal(title: "Degree", priority: .must)
        func task(_ title: String, _ minutes: Int, _ due: Date?, _ goal: Goal?) -> TaskItem {
            var t = TaskItem(title: title, estimateMinutes: minutes, dueDate: due, now: ist(20, 9)); t.goalId = goal?.id; return t
        }
        let research = task("Research", 45, ist(26, 18), core), strings = task("Buy strings", 25, ist(28, 18), nil)
        for (due, early) in [(ist(26, 18), true), (ist(28, 18), false)] {
            var intro = task("Introduction", 30, due, core); intro.dependsOn = [research.id]
            var a = input([strings, research, intro], [], now: ist(26, 11)).day; a.goals = [core]
            a.preferences.deepWorkStartMinute = 900; a.preferences.deepWorkEndMinute = 1020
            let ops = Planner.replanWeek(day: a, week: a, picked: true, todayOnly: true).changeSet.ops.compactMap(\.after)
            XCTAssertEqual(ops.first { $0.title == "Research" }?.start, early ? ist(26, 11) : ist(26, 15))
        }
    }

    func testNoRoomInHorizonGoesBackToInboxAndAcceptApplies() throws {
        // 3h from 2 days ago; only 2h of hours a day (17:00–19:00), so it never fits whole.
        var (t, b) = item("Deep work", ist(24, 12), ist(24, 15))
        t.estimateMinutes = 60 // A shorter estimate must not re-add the task during this review.
        var (day, week) = input([t], [b])
        day.preferences.hours = WorkHours(startMinute: 1020, endMinute: 1140); week.preferences = day.preferences
        let result = Planner.replanWeek(day: day, week: week)
        let op = try XCTUnwrap(result.changeSet.ops.first { $0.before?.id == b.id })
        XCTAssertEqual(op.kind, .remove); XCTAssertNil(op.after); XCTAssertEqual(op.reason, "Back to Unsorted")
        XCTAssertFalse(result.changeSet.ops.contains { $0.after?.taskId == t.id }, "not re-added")

        // Accept (the bar's Keep): the block is tombstoned, the task is kept and unscheduled → Inbox.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("replan-past-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        store.mutate { d in d.tasks = [t]; d.blocks = [b] }
        store.propose(result.changeSet)
        let cs = BlockLength.enforce(store.pendingChangeSet!, tasks: store.data.tasks)
        let check = ChangeSetAcceptance.evaluate(cs.ops, source: cs.source, blocks: store.blocks, events: [])
        XCTAssertTrue(check.skipped.isEmpty)
        store.apply(cs, only: check.acceptedIds)
        XCTAssertNil(store.block(b.id))
        XCTAssertEqual(store.tasks.map(\.id), [t.id])
        let scheduled = Set(store.blocks.filter { $0.completedAt == nil }.compactMap(\.taskId))
        let inbox = HabitTasks.inbox(store.tasks.filter { !$0.isDone && !scheduled.contains($0.id) }, allTasks: store.tasks,
                                     blocks: store.blocks, day: cal.dateInterval(of: .day, for: day.now)!)
        XCTAssertEqual(inbox.map(\.id), [t.id])
    }

    func testTickedPastBlockIsUntouched() {
        var (t, b) = item("Done block", ist(25, 15), ist(25, 16)); b.completedAt = ist(25, 16)
        let (day, week) = input([t], [b])
        XCTAssertTrue(Planner.replanDay(input: day).changeSet.isEmpty)
        XCTAssertFalse(Planner.replanWeek(day: day, week: week).changeSet.ops.contains { $0.before?.id == b.id })
    }

    func testDoneTasksPastBlockIsUntouched() {
        var (t, b) = item("Finished", ist(25, 15), ist(25, 16)); t.completedAt = ist(25, 16)
        let (day, week) = input([t], [b])
        XCTAssertTrue(Planner.replanDay(input: day).changeSet.isEmpty)
        XCTAssertFalse(Planner.replanWeek(day: day, week: week).changeSet.ops.contains { $0.before?.id == b.id })
    }

    func testDeletedTaskAndRunningSessionHoldThePastBlock() {
        let gone = item("Deleted", ist(25, 12), ist(25, 13)), live = item("Running", ist(25, 18), ist(25, 19))
        var deleted = gone.0; deleted.deletedAt = ist(25, 20)
        var (day, _) = input([deleted, live.0], [gone.1, live.1])
        day.sessions = [FocusSession(title: "Running", blockId: live.1.id, start: ist(25, 18), plannedMinutes: 60)]
        XCTAssertTrue(Planner.replanDay(input: day).changeSet.isEmpty)
    }

    func testMissedDailyHabitFromYesterdayIsNotCarriedForward() {
        let habit = Habit(title: "Meditate")
        var t = TaskItem(title: "Meditate", estimateMinutes: 20, dueDate: cal.startOfDay(for: ist(25, 0)))
        t.habitId = habit.id
        let b = Block(title: "Meditate", taskId: t.id, kind: .task, start: ist(25, 12), end: ist(25, 12, 20))
        var (day, week) = input([t], [b]); day.habits = [habit]; week.habits = [habit]
        for result in [Planner.replanDay(input: day), Planner.replanWeek(day: day, week: week)] {
            XCTAssertFalse(result.changeSet.ops.contains { $0.before?.id == b.id || $0.after?.taskId == t.id })
        }
    }

    /// Missed weeks ago: back to the list, unless its date is still ahead.
    func testOlderMissedTaskGoesBackToTheListUnlessItIsStillDue() {
        let (t, b) = item("Ancient", ist(1, 12), ist(1, 13))
        let day = input([t], [b]).day
        XCTAssertEqual(Planner.replanDay(input: day).changeSet.ops.map(\.kind), [.remove])
        var due = t; due.dueDate = ist(28, 0)
        XCTAssertEqual(Planner.replanDay(input: input([due], [b]).day).changeSet.ops.first?.after?.start, ist(26, 14))
        XCTAssertTrue(Planner.replanDay(input: day, includePastDays: false).changeSet.isEmpty)
    }

    /// Look-back cap: unticked blocks older than `replanLookBackDays` are abandoned history and never reach the review.
    func testBlocksOlderThanLookBackAreLeftAlone() {
        let workDayStart = input([], []).day.interval.start
        let edge = cal.date(byAdding: .day, value: -Planner.replanLookBackDays, to: workDayStart)!.addingTimeInterval(12 * 3600)
        let inside = item("Recent", edge, edge.addingTimeInterval(1800))
        let outside = item("Abandoned", edge.addingTimeInterval(-86400), edge.addingTimeInterval(-86400 + 1800))
        let (day, week) = input([inside.0, outside.0], [inside.1, outside.1])
        for result in [Planner.replanDay(input: day), Planner.replanWeek(day: day, week: week)] {
            XCTAssertTrue(result.changeSet.ops.contains { $0.before?.id == inside.1.id })
            XCTAssertFalse(result.changeSet.ops.contains { $0.before?.id == outside.1.id || $0.after?.taskId == outside.0.id })
        }
    }

    /// Thousands of months-old blocks: the review only holds the look-back window and stays quick.
    func testLargeOldHistoryDoesNotFloodTheReview() {
        var tasks: [TaskItem] = [], blocks: [Block] = []
        for i in 0..<3000 {
            let s = ist(26, 11).addingTimeInterval(-Double(i + 1) * 3 * 3600)  // one every 3h, ~375 days back
            let (t, b) = item("T\(i)", s, s.addingTimeInterval(1800)); tasks.append(t); blocks.append(b)
        }
        let (day, week) = input(tasks, blocks)
        let started = Date()
        let ops = Planner.replanDay(input: day).changeSet.ops
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        _ = week
        let lookBack = cal.date(byAdding: .day, value: -Planner.replanLookBackDays, to: day.interval.start)!
        XCTAssertFalse(ops.isEmpty)
        XCTAssertTrue(ops.allSatisfy { $0.before.map { $0.start >= lookBack } ?? true })
        XCTAssertLessThanOrEqual(ops.count, Planner.replanLookBackDays * 8 + 8)
    }

    /// "Back to Unsorted" tombstones the block only; undo brings the block back unchanged.
    func testBackToInboxKeepsTaskAndUndoRestoresBlock() throws {
        var (t, b) = item("Deep work", ist(24, 12), ist(24, 15))
        b.calendarEventId = "evt-1"
        var day = input([t], [b]).day
        day.preferences.hours = WorkHours(startMinute: 1020, endMinute: 1140)
        let cs = Planner.replanDay(input: day).changeSet
        XCTAssertEqual(cs.ops.map(\.kind), [.remove])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("replan-undo-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        store.mutate { d in d.tasks = [t]; d.blocks = [b] }
        let mirrorBase = store.data.blocks
        let touched = store.apply(cs)
        XCTAssertEqual(touched.map(\.id), [b.id])
        XCTAssertNil(store.block(b.id))
        XCTAssertEqual(store.data.tasks, [t], "the task is untouched")
        // The calendar mirror diff deletes the removed block's event.
        XCTAssertEqual(BlockMirror.changes(from: mirrorBase, to: store.data.blocks).deletes, ["evt-1"])
        store.undo()
        XCTAssertEqual(store.block(b.id)?.start, b.start)
        XCTAssertEqual(store.block(b.id)?.end, b.end)
        XCTAssertEqual(store.data.tasks, [t])
    }

    /// Prints what Replan would do on a copy of your own store (set DOBEAR_STORE; DOBEAR_NOW optional, ISO 8601).
    func testStoreCopyReport() throws {
        let copy = try storeTempCopy()
        defer { try? FileManager.default.removeItem(at: copy.dir) }
        let store = DataStore(fileURL: copy.file)
        let now = ProcessInfo.processInfo.environment["DOBEAR_NOW"].flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        func input(_ r: DateInterval) -> PlanningInput {
            var p = PlanningInput(interval: r, now: now, calendar: cal, preferences: store.settings.planner, tasks: store.tasks,
                                  goals: store.data.goals, blocks: store.blocks, events: [], sessions: store.sessions)
            p.milestones = store.data.milestones; p.habits = store.habits; return p
        }
        let prefs = store.settings.planner
        let wd = prefs.workDay(for: prefs.anchorDay(containing: now, calendar: cal), calendar: cal)
        let result = Planner.replanWeek(day: input(wd), week: input(cal.dateInterval(of: .weekOfYear, for: now)!))
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.dateFormat = "EEE d MMM HH:mm"
        print("REPLAN now=\(f.string(from: now)) ops=\(result.changeSet.ops.count) infeasible=\(result.infeasible.count)")
        for op in result.changeSet.ops {
            let from = op.before.map { f.string(from: $0.start) + "–" + f.string(from: $0.end).suffix(5) } ?? "-"
            let to = op.after.map { f.string(from: $0.start) + "–" + f.string(from: $0.end).suffix(5) } ?? "-"
            print("REPLAN \(op.kind) | \((op.after ?? op.before)!.title) | \(from) -> \(to) | \(op.reason)")
        }
        for id in result.infeasible { print("REPLAN infeasible \(store.tasks.first { $0.id == id }?.title ?? id.uuidString)") }
        store.propose(result.changeSet)
        let cs = BlockLength.enforce(store.pendingChangeSet!, tasks: store.data.tasks)
        let check = ChangeSetAcceptance.evaluate(cs.ops, source: cs.source, blocks: store.blocks, events: [])
        print("REPLAN accept: \(check.accepted.count) accepted, \(check.skipped.count) skipped")
        XCTAssertTrue(check.skipped.isEmpty)
    }
}

extension ReplanPastDaysTests {
    func testLockedMissedHabitCannotMoveBeforeApproval() {
        let approval = TaskItem(title: "Get clearance")
        var (task, block) = item("Practice", ist(25, 12), ist(25, 13))
        task.dependsOn = [approval.id]
        task.habitId = UUID()
        let plan = Planner.replanDay(input: input([approval, task], [block]).day)
        XCTAssertFalse(plan.changeSet.ops.contains { $0.after?.taskId == task.id })
    }
}

extension ReplanPastDaysTests {
    func testNoShortStepWhenItsPrerequisiteCannotFit() {
        for day in [25, 26] {
            let first = item("Draft", ist(day, 11), ist(day, 13))
            var second = item("Send", ist(day, 13), ist(day, 13, 30))
            second.0.dependsOn = [first.0.id]
            var snapshot = input([first.0, second.0], [first.1, second.1]).day
            snapshot.preferences.hours = WorkHours(startMinute: 840, endMinute: 900)
            let result = Planner.replanDay(input: snapshot)
            XCTAssertFalse(result.changeSet.ops.contains { $0.after?.taskId == second.0.id }, "day \(day)")
            XCTAssertTrue(result.infeasible.contains(second.0.id))
        }
    }
}
