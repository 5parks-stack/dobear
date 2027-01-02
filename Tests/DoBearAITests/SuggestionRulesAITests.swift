import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBearAI

/// First week planner and the coach validator against task states and protected windows.
final class SuggestionRulesAITests: XCTestCase {
  var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
  lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
  func at(_ day: Int, _ hour: Int) -> Date { monday.addingTimeInterval(Double(day * 24 + hour) * 3600) }

  func input(_ tasks: [TaskItem], blocks: [Block] = []) -> PlanningInput {
    PlanningInput(interval: DateInterval(start: monday, duration: 7 * 86400), now: at(0, 7), calendar: cal,
                  preferences: PlannerPreferences(bufferMinutes: 0, freezeHorizonMinutes: 0), tasks: tasks, blocks: blocks)
  }

  func testFirstWeekTable() {
    let pre = TaskItem(title: "Pre", estimateMinutes: 30)
    var locked = TaskItem(title: "Locked", estimateMinutes: 30); locked.dependsOn = [pre.id]
    let waiting = TaskRules.markWaiting(TaskItem(title: "Waiting"), on: "Robin", until: nil)
    let g = UUID()
    var a = TaskItem(title: "A", estimateMinutes: 30); a.choiceGroupId = g
    var b = TaskItem(title: "B", estimateMinutes: 30); b.choiceGroupId = g
    var partly = TaskItem(title: "Partly", estimateMinutes: 80); partly.progress = 0.5
    let all = [locked, waiting, a, b, partly]
    let plan = FirstWeekPlanner.plan(input: input(all + [pre]), tasks: all)
    let placed = plan.ops.compactMap(\.after)
    let ids = placed.compactMap(\.taskId)
    XCTAssertTrue(ids.contains(pre.id), "a locked key task is replaced by its prerequisite")
    XCTAssertFalse(ids.contains(locked.id))
    XCTAssertFalse(ids.contains(waiting.id))
    XCTAssertEqual(ids.filter { $0 == a.id || $0 == b.id }.count, 1, "one either/or member")
    XCTAssertEqual(placed.first { $0.taskId == partly.id }?.minutes, 40, "remaining minutes")
    XCTAssertTrue(placed.allSatisfy { $0.start >= at(0, 7) })
  }

  func testFirstWeekUsesMatchingProtectedWindow() {
    let goal = Goal(title: "Mindset")
    var w = Block(title: "Protected", kind: .protected, start: at(2, 9), end: at(2, 11)); w.protectedGoalId = goal.id
    let t = TaskItem(title: "Journal", goalId: goal.id, estimateMinutes: 30)
    var i = input([t], blocks: [w]); i.goals = [goal]
    let b = FirstWeekPlanner.plan(input: i, tasks: [t]).ops.first?.after
    XCTAssertEqual(b?.start, at(2, 9))
  }

  func testValidatorRejectsMismatchedTaskInScopedWindow() throws {
    let now = at(0, 7)
    let mindset = Goal(title: "Mindset"), work = Goal(title: "Work")
    var window = Block(title: "Protected · Mindset", kind: .protected, start: at(0, 10), end: at(0, 12))
    window.protectedGoalId = mindset.id
    let matching = TaskItem(title: "Journal", goalId: mindset.id, estimateMinutes: 60)
    let other = TaskItem(title: "Report", goalId: work.id, estimateMinutes: 60)
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex,
                               sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.goals = [mindset, work]; d.tasks = [matching, other]; d.blocks = [window]
    var i = CoachInput(data: d)
    i.now = now
    let slotWindow = DateInterval(start: at(0, 10), end: at(0, 11))
    i.candidates = [.init(taskID: matching.id, window: slotWindow), .init(taskID: other.id, window: slotWindow)]
    let p = ContextGateway.preview(skill: .planWeek, input: i)
    XCTAssertTrue(p.rawPrompt.contains("protectedWindows"), "windows shared with scope")
    XCTAssertTrue(p.rawPrompt.contains("goal Mindset"))
    let log = AIRequestLogEntry(skill: "planWeek", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let iso = ISO8601DateFormatter()
    func reply(_ slot: String) -> String {
      "{\"message\":\"Ok.\",\"ops\":[{\"slot\":\"\(slot)\",\"reason\":\"Mindset time\",\"start\":\"\(iso.string(from: slotWindow.start))\",\"end\":\"\(iso.string(from: slotWindow.end))\"}]}"
    }
    let slotOf = { (id: UUID) in p.slots.first { $0.value.task.id == id && $0.value.free.isEmpty }!.key }
    XCTAssertNoThrow(try SkillValidator.decode(reply(slotOf(matching.id)), preview: p, log: log))
    XCTAssertThrowsError(try SkillValidator.decode(reply(slotOf(other.id)), preview: p, log: log))
  }

  func testLabelsOnlyWindowScopeIsCoded() {
    let mindset = Goal(title: "Mindset")
    var window = Block(title: "Protected · Mindset", kind: .protected, start: at(0, 10), end: at(0, 12))
    window.protectedGoalId = mindset.id
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex,
                               sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.ai.labelsOnly = true
    d.goals = [mindset]; d.tasks = [TaskItem(title: "Journal", goalId: mindset.id)]; d.blocks = [window]
    var i = CoachInput(data: d)
    i.now = at(0, 7)
    let p = ContextGateway.preview(skill: .planWeek, input: i)
    guard p.rawPrompt.contains("protectedWindows") else { return XCTFail("windows missing") }
    let data = p.rawPrompt.components(separatedBy: "<data>").last ?? ""
    XCTAssertFalse(data.contains("Mindset"), "titles never leave in labels-only mode")
    XCTAssertTrue(data.contains("\"scope\":\"G1\""))
  }
}
