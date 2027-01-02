import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBearAI

/// Owner decisions Q1 (first-week fill) and Q11 (Coach planning instructions).
final class Decisions1AITests: XCTestCase {
  private func budget(_ minutes: Int, sessions: Int = 0) -> FirstWeekPlanner.GoalBudget {
    .init(goalId: UUID(), title: "Goal", minutes: minutes, tasks: [], sessions: sessions)
  }

  /// Q1: Half pace books half the hours asked for, never over half the free time; Full plan every requested hour.
  func testQ1EaseInHalvesAndFullPlanKeepsEveryHour() {
    let asked = [budget(360)]
    XCTAssertEqual(FirstWeekPlanner.budgets(asked, fill: .full, freeMinutes: 480).map(\.minutes), [360])
    XCTAssertEqual(FirstWeekPlanner.budgets(asked, fill: .easeIn, freeMinutes: 480).map(\.minutes), [180], "Ana gets three of six hours")
    XCTAssertEqual(FirstWeekPlanner.budgets(asked, fill: .easeIn, freeMinutes: 300).map(\.minutes), [150], "Half the free time is less")
    // Plenty of free time: still half, so the switch always changes the week.
    XCTAssertEqual(FirstWeekPlanner.budgets(asked, fill: .easeIn, freeMinutes: 1200).map(\.minutes), [180])
    XCTAssertEqual(FirstWeekPlanner.recommendedFill(asked, freeMinutes: 1200), .full)
    XCTAssertEqual(FirstWeekPlanner.recommendedFill(asked, freeMinutes: 480), .easeIn)
    XCTAssertEqual(FirstWeekPlanner.budgets([budget(225, sessions: 3)], fill: .easeIn, freeMinutes: 6660).map(\.sessions), [2])
    XCTAssertEqual(FirstWeekPlanner.paceNote(booked: 180, asked: 360, free: 1200), "Books 3 h of the 6 h your goals ask for. You have 20 h free.")
    XCTAssertEqual(FirstWeekPlanner.paceNote(booked: 360, asked: 360, free: 1200), "Books all 6 h your goals ask for. You have 20 h free.")
    // Session goals keep their length and drop whole sessions (at least one).
    let mixed = FirstWeekPlanner.budgets([budget(180, sessions: 4), budget(300)], fill: .easeIn, freeMinutes: 600)
    XCTAssertEqual(mixed[0].sessions, 2)
    XCTAssertEqual(mixed[0].minutes, 90)
    XCTAssertLessThanOrEqual(mixed.reduce(0) { $0 + $1.minutes }, 300)
    XCTAssertEqual(FirstWeekPlanner.Fill.easeIn.label, "Half pace")
    XCTAssertEqual(Defaults.easeInShare, 0.5)
  }

  /// Q11: planning requests carry the work style and the spread rule; plain questions don't.
  func testQ11CoachPlanningInstructionsCarryWorkStyleAndSpreadRule() {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex)
    d.settings.planner.workStyle = .finishFirst
    let task = TaskItem(title: "Write", estimateMinutes: 60)
    d.tasks = [task]
    var i = CoachInput(data: d)
    i.now = Date(timeIntervalSince1970: 1_800_000_000)
    i.candidates = [.init(taskID: task.id, window: DateInterval(start: i.now.addingTimeInterval(3600), duration: 7200))]
    let prompt = ContextGateway.preview(skill: .planWeek, input: i).rawPrompt
    XCTAssertTrue(prompt.contains("finish one thing first"))
    XCTAssertTrue(prompt.contains(SpreadRule.instruction))
    XCTAssertTrue(CoachPlanningRules.text(PlannerPreferences()).hasPrefix("Work style: mix."))
    let review = ContextGateway.preview(skill: .weeklyReviewSummary, input: i).rawPrompt
    XCTAssertFalse(review.contains(SpreadRule.instruction))
  }
}
