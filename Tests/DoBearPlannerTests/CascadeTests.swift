import XCTest
@testable import DoBearCore
@testable import DoBearPlanner

final class CascadeTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func data() -> (AppData, Goal, Milestone, Milestone) {
        var d = AppData()
        let g = Goal(title: "Ship")
        let m1 = Milestone(goalId: g.id, title: "Beta", order: 0)
        let m2 = Milestone(goalId: g.id, title: "Launch", order: 1)
        d.goals = [g]; d.milestones = [m1, m2]
        d.tasks = [TaskItem(title: "a", goalId: g.id, milestoneId: m1.id),
                   TaskItem(title: "b", goalId: g.id, milestoneId: m1.id),
                   TaskItem(title: "c", goalId: g.id, milestoneId: m2.id)]
        return (d, g, m1, m2)
    }
    private func complete(_ d: inout AppData, _ title: String) {
        let i = d.tasks.firstIndex { $0.title == title }!
        d.tasks[i].completedAt = now
    }

    func testTaskMilestoneGoalCascade() {
        var (d, g, m1, m2) = data()
        complete(&d, "a")
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [])
        complete(&d, "b")
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [.completed(m1.id)])
        XCTAssertFalse(d.goals[0].isCompleted)
        complete(&d, "c")
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [.completed(m2.id), .goalCompleted(g.id)])
        XCTAssertEqual(d.goals[0].completedAt, now)
        XCTAssertEqual(d.goals[0].autoCompleted, true)
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [])  // idempotent
    }

    func testReopeningATaskReopensAutoMilestoneAndGoal() {
        var (d, g, _, m2) = data()
        for t in ["a", "b", "c"] { complete(&d, t) }
        MilestoneRules.cascade(&d, now: now)
        d.tasks[2].completedAt = nil
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [.reopened(m2.id), .goalReopened(g.id)])
        XCTAssertFalse(d.goals[0].isCompleted)
        XCTAssertTrue(d.milestones[0].isDone)
    }

    func testManuallyCompletedGoalIsNotReopened() {
        var (d, _, _, _) = data()
        d.goals[0].completedAt = now  // by hand: autoCompleted nil
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [])
        XCTAssertTrue(d.goals[0].isCompleted)
    }

    func testDeclinedGoalIsLeftAlone() {
        var (d, _, _, _) = data()
        d.goals[0].autoCompleted = false
        for t in ["a", "b", "c"] { complete(&d, t) }
        let changes = MilestoneRules.cascade(&d, now: now)
        XCTAssertEqual(changes.count, 2)  // both milestones, not the goal
        XCTAssertFalse(d.goals[0].isCompleted)
    }

    func testGoalWithoutMilestonesNeverAutoCompletes() {
        var d = AppData()
        let g = Goal(title: "Family")
        d.goals = [g]
        d.tasks = [TaskItem(title: "a", goalId: g.id, completedAt: now)]
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [])
    }

    func testPartlyDoneTaskDoesNotCompleteMilestone() {
        var (d, _, _, _) = data()
        complete(&d, "a")
        d.tasks[1] = TaskRules.setProgress(d.tasks[1], 0.9)
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [])
        XCTAssertFalse(d.milestones[0].isDone)
    }

    /// The reported case: tasks belong to the goal but were never linked to a milestone.
    func testUnlinkedGoalTasksDecideMilestonesWithoutTasks() {
        var d = AppData()
        let g = Goal(title: "Open the workshop")
        let m1 = Milestone(goalId: g.id, title: "Beta", order: 0)
        let m2 = Milestone(goalId: g.id, title: "Launch", order: 1)
        d.goals = [g]; d.milestones = [m1, m2]
        d.tasks = [TaskItem(title: "a", goalId: g.id), TaskItem(title: "b", goalId: g.id)]
        complete(&d, "a")
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [])
        complete(&d, "b")
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [.completed(m1.id), .completed(m2.id), .goalCompleted(g.id)])
    }

    func testLinkedTasksWinOverUnassignedOnes() {
        var (d, _, m1, _) = data()
        d.tasks.append(TaskItem(title: "loose", goalId: d.goals[0].id))
        complete(&d, "a"); complete(&d, "b")
        // m1 is decided by its own tasks; the open unassigned task doesn't hold it back.
        XCTAssertEqual(MilestoneRules.cascade(&d, now: now), [.completed(m1.id)])
    }

    func testDoneGoalTrajectoryShowsDone() {
        var g = Goal(title: "G"); g.completedAt = now
        let season = Season(title: "S", start: now.addingTimeInterval(-86_400 * 30), end: now.addingTimeInterval(86_400 * 60))
        let t = Analytics.trajectory(goal: g, season: season, milestones: [], blocks: [],
                                     week: DateInterval(start: now, duration: 7 * 86_400), today: now)
        XCTAssertTrue(t.isDone)
        XCTAssertEqual(t.label, "Done")
        XCTAssertEqual(t.progressFraction, 1)
        XCTAssertNotEqual(t.status, .behind)
    }

    func testPartialCreditForTaskMeasuredGoal() {
        let g = Goal(title: "G")
        let season = Season(title: "S", start: now.addingTimeInterval(-86_400), end: now.addingTimeInterval(86_400 * 60))
        let tasks = [TaskRules.setProgress(TaskItem(title: "a", goalId: g.id), 0.5), TaskItem(title: "b", goalId: g.id, completedAt: now)]
        let t = Analytics.trajectory(goal: g, season: season, milestones: [], blocks: [],
                                     week: DateInterval(start: now, duration: 7 * 86_400), today: now, tasks: tasks)
        XCTAssertEqual(t.progressFraction, 0.75, accuracy: 0.001)
    }

    func testPlannerSchedulesRemainingEstimate() {
        let t = TaskRules.setProgress(TaskItem(title: "a", estimateMinutes: 120), 0.75)
        XCTAssertEqual(TaskRules.remainingMinutes(t), 30)
    }
}
