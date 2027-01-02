import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Goal kinds: score parsing, outcome phases and readiness, per-kind status, the cascade exemption, the revision
/// planner, the exam-day planning cap, after-exam clean-up, study efficiency and old-store decoding.
final class GoalKindTests: XCTestCase {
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
    var season: Season { Season(title: "S", start: d(1), end: d(85)) }
    var week: DateInterval { cal.dateInterval(of: .weekOfYear, for: d(15))! }

    func outcomeGoal(created: Int = 1, target: String? = "80%") -> Goal {
        var g = Goal(title: "Maths", now: d(created))
        g.kind = .outcome
        g.targetText = target
        return g
    }
    func exam(_ g: Goal, day: Int, hour: Double = 9) -> Milestone {
        Milestone(goalId: g.id, title: "Paper 1", dueDate: d(day, hour), isPinned: true, order: 99)
    }
    func topic(_ g: Goal, _ title: String, conf: Int?, reviewed: Int? = nil, order: Int = 0) -> Milestone {
        var m = Milestone(goalId: g.id, title: title, order: order)
        m.confidence = conf
        m.lastReviewedAt = reviewed.map { d($0) }
        return m
    }
    func traj(_ g: Goal, _ marks: [Milestone], today: Date, tasks: [TaskItem] = [], log: [GoalLogEntry] = [],
              sessions: [FocusSession] = []) -> Trajectory {
        Analytics.trajectory(goal: g, season: season, milestones: marks, blocks: [], week: week, today: today, calendar: cal,
                             sessions: sessions, tasks: tasks, log: log)
    }

    // MARK: Score text

    func testParsesFractionsPercentsAndLabels() {
        XCTAssertEqual(ScoreText.parse("72/90").percent!, 80, accuracy: 0.001)
        XCTAssertEqual(ScoreText.parse("72 out of 90").percent!, 80, accuracy: 0.001)
        XCTAssertEqual(ScoreText.parse("76%").percent, 76)
        XCTAssertEqual(ScoreText.parse(" 81.5 ").percent, 81.5)
        XCTAssertEqual(ScoreText.parse("A*").label, "A*")
        XCTAssertTrue(ScoreText.parse("  ").isEmpty)
    }

    func testHitMissedOnlyWhenComparable() {
        XCTAssertEqual(ScoreText.result("82%", target: "80%", date: d(1)).hit, true)
        XCTAssertEqual(ScoreText.result("70/100", target: "80", date: d(1)).hit, false)
        XCTAssertEqual(ScoreText.result("A", target: "a", date: d(1)).hit, true)
        // Letters can't be ranked without a scale: the owner's choice is kept.
        XCTAssertNil(ScoreText.result("B", target: "A", date: d(1)).hit)
        XCTAssertEqual(ScoreText.result("B", target: "A", date: d(1), hit: false).hit, false)
        XCTAssertNil(ScoreText.result("82%", target: nil, date: d(1)).hit)
    }

    // MARK: Outcome phases

    func testPhaseFollowsLastExamThenResult() {
        var g = outcomeGoal()
        let marks = [exam(g, day: 20), exam(g, day: 22)]
        XCTAssertEqual(OutcomeTimeline.phase(goal: g, milestones: marks, now: d(22, 20), calendar: cal), .preparing)
        XCTAssertEqual(OutcomeTimeline.phase(goal: g, milestones: marks, now: d(23, 1), calendar: cal), .awaitingResult)
        // The next event is the next exam still ahead.
        XCTAssertEqual(OutcomeTimeline.nextEvent(goal: g, milestones: marks, now: d(21), calendar: cal), d(22, 9))
        g.result = ScoreText.result("85%", target: g.targetText, date: d(40))
        XCTAssertEqual(OutcomeTimeline.phase(goal: g, milestones: marks, now: d(41), calendar: cal), .resolved)
    }

    func testOutcomeIsNeverAutoCompletedByItsTopicsOrTasks() {
        let g = outcomeGoal()
        let t1 = topic(g, "Algebra", conf: 3)
        var task = TaskItem(title: "Revise Algebra", goalId: g.id, milestoneId: t1.id, now: d(1))
        task.completedAt = d(2)
        var data = AppData()
        data.goals = [g]; data.milestones = [t1]; data.tasks = [task]
        let changes = MilestoneRules.cascade(&data, now: d(3))
        XCTAssertTrue(changes.isEmpty)
        XCTAssertFalse(data.milestones[0].isDone)
        XCTAssertNil(data.goals[0].completedAt)
    }

    func testStandardGoalCascadeUnchanged() {
        let g = Goal(title: "Videos", now: d(1))
        let m = Milestone(goalId: g.id, title: "Edit")
        var task = TaskItem(title: "Edit", goalId: g.id, milestoneId: m.id, now: d(1))
        task.completedAt = d(2)
        var data = AppData()
        data.goals = [g]; data.milestones = [m]; data.tasks = [task]
        MilestoneRules.cascade(&data, now: d(3))
        XCTAssertTrue(data.milestones[0].isDone)
        XCTAssertNotNil(data.goals[0].completedAt)
    }

    // MARK: Readiness

    func testConfidenceWaitsForConfirmation() {
        let g = outcomeGoal()
        let m = topic(g, "Integration", conf: 5, reviewed: 1)
        XCTAssertEqual(Readiness.effective(m, lastTouched: m.lastReviewedAt, now: d(14), calendar: cal), 5)
        XCTAssertFalse(Readiness.needsCheck(m, lastTouched: m.lastReviewedAt, now: d(14), calendar: cal))
        XCTAssertTrue(Readiness.needsCheck(m, lastTouched: m.lastReviewedAt, now: d(15), calendar: cal))
        XCTAssertEqual(Readiness.effective(m, lastTouched: m.lastReviewedAt, now: d(200), calendar: cal), 5)
    }

    func testFocusOnALinkedTaskCountsAsRevision() {
        let g = outcomeGoal()
        let m = topic(g, "Integration", conf: 4, reviewed: 1)
        let task = TaskItem(title: "Revise Integration", goalId: g.id, milestoneId: m.id, now: d(1))
        var s = FocusSession(title: "Revise", taskId: task.id, start: d(20, 9), plannedMinutes: 60)
        s.end = d(20, 10)
        XCTAssertEqual(Readiness.lastTouched(m, tasks: [task], sessions: [s]), d(20, 10))
        XCTAssertEqual(Readiness.effective(m, lastTouched: d(20, 10), now: d(25), calendar: cal), 4)
    }

    func testReadinessWeightsTopicsAndCountsUnratedAsLowest() {
        let g = outcomeGoal()
        var a = topic(g, "A", conf: 5, reviewed: 10), b = topic(g, "B", conf: nil, order: 1)
        a.weight = 75; b.weight = 25
        let r = Readiness.value(topics: [a, b], tasks: [], sessions: [], now: d(11), calendar: cal)!
        XCTAssertEqual(r, 0.75, accuracy: 0.001)
        XCTAssertNil(Readiness.value(topics: [], tasks: [], sessions: [], now: d(11), calendar: cal))
    }

    // MARK: Outcome status

    func testOutcomeStatusUsesRecentScoresOverRatings() {
        let g = outcomeGoal()
        let marks = [exam(g, day: 30), topic(g, "A", conf: 1, reviewed: 14)]
        let low = traj(g, marks, today: d(15))
        XCTAssertNotEqual(low.status, .onPace)
        let log = [GoalLogEntry.score("70%", goalId: g.id, date: d(10))!, GoalLogEntry.score("78/100", goalId: g.id, date: d(14))!]
        let withScores = traj(g, marks, today: d(15), log: log)
        XCTAssertEqual(withScores.mockAverage!, 74, accuracy: 0.001)
        XCTAssertEqual(withScores.status, .ahead)  // 74/80 = 0.925 vs ~0.5 of the way to the taper
        XCTAssertTrue(withScores.headline!.hasPrefix("Mocks 74% of 80%"))
    }

    func testAwaitingAndResolvedLabels() {
        var g = outcomeGoal()
        let marks = [exam(g, day: 20)]
        let waiting = traj(g, marks, today: d(22))
        XCTAssertEqual(waiting.label, "Awaiting result")
        XCTAssertFalse(waiting.isDone)
        g.result = ScoreText.result("72%", target: "80%", date: d(40))
        let missed = traj(g, marks, today: d(41))
        XCTAssertTrue(missed.isDone)
        XCTAssertTrue(missed.missed)
        XCTAssertEqual(missed.label, "Missed, 72%")
    }

    func testResultAskWaitsForDueDateAndCanBeDismissed() {
        var g = outcomeGoal()
        let marks = [exam(g, day: 20)]
        XCTAssertFalse(GoalKindRules.resultAskDue(goal: g, milestones: marks, now: d(25), calendar: cal))
        XCTAssertTrue(GoalKindRules.resultAskDue(goal: g, milestones: marks, now: d(27), calendar: cal))
        g.resultDue = d(40)
        XCTAssertFalse(GoalKindRules.resultAskDue(goal: g, milestones: marks, now: d(30), calendar: cal))
        g.resultAskDismissedAt = d(41)
        XCTAssertFalse(GoalKindRules.resultAskDue(goal: g, milestones: marks, now: d(42), calendar: cal))
    }

    // MARK: Other kinds

    func testProjectStatusFromWeeklyBudgetNotMilestones() {
        var g = Goal(title: "Build an app", now: d(1))
        g.kind = .project
        g.weeklyHours = 2
        var done = [TaskItem]()
        var blocks = [Block]()
        for day in [8, 15] {
            var t = TaskItem(title: "Work", goalId: g.id, estimateMinutes: 120, now: d(day))
            t.completedAt = d(day, 12)
            done.append(t)
            blocks.append(Block(title: "Work", taskId: t.id, goalId: g.id, start: d(day, 10), end: d(day, 12)))
        }
        let marks = (0..<5).map { Milestone(goalId: g.id, title: "m\($0)", order: $0) }
        let t = Analytics.trajectory(goal: g, season: season, milestones: marks, blocks: blocks, week: week, today: d(16), calendar: cal,
                                     sessions: [], tasks: done)
        XCTAssertNotEqual(t.status, .offTrack)  // 0 of 5 milestones done, but the hours are there
        XCTAssertFalse(t.showsPace)
    }

    func testStretchCountsAttemptsAgainstWeeklyTarget() {
        var g = Goal(title: "Speak up", now: d(1))
        g.kind = .stretch
        g.targetValue = 2
        let log = [GoalLogEntry(goalId: g.id, kind: .attempt, date: d(14), outcome: .yes, before: 4, after: 2),
                   GoalLogEntry(goalId: g.id, kind: .attempt, date: d(15), outcome: .partly, before: 3, after: 3)]
        XCTAssertEqual(traj(g, [], today: d(16), log: log).status, .onPace)
        XCTAssertEqual(traj(g, [], today: d(30), log: log).status, .offTrack)
        XCTAssertEqual(GoalKindRules.discomfortGap(goal: g.id, log: log)!, 1, accuracy: 0.001)
    }

    func testKeepUpBandAndTwoMissesInARow() {
        var g = Goal(title: "Sleep", now: d(1))
        g.kind = .keepUp
        g.bandMin = 7; g.bandMax = 9
        func check(_ v: Double, _ day: Int) -> GoalLogEntry { GoalLogEntry(goalId: g.id, kind: .checkIn, date: d(day), value: v) }
        XCTAssertEqual(traj(g, [], today: d(2)).status, .notStarted)
        XCTAssertEqual(traj(g, [], today: d(10), log: [check(8, 3)]).status, .onPace)
        XCTAssertEqual(traj(g, [], today: d(10), log: [check(8, 3), check(6, 9)]).status, .behind)
        XCTAssertEqual(traj(g, [], today: d(17), log: [check(8, 3), check(6, 9), check(5, 16)]).status, .offTrack)
    }

    func testPausedGoalShowsPausedAndTakesNoPlanning() {
        var g = Goal(title: "Build", now: d(1))
        g.kind = .project
        g.pausedAt = d(5)
        XCTAssertEqual(traj(g, [], today: d(6)).label, "Paused")
        let task = TaskItem(title: "Work", goalId: g.id, now: d(1))
        let rules = TaskRules.Eligibility(tasks: [task], goals: [g], now: d(6))
        XCTAssertEqual(rules.ineligible(task), .goalClosed)
    }

    // MARK: Planning around exams

    func testNoPlanningForAnOutcomeWhoseExamsAreOver() {
        let g = outcomeGoal()
        let marks = [exam(g, day: 20)]
        let task = TaskItem(title: "Revise", goalId: g.id, now: d(1))
        XCTAssertNil(TaskRules.Eligibility(tasks: [task], goals: [g], milestones: marks, now: d(19)).ineligible(task))
        XCTAssertEqual(TaskRules.Eligibility(tasks: [task], goals: [g], milestones: marks, now: d(21)).ineligible(task), .goalClosed)
    }

    func testDeadlineIsCappedAtTheStartOfExamDay() {
        let g = outcomeGoal()
        let marks = [exam(g, day: 20, hour: 14)]
        let task = TaskItem(title: "Revise", goalId: g.id, estimateMinutes: 60, now: d(1))
        var input = PlanningInput(interval: DateInterval(start: d(18), end: d(25)), now: d(18), calendar: cal, tasks: [task], goals: [g])
        input.milestones = marks
        XCTAssertEqual(input.deadline(for: task), cal.startOfDay(for: d(20)))
        var dueLater = task; dueLater.dueDate = d(24)
        XCTAssertEqual(input.deadline(for: dueLater), cal.startOfDay(for: d(20)))
        // Standard goals keep their own deadline.
        let plain = TaskItem(title: "Other", estimateMinutes: 60, now: d(1))
        XCTAssertEqual(input.deadline(for: plain), .distantFuture)
    }

    func testRevisionPlanPutsWeakTopicsFirstAndNothingOnExamDay() {
        var g = outcomeGoal()
        g.weeklyHours = 6
        let examDay = 30
        let weak = topic(g, "Vectors", conf: 1, reviewed: 14), strong = topic(g, "Algebra", conf: 5, reviewed: 14, order: 1)
        let marks = [exam(g, day: examDay), weak, strong]
        let drafts = RevisionPlanner.propose(goal: g, milestones: marks, tasks: [], sessions: [], now: d(15), calendar: cal)
        XCTAssertFalse(drafts.isEmpty)
        let examStart = cal.startOfDay(for: d(examDay))
        XCTAssertTrue(drafts.allSatisfy { $0.due < examStart })
        let weakCount = drafts.filter { $0.milestoneId == weak.id }.count
        let strongCount = drafts.filter { $0.milestoneId == strong.id }.count
        XCTAssertGreaterThan(weakCount, strongCount)
        XCTAssertTrue(drafts.contains { $0.title.hasPrefix("Past paper") && $0.due == cal.startOfDay(for: d(examDay - 2)) })
        XCTAssertTrue(drafts.contains { $0.title.hasPrefix("Final review") && $0.due == cal.startOfDay(for: d(examDay - 1)) })
        // Heavy study stops before the taper.
        let taper = cal.startOfDay(for: d(examDay - 2))
        XCTAssertTrue(drafts.filter { $0.milestoneId != nil }.allSatisfy { $0.due < taper })
        // Proposing again with the tasks added suggests no duplicates.
        let added = RevisionPlanner.tasks(drafts, goal: g, now: d(15))
        let again = RevisionPlanner.propose(goal: g, milestones: marks, tasks: added, sessions: [], now: d(15), calendar: cal)
        XCTAssertTrue(again.isEmpty, "\(again.map(\.title))")
    }

    func testRevisionPlanNeedsAnExamAhead() {
        let g = outcomeGoal()
        XCTAssertTrue(RevisionPlanner.propose(goal: g, milestones: [topic(g, "A", conf: 2)], tasks: [], sessions: [], now: d(5), calendar: cal).isEmpty)
    }

    // MARK: After the exam

    func testCleanupOnlyDoesWhatIsTickedAndMarksHandled() {
        let g = outcomeGoal()
        let open = TaskItem(title: "Revise", goalId: g.id, now: d(1))
        var finished = TaskItem(title: "Done", goalId: g.id, now: d(1)); finished.completedAt = d(5)
        let future = Block(title: "Revise", taskId: open.id, goalId: g.id, start: d(25, 9), end: d(25, 10))
        var window = Block(title: "Protected", kind: .protected, start: d(26, 9), end: d(26, 12))
        window.protectedGoalId = g.id
        var data = AppData()
        data.goals = [g]; data.tasks = [open, finished]; data.blocks = [future, window]
        let plan = OutcomeCleanup.plan(goal: g, data: data, now: d(22))
        XCTAssertEqual(plan.futureBlocks, [future.id])
        XCTAssertEqual(plan.openTasks, [open.id])
        XCTAssertEqual(plan.protectedWindows, [window.id])
        OutcomeCleanup.apply(plan, goal: g.id, removeBlocks: true, deleteTasks: false, releaseWindows: false, archiveHabits: false,
                             to: &data, now: d(22))
        XCTAssertNotNil(data.blocks[0].deletedAt)
        XCTAssertNil(data.blocks[1].deletedAt)
        XCTAssertNil(data.tasks[0].deletedAt)
        XCTAssertNotNil(data.goals[0].cleanupHandledAt)
    }

    // MARK: Efficiency

    func testEfficiencyNeedsEnoughDataAndSplitsByStyle() {
        let g = outcomeGoal()
        var sessions = [FocusSession]()
        for i in 0..<10 {
            var s = FocusSession(title: "Study", goalId: g.id, start: d(2 + i, 9), plannedMinutes: 60)
            s.end = d(2 + i, 10)
            s.studyMode = i < 5 ? .active : .passive
            sessions.append(s)
        }
        let log = [GoalLogEntry.score("50%", goalId: g.id, date: d(1))!, GoalLogEntry.score("60%", goalId: g.id, date: d(7))!,
                   GoalLogEntry.score("62%", goalId: g.id, date: d(13))!]
        let e = StudyEfficiency.compute(goal: g.id, sessions: sessions, tasks: [], log: log)
        XCTAssertTrue(e.hasEnoughData)
        XCTAssertEqual(e.activeHours, 5, accuracy: 0.01)
        XCTAssertEqual(e.perHourActive!, 2, accuracy: 0.01)   // +10 over 5 active hours
        XCTAssertEqual(e.perHourPassive!, 0.4, accuracy: 0.01) // +2 over 5 passive hours
        XCTAssertFalse(StudyEfficiency.compute(goal: g.id, sessions: Array(sessions.prefix(3)), tasks: [], log: log).hasEnoughData)
    }

    // MARK: Data

    func testOldStoreGoalsDecodeAsStandard() throws {
        let g = Goal(title: "Old", now: d(1))
        var json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(g)) as! [String: Any]
        for key in ["kind", "targetText", "result", "pausedAt"] { json.removeValue(forKey: key) }
        let back = try JSONDecoder().decode(Goal.self, from: try JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(back.goalKind, .standard)
        XCTAssertNil(back.result)
        XCTAssertEqual(GoalSymbols.symbol(for: back), "target")
        var exam = back; exam.kind = .outcome; exam.title = "Untitled"
        XCTAssertEqual(GoalSymbols.symbol(for: exam), "graduationcap")
    }
}

extension GoalKindTests {
    func testMilestonePaceAndReadiness() {
        var project = Goal(title: "Build", now: d(1))
        project.kind = .project
        let marks = [Milestone(goalId: project.id, title: "Test", dueDate: d(5)),
                     Milestone(goalId: project.id, title: "Share", dueDate: d(20))]
        XCTAssertEqual(traj(project, marks, today: d(10)).status, .offTrack)
        XCTAssertTrue(traj(project, marks, today: d(10)).reason.contains("0 of 1"))
        project.kind = .standard
        XCTAssertEqual(traj(project, marks, today: d(10)).expectedFraction, 0.5)
        let goal = outcomeGoal()
        let topics = [topic(goal, "Algebra", conf: 4, reviewed: 1), topic(goal, "Geometry", conf: nil), exam(goal, day: 41)]
        XCTAssertLessThan(traj(goal, topics, today: d(8)).expectedFraction, 0.1)
        let reason = traj(goal, topics, today: d(23)).reason
        XCTAssertTrue(reason.contains("1 topic not started"))
        XCTAssertFalse(reason.contains("needs a check"), "one reason at a time, untouched topics first")
        let started = [topic(goal, "Algebra", conf: 4, reviewed: 1), exam(goal, day: 41)]
        XCTAssertTrue(traj(goal, started, today: d(23)).reason.contains("Algebra needs a check"))
    }

    func testHabitUsesTwoWeeks() {
        let goal = Goal(title: "Run", now: d(1))
        var h = Habit(title: "Run", goalId: goal.id)
        h.createdAt = d(1)
        for day in 1...7 { h.completions[d(day)] = 1 }
        let t = Analytics.trajectory(goal: goal, season: season, milestones: [], blocks: [], week: week, today: d(15), calendar: cal, habits: [h])
        XCTAssertEqual(t.label, "Slipping")
        XCTAssertTrue(t.reason.contains("7 of 14"))
    }

    func testStarterDatesAndPassedStarts() {
        func due(_ kind: GoalKind, _ i: Int) -> Date {
            StarterPlans.due(kind: kind, order: i, count: 3, start: d(1), deadline: d(29), calendar: cal)
        }
        XCTAssertEqual(due(.outcome, 1), d(15))
        XCTAssertEqual(due(.outcome, 2), d(28))
        XCTAssertEqual(due(.project, 1), d(15))
        XCTAssertEqual(due(.standard, 1), d(15))
        let b = Block(title: "Read", start: d(1, 9), end: d(1, 10))
        let set = ChangeSet(source: .rule, title: "", ops: [.init(kind: .add, before: nil, after: b, reason: "")], createdAt: b.start)
        let after = PlannerService.snapPassedStarts(set, now: b.start.addingTimeInterval(60)).ops.first?.after
        XCTAssertEqual(after?.start, b.start.addingTimeInterval(300))
        XCTAssertEqual(after?.duration, b.duration)
    }

    func testMealMovesToNearestGapAndDropsOnlyForBusyDay() {
        var p = PlannerPreferences()
        p.meals = Defaults.meals; p.meals![0].minute = 750
        p.hours = WorkHours(startMinute: 540, endMinute: 1020)
        p.bufferMinutes = 0
        let range = DateInterval(start: d(1), end: d(3))
        let meeting = ExternalEvent(id: "1", calendarId: "a", calendarTitle: "", title: "Call", start: d(1, 12),
                                    end: d(1, 13), isAllDay: false, isPrivate: false)
        var fixed = Block(title: "Fixed", start: d(1, 13), end: d(1, 14), isPinned: true)
        func starts(_ blocks: [Block]) -> [Date] {
            p.protectedMeals(in: range, calendar: cal, events: [meeting], blocks: blocks).map { $0.1.start }
        }
        XCTAssertEqual(starts([]), [d(1, 13), d(2, 12.5)])
        XCTAssertEqual(starts([fixed]), [d(1, 11.25), d(2, 12.5)])
        fixed.start = d(1, 10)
        fixed.end = d(1, 15)
        XCTAssertEqual(starts([fixed]), [d(2, 12.5)])
        let input = PlanningInput(interval: range, now: d(1), calendar: cal, preferences: p,
                                  tasks: [], goals: [], blocks: [], events: [meeting], sessions: [])
        XCTAssertTrue(FreeTime.intervals(input: input).contains { $0.start == d(1, 13.75) })
    }

    func testWorkdayAndMeals() {
        var p = PlannerPreferences()
        p.meals = Defaults.meals
        p.weekdayHours = [6: WorkHours(startMinute: 540, endMinute: 720)]
        XCTAssertFalse(p.isWorkTime(d(5, 13), calendar: cal))
        XCTAssertTrue(p.isWorkTime(d(5, 10), calendar: cal))
        XCTAssertEqual(p.protectedMeals(in: DateInterval(start: d(1), end: d(6)), calendar: cal).map(\.0), Array(repeating: "Lunch", count: 4))
    }
}
