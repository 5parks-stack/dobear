import DoBearCore
import XCTest

@testable import DoBearAI

/// Owner rule: the coach never shrinks a task. A new block spans the full estimate; only "make it 30 min" resizes.
final class CoachBlockLengthTests: XCTestCase {
  private let cal = Calendar.current
  private var now: Date { cal.date(bySettingHour: 10, minute: 0, second: 0, of: cal.date(from: DateComponents(year: 2026, month: 11, day: 24))!)! }
  private let task = TaskItem(title: "Introductory Astronomy", estimateMinutes: 120)

  private func input(_ words: String) -> CoachInput {
    var d = AppData()
    d.settings.ai = AISettings(
      enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }), labelsOnly: false)
    d.settings.planner.workDays = Set(1...7)
    d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 18 * 60)
    d.settings.planner.freezeHorizonMinutes = 0
    d.tasks = [task]
    var i = CoachInput(data: d)
    i.now = now
    i.words = words
    return i
  }

  private func decode(_ words: String, minutes: Int, offset: TimeInterval = 0) throws -> ChangeSet? {
    let p = ContextGateway.preview(skill: .coachChat, input: input(words))
    let body = p.rawPrompt.components(separatedBy: "<data>\n").last!.components(separatedBy: "\n</data>").first!
    let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
    let slot = try XCTUnwrap((json["tasks"] as! [[String: Any]]).first { $0["slot"] != nil })
    XCTAssertEqual(slot["minutes"] as? Int, 120)
    let f = ISO8601DateFormatter()
    let start = cal.date(byAdding: .day, value: 1, to: now)!.addingTimeInterval(offset)
    let reply = """
      {"message":"Booked.","ops":[{"slot":"\(slot["slot"]!)","start":"\(f.string(from: start))","end":"\(f.string(from: start.addingTimeInterval(Double(minutes) * 60)))","reason":"Fits"}]}
      """
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    return try SkillValidator.decode(reply, preview: p, log: log).changeSet
  }

  func testCoachAddForTwoHourTaskStaysTwoHours() throws {
    let cs = try XCTUnwrap(try decode("Fit introductory astronomy in tomorrow", minutes: 5))
    XCTAssertEqual(cs.ops.first?.after?.minutes, 120)
    XCTAssertNil(cs.ops.first?.resizeAllowed)
  }

  func testEarlyStartShowsCorrectionOnTheOperation() throws {
    let cs = try XCTUnwrap(try decode("Fit introductory astronomy in tomorrow", minutes: 120, offset: -75 * 60))
    let op = try XCTUnwrap(cs.ops.first)
    XCTAssertEqual(op.localCorrection, true)
    XCTAssertTrue(op.reason.contains(" → "))
    XCTAssertEqual(cal.component(.hour, from: try XCTUnwrap(op.after?.start)), 9)
  }

  func testOwnerNamedLengthMayResize() throws {
    let cs = try XCTUnwrap(try decode("Fit it in tomorrow, make it 30 min", minutes: 30))
    XCTAssertEqual(cs.ops.first?.after?.minutes, 30)
    XCTAssertEqual(cs.ops.first?.resizeAllowed, true)
    XCTAssertEqual(BlockLength.enforce(cs, tasks: [task]).ops.first?.after?.minutes, 30)
  }
}

/// The coach may not book a habit twice on one day either.
final class CoachHabitPerDayTests: XCTestCase {
  func testSecondHabitBlockSameDayDropped() throws {
    let cal = Calendar.current
    let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: cal.date(from: DateComponents(year: 2026, month: 11, day: 24))!)!
    let habit = Habit(title: "Workout", schedule: .timesPerWeek, timesPerWeek: 5)
    var a = TaskItem(title: "Workout", estimateMinutes: 15); a.habitId = habit.id
    var b = TaskItem(title: "Workout", estimateMinutes: 15); b.habitId = habit.id
    var d = AppData()
    d.settings.ai = AISettings(
      enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }), labelsOnly: false)
    d.settings.planner.workDays = Set(1...7)
    d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 18 * 60)
    d.settings.planner.freezeHorizonMinutes = 0
    d.tasks = [a, b]
    d.habits = [habit]
    var input = CoachInput(data: d)
    input.now = now
    input.words = "Fit my workouts in tomorrow"
    let p = ContextGateway.preview(skill: .coachChat, input: input)
    let body = p.rawPrompt.components(separatedBy: "<data>\n").last!.components(separatedBy: "\n</data>").first!
    let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
    let slots = (json["tasks"] as! [[String: Any]]).compactMap { $0["slot"] as? String }
    XCTAssertEqual(slots.count, 2)
    let f = ISO8601DateFormatter()
    let t = cal.date(byAdding: .day, value: 1, to: now)!
    let reply = """
      {"message":"Both tomorrow.","ops":[
      {"slot":"\(slots[0])","start":"\(f.string(from: t))","end":"\(f.string(from: t.addingTimeInterval(900)))","reason":"a"},
      {"slot":"\(slots[1])","start":"\(f.string(from: t.addingTimeInterval(3600)))","end":"\(f.string(from: t.addingTimeInterval(4500)))","reason":"b"}]}
      """
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    let cs = try XCTUnwrap(try SkillValidator.decode(reply, preview: p, log: log).changeSet)
    XCTAssertEqual(cs.ops.count, 1)
  }
}

extension CoachBlockLengthTests {
  func testLinkedSplits() throws {
    func draft(_ minutes: [Int], whole: Bool = false) throws -> ChangeSet? {
      var i = input("Fit introductory astronomy in tomorrow")
      i.data.tasks[0].keepWhole = whole
      let p = ContextGateway.preview(skill: .coachChat, input: i)
      let key = try XCTUnwrap(p.slots.first?.key)
      let f = ISO8601DateFormatter()
      let ops = minutes.enumerated().map { index, length in
        ["slot": key, "start": f.string(from: now.addingTimeInterval(86400 + Double(index) * 7200)), "partMinutes": length] as [String: Any]
      }
      let data = try JSONSerialization.data(withJSONObject: ["message": "Two parts", "ops": ops])
      let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
      return try SkillValidator.decode(String(decoding: data, as: UTF8.self), preview: p, log: log).changeSet
    }
    let plan = try XCTUnwrap(draft([50,70]))
    XCTAssertEqual(plan.ops.compactMap(\.linkedSplit), [task.id, task.id])
    XCTAssertEqual(plan.ops.compactMap(\.after?.minutes), [50,70])
    XCTAssertThrowsError(try draft([20,100]))
    XCTAssertThrowsError(try draft([60,50]))
    XCTAssertThrowsError(try draft([60,60], whole: true))
    XCTAssertThrowsError(try draft([40,40,40]))
  }
}
