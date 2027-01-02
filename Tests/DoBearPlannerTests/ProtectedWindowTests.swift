import DoBearCore
@testable import DoBearPlanner
import XCTest

final class ProtectedWindowTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { monday.addingTimeInterval(Double(day * 1440 + hour * 60 + minute) * 60) }
    lazy var now = at(0, 7)
    let mindset = Goal(title: "Mindset", priority: .worth)
    let work = Goal(title: "Work", priority: .must)

    func input(tasks: [TaskItem], blocks: [Block], restDays: Set<Date>? = nil) -> PlanningInput {
        var p = PlannerPreferences(hours: WorkHours(startMinute: 8 * 60, endMinute: 18 * 60), bufferMinutes: 0, minChunkMinutes: 15, freezeHorizonMinutes: 0)
        p.restDays = restDays
        return PlanningInput(interval: DateInterval(start: monday, duration: 7 * 86400), now: now, calendar: cal, preferences: p,
                             tasks: tasks, goals: [mindset, work], blocks: blocks)
    }

    func window(_ day: Int, _ from: Int, _ to: Int, goal: UUID?) -> Block {
        var b = Block(title: "Protected", kind: .protected, start: at(day, from), end: at(day, to))
        b.protectedGoalId = goal
        return b
    }

    func inside(_ b: Block, _ w: Block) -> Bool { b.start >= w.start && b.end <= w.end }

    func testScopedWindowFilledFirstWithMatchingTasks() {
        // Wednesday 8–10 Mindset; Monday is wide open, but matching tasks still go into the window first.
        let w = window(2, 8, 10, goal: mindset.id)
        let a = TaskItem(title: "Journal", goalId: mindset.id, estimateMinutes: 45)
        let b = TaskItem(title: "Meditate", goalId: mindset.id, estimateMinutes: 30)
        let other = TaskItem(title: "Report", goalId: work.id, estimateMinutes: 60)
        let ops = Planner.planWeek(input: input(tasks: [a, b, other], blocks: [w])).changeSet.ops.compactMap(\.after)
        for t in [a, b] {
            let placed = ops.filter { $0.taskId == t.id }
            XCTAssertEqual(placed.count, 1, t.title)
            XCTAssertTrue(placed.allSatisfy { inside($0, w) }, "\(t.title) in the Mindset window")
        }
        let report = ops.filter { $0.taskId == other.id }
        XCTAssertFalse(report.isEmpty)
        XCTAssertFalse(report.contains { $0.start < w.end && $0.end > w.start }, "non-matching task never in a scoped window")
        // Leftover space stays empty and reserved.
        XCTAssertFalse(ops.contains { $0.taskId == nil })
    }

    func testSpillsIntoOtherFreeTimeWhenFull() {
        let w = window(2, 8, 9, goal: mindset.id)
        let big = TaskItem(title: "Deep reflection", goalId: mindset.id, estimateMinutes: 90)
        let ops = Planner.planWeek(input: input(tasks: [big], blocks: [w])).changeSet.ops.compactMap(\.after).filter { $0.taskId == big.id }
        // Owner rule: never squeezed into the 60-minute window and split; the whole 90 minutes go to other free time.
        XCTAssertEqual(ops.map(\.minutes), [90])
        XCTAssertFalse(ops.contains { inside($0, w) })
    }

    func testWaitingAndLockedNeverPlacedInWindow() {
        let w = window(0, 9, 11, goal: mindset.id)
        let waiting = TaskRules.markWaiting(TaskItem(title: "Wait", goalId: mindset.id, estimateMinutes: 30), on: "Robin", until: nil)
        let pre = TaskItem(title: "Pre", goalId: work.id, estimateMinutes: 30)
        var locked = TaskItem(title: "Locked", goalId: mindset.id, estimateMinutes: 30); locked.dependsOn = [pre.id]
        let ops = Planner.planWeek(input: input(tasks: [waiting, locked, pre], blocks: [w])).changeSet.ops.compactMap(\.after)
        XCTAssertFalse(ops.contains { $0.taskId == waiting.id || $0.taskId == locked.id })
        XCTAssertFalse(ops.contains { $0.start < w.end && $0.end > w.start }, "window stays empty")
    }

    func testUnscopedWindowGetsTopThingFirstNeverAdminOrDraining() {
        let w = window(0, 9, 10, goal: nil)
        var top = TaskItem(title: "Top", estimateMinutes: 60); top.topThingDay = monday
        let must = TaskItem(title: "Must", goalId: work.id, estimateMinutes: 60, dueDate: at(0, 12))
        let admin = TaskItem(title: "Email", goalId: work.id, estimateMinutes: 10)
        var drain = TaskItem(title: "Taxes", goalId: work.id, estimateMinutes: 60); drain.energy = .draining
        let ops = Planner.planWeek(input: input(tasks: [must, admin, drain, top], blocks: [w])).changeSet.ops.compactMap(\.after)
        let inWindow = ops.filter { inside($0, w) }
        XCTAssertEqual(inWindow.map(\.taskId), [top.id], "Top Thing first, despite the earlier-due must task")
        XCTAssertFalse(ProtectedWindows.accepts(w, admin, goals: [work], milestones: []))
        XCTAssertFalse(ProtectedWindows.accepts(w, drain, goals: [work], milestones: []))
    }

    func testRestDayWindowsNotFilledAndKept() {
        let w = window(0, 9, 11, goal: mindset.id)
        let t = TaskItem(title: "Journal", goalId: mindset.id, estimateMinutes: 30)
        let ops = Planner.planWeek(input: input(tasks: [t], blocks: [w], restDays: [monday])).changeSet.ops.compactMap(\.after)
        XCTAssertFalse(ops.contains { inside($0, w) })
        let rest = RestDay.propose(day: monday, input: input(tasks: [t], blocks: [w]))
        XCTAssertFalse(rest.changeSet.ops.contains { $0.before?.id == w.id }, "rest day leaves protected time in place")
    }

    func testFindTimeAndReplanPreferMatchingWindow() {
        let w = window(3, 14, 16, goal: mindset.id)
        let t = TaskItem(title: "Journal", goalId: mindset.id, estimateMinutes: 60)
        let c = FindTime.candidates(for: t, input: input(tasks: [t], blocks: [w]), limit: 3)
        XCTAssertTrue(inside(Block(title: "", start: c[0].chunks[0].start, end: c[0].chunks[0].end), w))
        XCTAssertEqual(c[0].reason, "Protected time")
        let other = TaskItem(title: "Report", goalId: work.id, estimateMinutes: 60)
        XCTAssertFalse(FindTime.candidates(for: other, input: input(tasks: [other], blocks: [w]), limit: 5)
            .flatMap(\.chunks).contains { $0.start < w.end && $0.end > w.start })
    }

    func testWeeklyRepeatAndLabel() {
        var w = window(0, 8, 10, goal: mindset.id)
        w.title = ProtectedWindows.label(w, goals: [mindset], milestones: [], tasks: [])
        XCTAssertEqual(w.title, "Protected · Mindset")
        let set = ProtectedWindows.weekly(from: w, weekdays: [2, 4], weeks: 2, calendar: cal)
        XCTAssertEqual(set.count, 4)
        XCTAssertEqual(set.first?.id, w.id)
        XCTAssertEqual(Set(set.compactMap(\.seriesId)).count, 1)
        XCTAssertTrue(set.allSatisfy { $0.protectedGoalId == mindset.id && cal.component(.hour, from: $0.start) == 8 })
    }
}

final class ProtectedScopeAndSelectionTests: XCTestCase {
    func testTaskTargetsOpenOnlyAndSearch() {
        var done = TaskItem(title: "Done thing", estimateMinutes: 30); done.completedAt = Date()
        var gone = TaskItem(title: "Gone", estimateMinutes: 30); gone.deletedAt = Date()
        let a = TaskItem(title: "Write essay", estimateMinutes: 30)
        var b = TaskItem(title: "Éditer video", estimateMinutes: 30); b.dueDate = Date()
        let all = ProtectedWindows.taskTargets([done, gone, a, b])
        XCTAssertEqual(all.map(\.title), ["Éditer video", "Write essay"])
        XCTAssertEqual(ProtectedWindows.taskTargets([done, gone, a, b], query: "edit").map(\.title), ["Éditer video"])
    }

    func testGridSelectionSnap() {
        // 64 pt hours. 9:03 → 9:38 drag (short) snaps outward to 5 minutes.
        let h = 64.0
        func y(_ m: Double) -> Double { m / 60 * h }
        var r = GridSelectionSnap.range(fromY: y(63), toY: y(98), hourHeight: h, totalMinutes: 600, free: false)
        XCTAssertEqual(r.start, 60); XCTAssertEqual(r.end, 100)
        // Upward drag over 90 minutes: 15-minute steps.
        r = GridSelectionSnap.range(fromY: y(200), toY: y(107), hourHeight: h, totalMinutes: 600, free: false)
        XCTAssertEqual(r.start, 105); XCTAssertEqual(r.end, 210)
        // Free placement to the minute.
        r = GridSelectionSnap.range(fromY: y(63), toY: y(98), hourHeight: h, totalMinutes: 600, free: true)
        XCTAssertEqual(r.start, 63); XCTAssertEqual(r.end, 98)
        // Clamped to the column.
        r = GridSelectionSnap.range(fromY: y(590), toY: y(700), hourHeight: h, totalMinutes: 600, free: false)
        XCTAssertEqual(r.end, 600); XCTAssertLessThan(r.start, r.end)
        // Tiny drag is at least one step.
        r = GridSelectionSnap.range(fromY: y(30), toY: y(31), hourHeight: h, totalMinutes: 600, free: false)
        XCTAssertEqual(r.end - r.start, 5)
    }
}

extension ProtectedWindowTests {
    func testNextFreeAndExtensionRespectHoldsAndReservations() {
        let t = TaskItem(title: "Work", goalId: work.id, estimateMinutes: 30)
        let held = Block(title: "Tentative", kind: .hold, start: at(0, 8), end: at(0, 9))
        let w = window(0, 9, 10, goal: mindset.id)
        let a = Block(title: "Work", taskId: t.id, goalId: work.id, start: at(0, 12), end: at(0, 13))
        let b = Block(title: "Session", goalId: mindset.id, start: at(0, 14), end: at(0, 15))
        let p = input(tasks: [t], blocks: [held, w, a, b])
        let slots = CalendarSelectionMath.nextFreeSlots(for: [held, w, a, b], input: p)
        XCTAssertEqual(slots[a.id], at(0, 10))
        XCTAssertEqual(slots[b.id], at(0, 9))
        XCTAssertEqual(slots.count, 2)
        XCTAssertEqual(NeedsMoreTime.plan(task: t, minutes: 30, input: p)?.changeSet?.ops.first?.after?.start, at(0, 10))
        let match = TaskItem(title: "Study", goalId: mindset.id, estimateMinutes: 45)
        XCTAssertEqual(NeedsMoreTime.plan(task: match, minutes: 30, input: p)?.changeSet?.ops.first?.after?.start, at(0, 9))
    }

    func testLegacyCoachProtectionDoesNotScheduleTaskOrAcceptOtherWork() {
        let t = TaskItem(title: "Reserved", goalId: work.id, estimateMinutes: 60)
        let other = TaskItem(title: "Other", goalId: work.id, estimateMinutes: 60)
        var w = window(0, 8, 9, goal: nil)
        w.taskId = t.id
        let p = input(tasks: [other, t], blocks: [w])
        XCTAssertFalse(p.eligibility.isScheduled(t))
        XCTAssertTrue(ProtectedWindows.gaps(for: other, input: p).isEmpty)
        XCTAssertEqual(Planner.planWeek(input: p).changeSet.ops.compactMap(\.after).first { $0.taskId == t.id }?.start, w.start)
    }
}

extension ProtectedWindowTests {
    func testReviewChecksLiveScopeEvenWhenBlockFitsInsideWindow() {
        let t = TaskItem(title: "Draft", goalId: work.id, estimateMinutes: 60)
        let b = Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(6, 8), end: at(6, 9))
        let op = ChangeOp(kind: .add, before: nil, after: b, reason: "Review")
        func accepted(_ goal: UUID) -> Bool {
            let p = input(tasks: [t], blocks: [window(6, 8, 10, goal: goal)])
            return !ChangeSetAcceptance.evaluate([op], source: .rule, blocks: p.blocks, events: []) {
                ProtectedWindows.allows($0, in: $1, occupied: $2, input: p)
            }.accepted.isEmpty
        }
        XCTAssertTrue(accepted(work.id), "Respect an explicitly selected Sunday")
        XCTAssertFalse(accepted(mindset.id), "A newly restricted slot is not available")
    }
}
