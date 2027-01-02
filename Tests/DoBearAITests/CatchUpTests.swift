import DoBearCore
import XCTest

@testable import DoBearAI

/// "I'm so behind": the Coach asks for a catch-up and Replan's own rules choose what happens.
final class CatchUpTests: XCTestCase {
  private let cal = AppCalendar.current
  /// A Wednesday, 10:00.
  private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10))! }
  private func at(_ days: Int, _ hour: Int) -> Date { cal.date(byAdding: .day, value: days, to: cal.date(bySettingHour: hour, minute: 0, second: 0, of: now)!)! }

  private func preview(_ words: String) -> GatewayPreview {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .claudeCode, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.planner = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 540, endMinute: 1260))
    func add(_ title: String, _ start: Date, due: Date? = nil, hidden: Bool = false) {
      var t = TaskItem(title: title, estimateMinutes: 60, dueDate: due); t.isPrivate = hidden
      d.tasks.append(t); d.blocks.append(Block(title: title, taskId: t.id, start: start, end: start.addingTimeInterval(3600)))
    }
    for i in 0..<20 { add("Old errand \(i)", at(-9 - i, 9), due: at(-8 - i, 0)) }
    add("Hand in essay", at(-1, 14), due: at(2, 12))
    add("Clinic form", at(-1, 16), due: at(1, 12), hidden: true)
    add("Water plants", at(-2, 11))
    d.tasks.append(TaskItem(title: "Learn guitar", estimateMinutes: 60))
    let goal = Goal(title: "Pass politics"); d.goals = [goal]
    d.tasks.append(TaskItem(title: "Old recap", goalId: goal.id, estimateMinutes: 30, dueDate: at(-12, 0)))
    let walk = TaskItem(title: "Long walk", estimateMinutes: 60)
    d.tasks.append(walk); d.blocks.append(Block(title: walk.title, taskId: walk.id, start: at(2, 15), end: at(2, 16)))
    var input = CoachInput(data: d); input.now = now; input.words = words
    return ContextGateway.preview(skill: .coachChat, input: input)
  }
  private func decode(_ p: GatewayPreview, ops: String = "", edits: String) throws -> SkillResult {
    let log = AIRequestLogEntry(skill: "coachChat", provider: .claudeCode, sharedSummary: [], characterCount: 0, outcome: "")
    return try SkillValidator.decode(#"{"message":"Start with the essay.","ops":[\#(ops)],"edits":[\#(edits)]}"#, preview: p, log: log, allowIncompleteFallback: true)
  }
  private let catchUp = #"{"op":"catchUp","reason":"You were away"}"#

  func testBooksDueWorkFirstAndPutsOldWorkBack() throws {
    let p = preview("I'm so behind, sort my week out")
    let r = try decode(p, edits: catchUp)
    let ops = try XCTUnwrap(r.changeSet).ops
    XCTAssertEqual(ops.filter { $0.after != nil }.sorted { $0.after!.start < $1.after!.start }.map { $0.after!.title }, ["Clinic form", "Hand in essay", "Water plants"])
    XCTAssertEqual(ops.filter { $0.kind == .remove }.count, 20)
    XCTAssertFalse(r.message.contains("It all fits"))
    XCTAssertTrue(r.message.contains("Due soon, so first: Hand in essay."), r.message)
    XCTAssertFalse(r.message.contains("Clinic"), "a private item is never named: the chat goes to the AI")
  }

  func testPlansAroundWhatElseTheyMention() throws {
    let r = try decode(preview("I'm behind. my mum is here today 10 to 3"),
      edits: #"{"op":"create","title":"Mum visits","minutes":300,"start":"2026-12-23T10:00","reason":"Visit"},"# + catchUp)
    let set = try XCTUnwrap(r.changeSet)
    XCTAssertTrue(set.ops.compactMap(\.after).allSatisfy { $0.start >= at(0, 15) }, "\(set.ops.compactMap(\.after).map(\.start))")
    XCTAssertEqual(set.edits?.count, 1)
  }

  func testTellsTheCoachHowFarBehind() throws {
    let text = preview("what should I do first?").rawPrompt
    XCTAssertTrue(text.contains(#""missed":23"#) && text.contains(#""tooOldToRebook":20"#) && text.contains(#""dueFirst":["Hand in essay"]"#))
    XCTAssertFalse(text.contains("Clinic"))
  }

  func testWords() {
    for t in ["I'm so behind", "im way behind on everything", "I missed everything yesterday", "idk where to start", "I don’t know where to start", "help me catch up", "i didn't do anything this week"] {
      XCTAssertTrue(OwnerWords.isBehind(t), t); XCTAssertTrue(ChatIntent.wantsChanges(t), t)
    }
    for t in ["I'm not behind", "am I behind?", "the shop behind the station", "I'm behind, but don't change anything", "I missed the bus"] { XCTAssertFalse(OwnerWords.isBehind(t), t) }
  }

  /// "Sort it out" from someone with too much on once booked piano practice they never mentioned.
  func testNothingNewIsBookedForSomeoneWithTooMuchOn() throws {
    func book(_ words: String) throws -> SkillResult {
      let p = preview(words), ref = try XCTUnwrap(p.slots.first { $0.value.task.title == "Learn guitar" }?.key)
      return try decode(p, ops: #"{"item":"Learn guitar","slot":"\#(ref)","start":"2026-12-24T17:00","end":"2026-12-24T18:00","reason":"Free"}"#, edits: "")
    }
    XCTAssertNotNil(try book("add learn guitar to my week").changeSet)
    XCTAssertNotNil(try book("I have too much on, but book the guitar").changeSet)
    let r = try book("I have too much going on, sort everything out")
    XCTAssertNil(r.changeSet); XCTAssertTrue(r.message.contains("you have enough on already"), r.message)
  }

  /// Behind and overloaded: only due work and goals are caught up; errands wait on the list.
  func testCatchingUpIsLighterForSomeoneWithTooMuchOn() throws {
    let p = preview("I'm behind and there's too much going on")
    XCTAssertFalse(p.easeable.isEmpty)
    let ops = try XCTUnwrap(try decode(p, edits: catchUp).changeSet).ops
    XCTAssertEqual(Set(ops.compactMap(\.after?.title)), ["Clinic form", "Hand in essay"])
    XCTAssertEqual(ops.filter { $0.kind == .remove }.count, 21)
  }

  func testASweepKeepsGoalWorkUnlessTheyMeantAll() throws {
    func sweep(_ words: String) throws -> Int {
      let p = preview(words)
      let rows = p.editTasks.filter { $0.value.title.hasPrefix("Old errand") || $0.value.goalId != nil }.map { #"{"op":"delete","task":"\#($0.key)","reason":"Old"}"# }
      XCTAssertGreaterThan(rows.count, 10)
      return try decode(p, edits: rows.joined(separator: ",")).changeSet?.edits?.filter { $0.subject == "Old recap" }.count ?? 0
    }
    XCTAssertEqual(try sweep("get rid of the old junk so I can start fresh"), 0)
    XCTAssertEqual(try sweep("delete everything overdue"), 1)
    XCTAssertEqual(try sweep("delete the old errands and the recap"), 1)
  }

  func testNothingAfterItsDueDateUnlessTheyNameTheDay() throws {
    func move(_ words: String) throws -> SkillResult {
      let p = preview(words), ref = try XCTUnwrap(p.slots.first { $0.value.task.title == "Hand in essay" }?.key)
      return try decode(p, ops: #"{"item":"Hand in essay","slot":"\#(ref)","start":"2026-12-26T15:00","end":"2026-12-26T16:00","reason":"Free"}"#, edits: "")
    }
    let late = try move("reschedule the essay")
    XCTAssertNil(late.changeSet); XCTAssertTrue(late.message.contains("after its due date"), late.message)
    XCTAssertNotNil(try move("move the essay to saturday").changeSet)
  }
}

extension CatchUpTests {
  func testFactsWhenNothingFits() {
    var plan = ChangeSet(source: .rule, title: "Replan", ops: [])
    plan.notPlaced = [UUID()]
    XCTAssertEqual(CatchUp.facts(plan, AppData(), shared: [], now: Date())?["cannotFitBeforeDue"] as? Int, 1)
  }
}

extension CatchUpTests {
  private func missedPreview(pin: Bool, minutes: Int? = nil) -> GatewayPreview {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    let t = TaskItem(title: "Outline", estimateMinutes: 60)
    var b = Block(title: t.title, taskId: t.id, start: at(-1, 9), end: at(-1, 10))
    b.isPinned = pin
    d.tasks = [t]; d.blocks = [b]
    if let minutes {
      var session = FocusSession(title: t.title, blockId: b.id, start: b.start, plannedMinutes: 60)
      if minutes > 0 { session.end = b.start + Double(minutes * 60) }
      d.sessions = [session]
    }
    var input = CoachInput(data: d); input.now = now; input.words = "Reschedule missed Outline today"
    return ContextGateway.preview(skill: .coachChat, input: input)
  }

  func testMissedPinMovesInsteadOfDuplicatingAndRunningSessionStays() {
    let p = missedPreview(pin: true)
    XCTAssertEqual(p.slots.values.compactMap { $0.block?.id }, p.blocks.map(\.id))
    XCTAssertTrue(missedPreview(pin: false, minutes: 0).slots.isEmpty)
  }
}

extension CatchUpTests {
  func testMissedMoveUsesFocusBalance() throws {
    let p = missedPreview(pin: false, minutes: 30)
    let key = try XCTUnwrap(p.slots.keys.first)
    let iso = ISO8601DateFormatter()
    let op = #"{"slot":"\#(key)","item":"Outline","start":"\#(iso.string(from: at(0, 11)))","end":"\#(iso.string(from: at(0, 12)))","reason":"Free"}"#
    XCTAssertEqual(try decode(p, ops: op, edits: "").changeSet?.ops.first?.after?.minutes, 30)
  }
}

extension CatchUpTests {
  func testCatchUpExplainsStepOrder() {
    XCTAssertTrue(preview("I missed everything").rawPrompt.contains("move missed steps together"))
  }
}
