import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Round 7a: weighted milestones, auto-complete, progress measures, pace status, Top Thing suggestions.
final class R7aGoalTests: XCTestCase {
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
    let goal = UUID()
    func ms(_ weight: Double?, done: Bool = false, order: Int = 0) -> Milestone {
        var m = Milestone(goalId: goal, title: "m\(order)", isDone: done, order: order)
        m.weight = weight
        return m
    }

    // MARK: Weights

    func testUnsetWeightsShareRemainder() {
        let list = [ms(20), ms(30, order: 1), ms(nil, order: 2), ms(nil, order: 3)]
        let w = MilestoneRules.effectiveWeights(list)
        XCTAssertEqual(list.map { w[$0.id]! }, [20, 30, 25, 25])
        XCTAssertEqual(MilestoneRules.total(list), 100)
    }

    func testOverAllocatedLeavesUnsetAtZero() {
        let list = [ms(70), ms(50, order: 1), ms(nil, order: 2)]
        let w = MilestoneRules.effectiveWeights(list)
        XCTAssertEqual(w[list[2].id], 0)
        XCTAssertEqual(MilestoneRules.total(list), 120)
        // Progress normalises to the total when over 100.
        var done = list; done[0].isDone = true
        XCTAssertEqual(MilestoneRules.progress(done), 70.0 / 120.0, accuracy: 1e-9)
    }

    func testProgressIsSumOfDoneWeights() {
        let list = [ms(20, done: true), ms(30, order: 1), ms(nil, done: true, order: 2), ms(nil, order: 3)]
        XCTAssertEqual(MilestoneRules.progress(list), 0.45, accuracy: 1e-9)
        XCTAssertEqual(MilestoneRules.progress([]), 0)
    }

    func testBalanceClearsWeights() {
        let list = MilestoneRules.balanced([ms(80), ms(10, order: 1)])
        XCTAssertTrue(list.allSatisfy { $0.weight == nil })
        XCTAssertEqual(MilestoneRules.effectiveWeights(list).values.sorted(), [50, 50])
    }

    func testNormalisedPercentsSumTo100() {
        let a = UUID(), b = UUID(), c = UUID()
        let n = MilestoneRules.normalisedPercents([a: 1, b: 1, c: 1])
        XCTAssertEqual(n.values.reduce(0, +), 100)
        XCTAssertEqual(n.values.sorted(), [33, 33, 34])
    }

    func testProposeFromEstimates() {
        let m1 = ms(nil), m2 = ms(nil, order: 1)
        let tasks = [TaskItem(title: "a", goalId: goal, milestoneId: m1.id, estimateMinutes: 90),
                     TaskItem(title: "b", goalId: goal, milestoneId: m2.id, estimateMinutes: 30)]
        let p = MilestoneRules.proposeFromEstimates([m1, m2], tasks: tasks)
        XCTAssertEqual(p[m1.id], 75)
        XCTAssertEqual(p[m2.id], 25)
    }

    // MARK: Auto-complete

    func testAutoCompletesWhenAllLinkedTasksDone() {
        let m = ms(nil)
        let tasks = [TaskItem(title: "a", milestoneId: m.id, completedAt: d(1)),
                     TaskItem(title: "b", milestoneId: m.id, completedAt: d(1))]
        let r = MilestoneRules.autoComplete(milestones: [m], tasks: tasks, now: d(1))
        XCTAssertEqual(r.changes, [.completed(m.id)])
        XCTAssertTrue(r.milestones[0].isDone)
        XCTAssertEqual(r.milestones[0].autoCompleted, true)
        // Idempotent.
        XCTAssertEqual(MilestoneRules.autoComplete(milestones: r.milestones, tasks: tasks).changes, [])
    }

    func testNoTasksOrOpenTaskDoesNotComplete() {
        let m = ms(nil)
        XCTAssertEqual(MilestoneRules.autoComplete(milestones: [m], tasks: []).changes, [])
        let tasks = [TaskItem(title: "a", milestoneId: m.id, completedAt: d(1)), TaskItem(title: "b", milestoneId: m.id)]
        XCTAssertEqual(MilestoneRules.autoComplete(milestones: [m], tasks: tasks).changes, [])
        // Deleted tasks don't count.
        var deleted = TaskItem(title: "c", milestoneId: m.id); deleted.deletedAt = d(1)
        XCTAssertEqual(MilestoneRules.autoComplete(milestones: [m], tasks: [tasks[0], deleted]).changes, [.completed(m.id)])
    }

    func testUncompletingReopensOnlyAutoCompleted() {
        var auto = ms(nil); auto.isDone = true; auto.autoCompleted = true
        var manual = ms(nil, done: true, order: 1)
        manual.autoCompleted = nil
        let tasks = [TaskItem(title: "a", milestoneId: auto.id), TaskItem(title: "b", milestoneId: manual.id)]
        let r = MilestoneRules.autoComplete(milestones: [auto, manual], tasks: tasks)
        XCTAssertEqual(r.changes, [.reopened(auto.id)])
        XCTAssertFalse(r.milestones[0].isDone)
        XCTAssertNil(r.milestones[0].autoCompleted)
        XCTAssertTrue(r.milestones[1].isDone)
    }

    func testUndoneByUserIsNotRecompleted() {
        var m = ms(nil); m.autoCompleted = false
        let tasks = [TaskItem(title: "a", milestoneId: m.id, completedAt: d(1))]
        XCTAssertEqual(MilestoneRules.autoComplete(milestones: [m], tasks: tasks).changes, [])
    }

    // MARK: Measures

    func testInferredMeasure() {
        XCTAssertEqual(Goal(title: "a").measure, .milestones)
        XCTAssertEqual(Goal(title: "a", targetValue: 12).measure, .count)
        var g = Goal(title: "a", targetValue: 12); g.progressMeasure = .hours
        XCTAssertEqual(g.measure, .hours)
    }

    func testOldGoalJSONDecodes() throws {
        let old = #"{"id":"\#(UUID())","title":"Old","colorIndex":1,"priority":"must","progressValue":3,"targetValue":10,"isPrivate":false,"isSupportArea":false,"archived":false,"notes":"why","createdAt":0,"updatedAt":0}"#
        let g = try JSONDecoder().decode(Goal.self, from: Data(old.utf8))
        XCTAssertEqual(g.measure, .count)
        XCTAssertEqual(g.whyText, "why")
        let oldM = #"{"id":"\#(UUID())","goalId":"\#(UUID())","title":"m","isDone":false,"isPinned":false,"order":0,"createdAt":0,"updatedAt":0}"#
        let m = try JSONDecoder().decode(Milestone.self, from: Data(oldM.utf8))
        XCTAssertNil(m.weight); XCTAssertNil(m.autoCompleted)
    }

    func testHoursCountsBlocksAndOutsideSessionsOnce() {
        let block = Block(title: "b", goalId: goal, start: d(1, 9), end: d(1, 11), completedAt: d(1, 11))
        // Session 10:00–12:00: one hour overlaps the completed block, one hour is outside.
        var s1 = FocusSession(title: "s", goalId: goal, start: d(1, 10), plannedMinutes: 120); s1.end = d(1, 12)
        // Pomodoro 4×25 + 3×5 = 115 min wall, 100 min work, entirely outside blocks.
        var s2 = FocusSession(title: "p", goalId: goal, start: d(2, 9), plannedMinutes: 115); s2.end = d(2, 9).addingTimeInterval(115 * 60)
        s2.pomodoro = .classic
        // Another goal's session is ignored.
        var s3 = FocusSession(title: "x", goalId: UUID(), start: d(3, 9), plannedMinutes: 60); s3.end = d(3, 10)
        let hours = Analytics.goalHours(goal: goal, blocks: [block], sessions: [s1, s2, s3])
        XCTAssertEqual(hours, 2 + 1 + 100.0 / 60.0, accuracy: 1e-6)
    }

    func testHoursMeasureDrivesProgress() {
        var g = Goal(id: goal, title: "Write", targetValue: nil)
        g.progressMeasure = .hours; g.targetHours = 10
        let season = Season(title: "S", start: d(0), end: d(70))
        let block = Block(title: "b", goalId: goal, start: d(1, 9), end: d(1, 14), completedAt: d(1, 14))
        let t = Analytics.trajectory(goal: g, season: season, milestones: [], blocks: [block],
                                     week: cal.dateInterval(of: .weekOfYear, for: d(1))!, today: d(1, 15), calendar: cal)
        XCTAssertEqual(t.progressFraction, 0.5, accuracy: 1e-9)
        XCTAssertEqual(t.totalHours, 5, accuracy: 1e-9)
    }

    // MARK: Status and pace

    func testStatusThresholds() {
        // Behind (gap −0.2) with pace ≥ 0.9 → catching up; just below → plain behind.
        // Q22: "catching up" needs a gap that shrank since a week ago; pace alone no longer earns it.
        XCTAssertEqual(Analytics.status(progress: 0.3, expected: 0.5, pace: 0.9, weekElapsed: 0.2).qualifier, nil)
        XCTAssertEqual(Analytics.status(progress: 0.3, expected: 0.5, pace: 0.9, weekElapsed: 0.2, previousGap: -0.3).qualifier, .catchingUp)
        XCTAssertEqual(Analytics.status(progress: 0.3, expected: 0.5, pace: 1.5, weekElapsed: 0.2, previousGap: -0.2).qualifier, nil)
        XCTAssertEqual(Analytics.status(progress: 0.3, expected: 0.5, pace: 1.5, weekElapsed: 0.2, previousGap: -0.15).qualifier, nil)
        XCTAssertEqual(Analytics.status(progress: 0.1, expected: 0.5, pace: 1.2, weekElapsed: 0.2).status, .offTrack)
        XCTAssertEqual(Analytics.status(progress: 0.1, expected: 0.5, pace: 0.1, weekElapsed: 0.2, previousGap: -0.5).qualifier, .catchingUp)
        // On track with pace < 0.5 after half the week → slipping; at the half or at 0.5 pace → nothing.
        XCTAssertEqual(Analytics.status(progress: 0.5, expected: 0.5, pace: 0.49, weekElapsed: 0.51).qualifier, .slipping)
        XCTAssertEqual(Analytics.status(progress: 0.5, expected: 0.5, pace: 0.49, weekElapsed: 0.5).qualifier, nil)
        XCTAssertEqual(Analytics.status(progress: 0.5, expected: 0.5, pace: 0.5, weekElapsed: 0.9).qualifier, nil)
        // No planned time → no qualifier. Ahead is never qualified.
        XCTAssertEqual(Analytics.status(progress: 0.5, expected: 0.5, pace: nil, weekElapsed: 0.9).qualifier, nil)
        XCTAssertEqual(Analytics.status(progress: 0.8, expected: 0.5, pace: 0.0, weekElapsed: 0.9).status, .ahead)
        XCTAssertEqual(Analytics.status(progress: 0.8, expected: 0.5, pace: 0.0, weekElapsed: 0.9).qualifier, nil)
        // Main status boundaries are unchanged.
        XCTAssertEqual(Analytics.status(progress: 0.40, expected: 0.5, pace: nil, weekElapsed: 0).status, .onPace)
        XCTAssertEqual(Analytics.status(progress: 0.25, expected: 0.5, pace: nil, weekElapsed: 0).status, .behind)
        XCTAssertEqual(Analytics.status(progress: 0.24, expected: 0.5, pace: nil, weekElapsed: 0).status, .offTrack)
    }

    func testExplanationAndLabel() {
        XCTAssertEqual(Analytics.explanation(progress: 0.58, expected: 0.48, done: 6, planned: 8),
                       "10% ahead of plan. 6 h of 8 h done this week.")
        XCTAssertEqual(Analytics.explanation(progress: 0.1, expected: 0.2, done: 0, planned: 0),
                       "10% behind plan. Nothing planned this week.")
        XCTAssertEqual(TimeFormat.duration(hours: 1.5), "1 h 30 min")
    }

    /// A goal that is level or ahead never shows a gap, and more done than planned says so.
    func testNoNegativeGapAndMoreThanPlanned() {
        XCTAssertNil(Analytics.behindText(progress: 0.6, expected: 0.5))
        XCTAssertNil(Analytics.behindText(progress: 0.5, expected: 0.5))
        XCTAssertEqual(Analytics.behindText(progress: 0.38, expected: 0.5), "12% behind plan")
        XCTAssertEqual(Analytics.paceText(progress: 0.5, expected: 0.5), "On plan")
        XCTAssertEqual(Analytics.explanation(progress: 0.5, expected: 0.5, done: 2, planned: 1), "On plan. 2 h done · 1 h more than planned.")
    }

    func testTrajectoryPaceAndQualifier() {
        let g = Goal(id: goal, title: "Ship")
        let season = Season(title: "S", start: d(-28), end: d(42))
        let marks = [ms(nil, done: false), ms(nil, order: 1)]
        let week = cal.dateInterval(of: .weekOfYear, for: d(4))!
        let planned = Block(title: "p", goalId: goal, start: d(1, 9), end: d(1, 13), completedAt: d(1, 13))
        let t = Analytics.trajectory(goal: g, season: season, milestones: marks, blocks: [planned],
                                     week: week, today: d(4, 12), calendar: cal)
        XCTAssertEqual(t.pace, 1)
        XCTAssertEqual(t.status, .offTrack)
        // Q22: a full week's pace with no progress means the gap grew, so no qualifier.
        XCTAssertNil(t.qualifier)
        XCTAssertEqual(t.label, "At risk")
    }

    /// Q22: "catching up" shows only when the gap to expected pace shrank compared with a week ago.
    func testCatchingUpOnlyWhenGapShrinks() {
        let g = Goal(id: goal, title: "Ship")
        let season = Season(title: "S", start: d(-28), end: d(42))
        let week = cal.dateInterval(of: .weekOfYear, for: d(4))!
        func label(doneOn day: Int) -> Trajectory {
            var marks = (0..<4).map { ms(nil, order: $0) }
            marks[0].isDone = true; marks[0].completedAt = d(day)
            return Analytics.trajectory(goal: g, season: season, milestones: marks, blocks: [],
                                        week: week, today: d(4, 12), calendar: cal)
        }
        // A milestone done three days ago closed the gap a little: Behind or At risk, gaining.
        let recent = label(doneOn: 1)
        XCTAssertTrue(recent.status == .behind || recent.status == .offTrack)
        XCTAssertEqual(recent.qualifier, .catchingUp)
        XCTAssertTrue(recent.label.hasSuffix(", gaining"))
        // The same milestone done a month ago: the gap only grew this week, so no qualifier.
        let old = label(doneOn: -20)
        XCTAssertEqual(old.progressFraction, recent.progressFraction)
        XCTAssertNil(old.qualifier)
    }

    // MARK: Top Thing

    func testSuggestPicksMostBehindMustGoalsSoonestMilestone() {
        let ship = Goal(title: "Ship"), yt = Goal(title: "Podcast"), worth = Goal(title: "Read", priority: .worth)
        var later = Milestone(goalId: yt.id, title: "Later", dueDate: d(20), order: 0)
        later.isDone = false
        let soon = Milestone(goalId: yt.id, title: "Soon", dueDate: d(5), order: 1)
        let t1 = TaskItem(title: "Script", goalId: yt.id, milestoneId: soon.id, estimateMinutes: 60, now: d(0))
        let t2 = TaskItem(title: "Edit", goalId: yt.id, milestoneId: soon.id, estimateMinutes: 30, dueDate: d(2), now: d(0))
        let t3 = TaskItem(title: "Ship it", goalId: ship.id, estimateMinutes: 30)
        let t4 = TaskItem(title: "Book", goalId: worth.id, estimateMinutes: 30)
        let s = TopThingSuggester.suggest(goals: [ship, yt, worth], milestones: [later, soon], tasks: [t1, t2, t3, t4],
                                          progress: [ship.id: (0.5, 0.5), yt.id: (0.3, 0.48), worth.id: (0, 0.9)],
                                          today: d(2, 9), freeMinutes: 120, calendar: cal)
        XCTAssertEqual(s?.taskId, t2.id)   // due today beats the older task
        XCTAssertEqual(s?.milestoneId, soon.id)
        XCTAssertEqual(s?.reason, "Podcast is 18% behind plan")
    }

    func testSuggestRespectsFreeTimeAndExclude() {
        let g = Goal(title: "Ship")
        let big = TaskItem(title: "Big", goalId: g.id, estimateMinutes: 180)
        let small = TaskItem(title: "Small", goalId: g.id, estimateMinutes: 30)
        let p: [UUID: (progress: Double, expected: Double)] = [g.id: (0.5, 0.5)]
        let s = TopThingSuggester.suggest(goals: [g], milestones: [], tasks: [big, small], progress: p, today: d(1, 9), freeMinutes: 60, calendar: cal)
        XCTAssertEqual(s?.taskId, small.id)
        XCTAssertEqual(s?.reason, "Next on Ship")
        let other = TopThingSuggester.suggest(goals: [g], milestones: [], tasks: [big, small], progress: p, today: d(1, 9), freeMinutes: 60, calendar: cal, exclude: [small.id])
        XCTAssertNil(other)
    }

    func testSuggestFallsBackToOverdue() {
        let worth = Goal(title: "Read", priority: .worth)
        let late = TaskItem(title: "Taxes", estimateMinutes: 600, dueDate: d(0))
        let s = TopThingSuggester.suggest(goals: [worth], milestones: [], tasks: [late], progress: [:], today: d(2, 9), freeMinutes: 30, calendar: cal)
        XCTAssertEqual(s?.taskId, late.id)
        XCTAssertEqual(s?.reason, "Overdue since Mon")
    }

    func testSuggestSkipsWaitingAndLockedTasks() {
        let g = Goal(title: "Ship")
        let first = TaskItem(title: "Draft", goalId: g.id, estimateMinutes: 30)
        var locked = TaskItem(title: "Send", goalId: g.id, estimateMinutes: 15, dueDate: d(1))
        locked.dependsOn = [first.id]
        var waiting = TaskItem(title: "Review", goalId: g.id, estimateMinutes: 15, dueDate: d(0))
        waiting = TaskRules.markWaiting(waiting, on: "Robin", until: d(9))
        let s = TopThingSuggester.suggest(goals: [g], milestones: [], tasks: [locked, waiting, first], progress: [g.id: (0, 0)],
                                          today: d(1, 9), freeMinutes: 120, calendar: cal)
        XCTAssertEqual(s?.taskId, first.id)
        // With the prerequisite excluded, nothing schedulable remains (the waiting overdue task is not a fallback).
        XCTAssertNil(TopThingSuggester.suggest(goals: [g], milestones: [], tasks: [locked, waiting, first], progress: [g.id: (0, 0)],
                                               today: d(1, 9), freeMinutes: 120, calendar: cal, exclude: [first.id]))
    }

    func testSuggestIsDeterministic() {
        let g = Goal(title: "Ship")
        let tasks = (0..<5).map { TaskItem(title: "t\($0)", goalId: g.id, estimateMinutes: 30, now: d(0)) }
        let a = TopThingSuggester.suggest(goals: [g], milestones: [], tasks: tasks, progress: [:], today: d(1), freeMinutes: 60, calendar: cal)
        let b = TopThingSuggester.suggest(goals: [g], milestones: [], tasks: tasks.reversed(), progress: [:], today: d(1), freeMinutes: 60, calendar: cal)
        XCTAssertEqual(a, b)
    }
}
