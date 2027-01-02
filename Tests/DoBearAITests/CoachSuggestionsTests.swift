import DoBearCore
@testable import DoBearPlanner
import XCTest

@testable import DoBearAI

final class CoachSuggestionsTests: XCTestCase {
  private let cal = AppCalendar.current
  private var now: Date { cal.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 9))! }
  private func at(_ hour: Int, _ minute: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: hour, minute: minute))! }

  private func nudge(_ kind: NudgeKind, task: UUID? = nil, goal: UUID? = nil, weight: Int, slot: Date? = nil, detail: String = "") -> Nudge {
    var n = Nudge(id: "\(kind)", kind: kind, title: "Schedule it", detail: detail, actions: [.bookSlot],
                  fact: CoachFact(text: "", plainText: ""), blockID: nil, taskID: task, goalID: goal, weight: weight)
    n.slot = slot.map { DateInterval(start: $0, duration: 1800) }
    return n
  }
  private func step(_ kind: InsightStats.Recommendation.Kind, _ task: TaskItem, goal: UUID? = nil, at start: Date) -> InsightStats.Recommendation {
    let b = Block(title: task.title, taskId: task.id, goalId: goal, start: start, end: start.addingTimeInterval(1800))
    return .init(kind: kind, title: "Finish \(task.title)", detail: "", actionTitle: "Schedule", goalId: goal,
                 changeSet: ChangeSet(source: .rule, title: "", ops: [.init(kind: .add, before: nil, after: b, reason: "")]))
  }

  func testShortFactsAndOneRowPerTask() {
    var d = AppData()
    let t = TaskItem(title: "Send the quote to Robin", estimateMinutes: 30, dueDate: at(8))
    let other = TaskItem(title: "Mix episode", estimateMinutes: 30)
    d.tasks = [t, other]
    let c = NudgeContext(data: d, now: now, calendar: cal)
    let rows = CoachSuggestion.merge(
      nudges: [nudge(.overdueTask, task: t.id, weight: 65, slot: at(17, 15))],
      steps: [step(.schedule, t, at: at(17, 15)), step(.schedule, other, at: at(16))], context: c)
    XCTAssertEqual(rows.map(\.title), ["Send the quote to Robin", "Mix episode"])
    XCTAssertEqual(rows[0].detail, "Overdue, 30 min, free at \(TimeFormat.time(at(17, 15)))")
    XCTAssertEqual(rows[1].detail, "30 min, free at \(TimeFormat.time(at(16)))")
    XCTAssertNotNil(rows[0].step, "the step's action stays reachable")
  }

  func testMostUrgentFirstAndDismissedStepsStayAway() {
    let c = NudgeContext(data: AppData(), now: now, calendar: cal)
    let steps = [step(.schedule, TaskItem(title: "A"), at: at(16)), step(.schedule, TaskItem(title: "B"), at: at(17))]
    let nudges = [nudge(.noDailySync, weight: 50), nudge(.overbookedDay, weight: 80)]
    let rows = CoachSuggestion.merge(nudges: nudges, steps: steps, context: c)
    XCTAssertEqual(rows.map(\.weight), rows.map(\.weight).sorted(by: >))
    XCTAssertEqual(rows.count, 4)
    let id = rows.first { $0.title == "A" }!.id
    XCTAssertFalse(CoachSuggestion.merge(nudges: nudges, steps: steps, context: c, dismissed: [id]).contains { $0.title == "A" })
    XCTAssertEqual(CoachSuggestion.merge(nudges: nudges, steps: steps, context: c, limit: 2).count, 2)
  }

  func testNeverShowsANegativeGap() {
    var d = AppData()
    let g = Goal(title: "Woodworking")
    d.goals = [g]
    let c = NudgeContext(data: d, now: now, calendar: cal, goalStatuses: [g.id: .behind])
    let row = CoachSuggestion.merge(nudges: [nudge(.goalBehind, goal: g.id, weight: 60, slot: at(13), detail: "Your plan: Walk first.")], steps: [], context: c)[0]
    XCTAssertEqual(row.title, "Woodworking")
    XCTAssertEqual(row.detail, "Behind plan, free at \(TimeFormat.time(at(13)))")
    XCTAssertEqual(row.plan, "Your plan: Walk first.")
  }
}
