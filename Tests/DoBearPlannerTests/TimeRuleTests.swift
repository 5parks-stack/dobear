import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Round 2 core rule in the planner: goal hours, Replan of partly focused blocks, and "Needs more time".
final class TimeRuleTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; c.firstWeekday = 2; return c }()
    func ist(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))! }
    let goal = UUID()

    /// Thu 26 Nov 2026, 14:00; hours 11:00–19:00 Mon–Fri; no buffer or freeze.
    func input(_ tasks: [TaskItem], _ blocks: [Block], sessions: [FocusSession] = [], now: Date? = nil) -> PlanningInput {
        var prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 660, endMinute: 1140))
        prefs.bufferMinutes = 0; prefs.freezeHorizonMinutes = 0; prefs.minChunkMinutes = 25
        let now = now ?? ist(26, 14)
        let wd = prefs.workDay(for: prefs.anchorDay(containing: now, calendar: cal), calendar: cal)
        return PlanningInput(interval: wd, now: now, calendar: cal, preferences: prefs, tasks: tasks, blocks: blocks, sessions: sessions)
    }
    func twoHourTask(_ a: Date) -> (TaskItem, Block) {
        let t = TaskItem(title: "Essay", goalId: goal, estimateMinutes: 120)
        return (t, Block(title: "Essay", taskId: t.id, goalId: goal, start: a, end: a.addingTimeInterval(7200)))
    }
    func session(_ b: Block, from: Date, minutes: Double) -> FocusSession {
        var s = FocusSession(title: b.title, blockId: b.id, start: from, plannedMinutes: Int(minutes))
        s.end = from.addingTimeInterval(minutes * 60)
        return s
    }

    // MARK: Replan

    /// 1h focused of a 2h block, not ticked: Replan moves only the remaining 1h.
    func testReplanMovesOnlyRemainingHour() throws {
        var (t, b) = twoHourTask(ist(25, 11))
        let s = session(b, from: ist(25, 11), minutes: 60)
        t = try XCTUnwrap(TimeCredit.recordingFocus(s, task: t, blocks: [b], sessions: [s]))
        let result = Planner.replanDay(input: input([t], [b], sessions: [s]))
        let op = try XCTUnwrap(result.changeSet.ops.first { $0.before?.id == b.id })
        XCTAssertEqual(op.kind, .move)
        XCTAssertEqual(op.after?.duration, 3600)
        XCTAssertEqual(op.after?.start, ist(26, 14))
        XCTAssertEqual(op.resizeAllowed, true, "the backstop must keep the shorter length")
        let enforced = BlockLength.enforce(result.changeSet, tasks: [t])
        XCTAssertEqual(enforced.ops.first { $0.before?.id == b.id }?.after?.duration, 3600)
        // Also when the progress wasn't recorded (e.g. a session closed after a crash): the session alone counts.
        var unrecorded = t; unrecorded.progress = nil; unrecorded.estimateMinutes = 120
        let raw = Planner.replanDay(input: input([unrecorded], [b], sessions: [s]))
        XCTAssertEqual(raw.changeSet.ops.first?.after?.duration ?? 0, 3600)
    }

    /// No focus, not ticked: Replan moves the whole block.
    func testReplanMovesWholeBlockWithoutFocus() throws {
        let (t, b) = twoHourTask(ist(25, 11))
        let op = try XCTUnwrap(Planner.replanDay(input: input([t], [b])).changeSet.ops.first)
        XCTAssertEqual(op.after?.duration, 7200)
        XCTAssertNil(op.resizeAllowed)
    }

    /// "Keep whole", habits and pinned blocks move whole even when partly focused.
    func testKeepWholeMovesWhole() throws {
        var (t, b) = twoHourTask(ist(25, 11)); t.keepWhole = true; t.progress = 0.5
        let s = session(b, from: ist(25, 11), minutes: 60)
        let op = try XCTUnwrap(Planner.replanDay(input: input([t], [b], sessions: [s])).changeSet.ops.first)
        XCTAssertEqual(op.after?.duration, 7200)
    }

    // MARK: Goal hours

    func testGoalHoursFollowTheTimeRule() {
        let (t, b) = twoHourTask(ist(23, 11))
        let s = session(b, from: ist(23, 11), minutes: 60)
        // Partial: 1h.
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [b], sessions: [s], tasks: [t]), 1, accuracy: 1e-6)
        // Ticked by hand (block ticked with it): 2h, not 2h + 1h.
        var done = t; done.completedAt = ist(23, 12)
        var doneBlock = b; doneBlock.completedAt = ist(23, 12)
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [doneBlock], sessions: [s], tasks: [done]), 2, accuracy: 1e-6)
        // Ticked with focus done at another time (outside the block): still 2h.
        let elsewhere = session(b, from: ist(24, 16), minutes: 60)
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [doneBlock], sessions: [s, elsewhere], tasks: [done]), 2, accuracy: 1e-6)
        // Ticked with no block at all: the estimate.
        var loose = TaskItem(title: "Read", goalId: goal, estimateMinutes: 45); loose.completedAt = ist(23, 12)
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [], sessions: [], tasks: [loose]), 0.75, accuracy: 1e-6)
        // No focus, not ticked: 0.
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [b], sessions: [], tasks: [t]), 0)
        // Week range: the credit sits where the work happened.
        let week = cal.dateInterval(of: .weekOfYear, for: ist(23, 12))!
        let next = cal.dateInterval(of: .weekOfYear, for: ist(30, 12))!
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [doneBlock], sessions: [s], tasks: [done], in: week), 2, accuracy: 1e-6)
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [doneBlock], sessions: [s], tasks: [done], in: next), 0, accuracy: 1e-6)
    }

    func testTrajectoryAndInsightsUseCreditedHours() {
        var g = Goal(id: goal, title: "Write", targetValue: nil)
        g.progressMeasure = .hours; g.targetHours = 10
        let season = Season(title: "S", start: ist(1, 0), end: ist(30, 23))
        let (t, b) = twoHourTask(ist(24, 11))
        let s = session(b, from: ist(24, 11), minutes: 60)
        let week = cal.dateInterval(of: .weekOfYear, for: ist(24, 12))!
        let traj = Analytics.trajectory(goal: g, season: season, milestones: [], blocks: [b], week: week, today: ist(26, 14),
                                        calendar: cal, sessions: [s], tasks: [t])
        XCTAssertEqual(traj.totalHours, 1, accuracy: 1e-6)
        XCTAssertEqual(traj.doneHours, 1, accuracy: 1e-6)
        let rows = InsightStats.plannedVsActual(goals: [g], tasks: [t], blocks: [b], sessions: [s], weeks: [week])
        XCTAssertEqual(rows.first?.actualHours ?? 0, 1, accuracy: 1e-6)
    }

    // MARK: Needs more time

    func testNeedsMoreTimeBooksNextFreeSlotAndReopens() throws {
        var (t, b) = twoHourTask(ist(26, 11))
        t.completedAt = ist(26, 13); t.status = .done
        b.completedAt = ist(26, 13)
        // Busy 14:00–15:00 today: the next free hour is 15:00.
        let busy = Block(title: "Call", start: ist(26, 14), end: ist(26, 15))
        let plan = try XCTUnwrap(NeedsMoreTime.plan(task: t, minutes: 60, input: input([t], [b, busy])))
        let cs = try XCTUnwrap(plan.changeSet)
        XCTAssertEqual(cs.source, .user)
        XCTAssertEqual(cs.ops.count, 1)
        let added = try XCTUnwrap(cs.ops.first?.after)
        XCTAssertEqual(cs.ops.first?.kind, .add)
        XCTAssertEqual(added.taskId, t.id)
        XCTAssertEqual(added.start, ist(26, 15))
        XCTAssertEqual(added.duration, 3600)
        XCTAssertNil(added.completedAt)
        // The task reopens with 3h allocated, keeps its 2h credit, and has 1h left.
        XCTAssertFalse(plan.task.isDone)
        XCTAssertEqual(plan.task.estimateMinutes, 180)
        XCTAssertEqual(TaskRules.remainingMinutes(plan.task), 60)
        XCTAssertEqual(Analytics.goalHours(goal: goal, blocks: [b, added], sessions: [], tasks: [plan.task]), 2, accuracy: 0.01)
        // 5h doesn't fit in today's free 15:00–19:00: it lands tomorrow at 11:00.
        let big = try XCTUnwrap(NeedsMoreTime.plan(task: t, minutes: 300, input: input([t], [b, busy])))
        XCTAssertEqual(big.changeSet?.ops.first?.after?.start, ist(27, 11))
    }

    func testNeedsMoreTimeNotForHabits() {
        var t = TaskItem(title: "Run"); t.habitId = UUID()
        XCTAssertFalse(NeedsMoreTime.applies(to: t))
        XCTAssertNil(NeedsMoreTime.plan(task: t, minutes: 30, input: input([t], [])))
    }
}
