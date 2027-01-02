import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBearAI

/// A Coach week plan that books steps the wrong way round is put right before the owner sees it.
final class StepOrderAITests: XCTestCase {
  func testWeekPlanKeepsStepsInOrder() throws {
    let cal = AppCalendar.current
    let day = cal.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
    func at(_ hour: Int) -> Date { cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)! }
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.planner = .init(workDays: Set(1...7))
    let goal = Goal(title: "School"), mark = Milestone(goalId: goal.id, title: "Time set aside", dueDate: day)
    d.goals = [goal]
    d.milestones = [mark]
    d.tasks = ["Choose days", "Prepare for it", "Complete the first check-in"].map {
      TaskItem(title: $0, goalId: goal.id, milestoneId: mark.id, estimateMinutes: 30, now: day)
    }
    var i = CoachInput(data: d)
    i.interval = DateInterval(start: at(8), end: at(20))
    i.now = at(8)
    let p = ContextGateway.preview(skill: .planWeek, input: i)
    func ref(_ n: Int) throws -> String { try XCTUnwrap(p.slots.first { $0.value.task.id == d.tasks[n].id }?.key) }
    let iso = ISO8601DateFormatter()
    let ops = try [(2, 9), (0, 14)].map { n, h in
      "{\"slot\":\"\(try ref(n))\",\"start\":\"\(iso.string(from: at(h)))\",\"end\":\"\(iso.string(from: at(h).addingTimeInterval(1800)))\",\"reason\":\"Free then\"}"
    }
    let log = AIRequestLogEntry(skill: "planWeek", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let out = try SkillValidator.decode("{\"message\":\"Here is the week.\",\"ops\":[\(ops.joined(separator: ","))]}", preview: p, log: log)
    let blocks: [Block] = try XCTUnwrap(out.changeSet).ops.compactMap(\.after).sorted { $0.start < $1.start }
    XCTAssertEqual(blocks.map(\.title), d.tasks.map(\.title))
    XCTAssertTrue(out.message.contains("in order"))
    XCTAssertTrue(p.rawPrompt.contains("in the order to do them"))
  }
}
