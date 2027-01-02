import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBearAI

/// "I can only study after 6pm" becomes a rule: the AI reads it, the owner keeps it, and every later request carries it.
@MainActor final class CoachRuleTests: XCTestCase {
  private let cal = AppCalendar.current
  private var now: Date { cal.date(from: DateComponents(year: 2040, month: 11, day: 27, hour: 10))! }
  private let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
  fileprivate var data = AppData()
  fileprivate let econ = Goal(title: "Economics"), secret = { var g = Goal(title: "Hartley debt"); g.isPrivate = true; return g }()
  private var study = TaskItem(title: "Read chapter 4", estimateMinutes: 60)

  override func setUp() {
    study.goalId = econ.id
    data = AppData()
    data.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    data.settings.planner = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1080), freezeHorizonMinutes: 0)
    data.goals = [econ, secret]
    data.tasks = [study]
  }
  fileprivate func preview(_ words: String) -> GatewayPreview {
    var input = CoachInput(data: data)
    input.words = words; input.now = now
    return ContextGateway.preview(skill: .coachChat, input: input)
  }
  fileprivate func reply(_ edits: String, ops: String = "", _ p: GatewayPreview) throws -> SkillResult {
    try SkillValidator.decode(#"{"message":"I'd remember that.","ops":[\#(ops)],"edits":[\#(edits)]}"#, preview: p, log: log)
  }
  fileprivate func keep(_ r: SkillResult) { for e in r.changeSet?.edits ?? [] { _ = e.apply(to: &data, now: now) } }
  fileprivate var saved: [PlanRule] { data.settings.planner.savedRules ?? [] }

  func testEveryProviderCanSaveARule() throws {
    for provider in [AIProviderKind.claudeCode, .codex, .lmStudio] {
      setUp()
      data.settings.ai.provider = provider
      let p = preview("i can only study economics after 6pm")
      XCTAssertFalse(p.answerOnly)
      XCTAssertTrue(p.rawPrompt.contains(#""op":"rule""#), "\(provider)")
      let r = try reply(#"{"op":"rule","text":"Economics only after 18:00","goal":"g1","from":"18:00","reason":"You asked"}"#, p)
      let edit = try XCTUnwrap(r.changeSet?.edits?.first)
      XCTAssertEqual(edit.subject, "Economics")
      XCTAssertEqual(edit.requested, true)
      keep(r)
      XCTAssertEqual(saved.map(\.from), [1080])
      XCTAssertEqual(saved.first?.goalId, econ.id)
      let next = preview("Move read chapter 4 to tomorrow")
      XCTAssertTrue(next.rawPrompt.contains("Economics only after 18:00"), "the rule goes with the next request")
      let slot = try XCTUnwrap(next.slots.values.first { $0.task.id == study.id })
      XCTAssertTrue(slot.free.allSatisfy { cal.component(.hour, from: $0.start) >= 18 })
      XCTAssertFalse(slot.free.isEmpty)
    }
  }

  func testChangeForgetAndSoftRules() throws {
    data.settings.planner.savedRules = [PlanRule(text: "Economics after 18:00", goalId: econ.id, from: 1080)]
    keep(try reply(#"{"op":"rule","rule":"r1","text":"Economics after 19:00","goal":"g1","from":"19:00","reason":"Later"}"#, preview("make that rule after 7 instead")))
    XCTAssertEqual(saved.map(\.from), [1140])
    keep(try reply(#"{"op":"rule","text":"Never two hard things in a row","reason":"You asked"}"#, preview("never put two hard things back to back")))
    XCTAssertEqual(saved.count, 2)
    XCTAssertFalse(saved[1].hasTimes)
    XCTAssertTrue(preview("plan my week").rawPrompt.contains("Never two hard things in a row"))
    keep(try reply(#"{"op":"forgetRule","rule":"r1","reason":"You asked"}"#, preview("forget the economics rule")))
    XCTAssertEqual(saved.map(\.text), ["Never two hard things in a row"])
  }

  func testDaysOnly() throws {
    keep(try reply(#"{"op":"rule","text":"Economics only on Tuesdays","goal":"g1","days":["tue"],"reason":"You asked"}"#, preview("economics only on tuesdays")))
    XCTAssertEqual(saved.first?.offDays, [1, 2, 4, 5, 6, 7])
    XCTAssertNil(saved.first?.days)
  }

  func testRulesNobodyGaveAreRefused() {
    let bad = [
      ("move read chapter 4 to tomorrow", #"{"op":"rule","text":"Economics in the morning","goal":"g1","to":"12:00","reason":"x"}"#),
      ("i can only study after 6pm", #"{"op":"rule","text":"After 20:00","goal":"g1","from":"20:00","reason":"x"}"#),
      ("i can only study after 6pm", #"{"op":"rule","text":"After 18:00","goal":"g9","from":"18:00","reason":"x"}"#),
      ("i can only study after 6pm", #"{"op":"rule","text":"After 18:00","goal":"g1","from":"6pm","reason":"x"}"#),
      ("never on any day", #"{"op":"rule","text":"Never","off":["mon","tue","wed","thu","fri","sat","sun"],"reason":"x"}"#),
      ("forget that rule", #"{"op":"forgetRule","rule":"r7","reason":"x"}"#),
    ]
    for (words, edit) in bad { XCTAssertThrowsError(try reply(edit, preview(words)), words + edit) }
  }

  func testARuleAboutSomethingPrivateStaysHere() {
    data.settings.planner.savedRules = [PlanRule(text: "Money stuff on Sundays", goalId: secret.id, offDays: [2]), PlanRule(text: "Hartley debt calls before noon", to: 720)]
    let p = preview("plan my week")
    XCTAssertFalse(p.rawPrompt.contains("Money stuff"))
    XCTAssertFalse(p.rawPrompt.contains("Hartley"))
    XCTAssertNil(p.ruleRefs["r1"])
    data.settings.ai.labelsOnly = true
    XCTAssertFalse(preview("plan my week").rawPrompt.contains("Money stuff"))
  }

  func testOneMessageCanSaveTheRuleAndPlanWithIt() throws {
    let parts = (1...4).map { #"{"title":"Topic \#($0) in depth","minutes":60,"note":"n"}"# }.joined(separator: ",")
    let r = try reply(#"{"op":"planWork","title":"Fiscal policy","goal":"g1","parts":[\#(parts)],"reason":"Steps"},{"op":"rule","text":"Economics after 18:00","goal":"g1","from":"18:00","reason":"You asked"}"#,
      preview("evenings are the only time i study. break down fiscal policy"))
    let blocks = (r.changeSet?.edits ?? []).compactMap(\.block)
    XCTAssertEqual(blocks.count, 4, r.message)
    XCTAssertTrue(blocks.allSatisfy { cal.component(.hour, from: $0.start) >= 18 })
    XCTAssertEqual(Set(blocks.map { cal.startOfDay(for: $0.start) }).count, 4)
  }

  func testATimeNamedNowBeatsTheRule() throws {
    data.settings.planner.savedRules = [PlanRule(text: "Economics after 18:00", goalId: econ.id, from: 1080)]
    let p = preview("book read chapter 4 tomorrow at 11am, just this once")
    let slot = try XCTUnwrap(p.slots.first { $0.value.task.id == study.id }?.key)
    let start = cal.date(bySettingHour: 11, minute: 0, second: 0, of: now.addingTimeInterval(86_400))!
    let f = ISO8601DateFormatter()
    let r = try reply("", ops: #"{"item":"Read chapter 4","slot":"\#(slot)","start":"\#(f.string(from: start))","end":"\#(f.string(from: start.addingTimeInterval(3600)))","reason":"You asked"}"#, p)
    XCTAssertEqual(r.changeSet?.ops.first?.after?.start, start)
  }

  func testWords() {
    for w in ["don't book anything before 10", "never on fridays", "no calls after 5pm"] {
      XCTAssertTrue(ChatIntent.wantsChanges(w), w)
      XCTAssertTrue(OwnerWords.mayHoldRule(w), w)
    }
    XCTAssertFalse(ChatIntent.wantsChanges("don't change anything, just tell me what's next"))
    XCTAssertFalse(OwnerWords.mayHoldRule("move the lab report to 3pm"))
  }
}

extension CoachRuleTests {
  func testTheReviewSaysWhatChangedAndTheLimitHolds() throws {
    data.settings.planner.savedRules = [PlanRule(text: "Economics after 18:00", goalId: econ.id, from: 1080)]
    let r = try reply(#"{"op":"rule","rule":"r1","text":"Fridays from 10 is fine","goal":"g1","from":"10:00","days":["fri"],"reason":"x"}"#,
      preview("economics from 10 on fridays is fine now"))
    let edit = try XCTUnwrap(r.changeSet?.edits?.first)
    XCTAssertEqual(edit.before, "Economics after 18:00")
    XCTAssertTrue(edit.reason.contains("except Fri"), edit.reason)
    keep(r)
    XCTAssertEqual(saved.map(\.from), [1080, 600])
    data.settings.planner.savedRules = (1...20).map { PlanRule(text: "Soft rule \($0)") }
    XCTAssertThrowsError(try reply(#"{"op":"rule","text":"Economics after 18:00","goal":"g1","from":"18:00","reason":"x"}"#, preview("economics only after 6pm")))
  }

  /// A daily habit in a rule: Coach sees the habit and the rule, and the habit's task for a named day is there to book.
  func testARuleAboutAHabitReachesCoach() throws {
    let brush = Habit(title: "Brush my teeth"), chess = Habit(title: "Play chess")
    data.habits = [brush, chess]
    data.settings.ai.coachRules = "First task is always brush my teeth"
    let cal = AppCalendar.current, now = cal.date(from: DateComponents(year: 2040, month: 11, day: 27, hour: 10))!
    let words = "Plan my whole day tomorrow"
    let ahead = CoachRules.habitTasks(for: words, data: data, now: now, calendar: cal)
    XCTAssertEqual(ahead.map(\.habitId), [brush.id])
    XCTAssertTrue(cal.isDate(try XCTUnwrap(ahead.first?.dueDate), inSameDayAs: now.addingTimeInterval(86_400)))
    data.tasks += ahead
    XCTAssertEqual(CoachRules.habitTasks(for: words, data: data, now: now, calendar: cal), [], "only once")
    XCTAssertEqual(CoachRules.habitTasks(for: "how is tomorrow looking?", data: data, now: now, calendar: cal), [])
    var input = CoachInput(data: data)
    input.words = words; input.now = now
    input.scope = .suggested(for: words, goals: data.goals, habits: data.habits ?? [], rules: CoachRules.all(data.settings))
    let sent = ContextGateway.preview(skill: .coachChat, input: input).rawPrompt
    XCTAssertTrue(sent.contains("First task is always brush my teeth"))
    XCTAssertFalse(CoachScope.suggested(for: words, goals: [], habits: [chess], rules: CoachRules.all(data.settings)).shares.contains(.focus))
    XCTAssertTrue(CoachRules.needCoach(data.settings))
    data.settings.ai.coachRules = " "
    data.settings.planner.savedRules = [PlanRule(text: "Economics after 18:00", goalId: econ.id, from: 1080)]
    XCTAssertFalse(CoachRules.needCoach(data.settings), "the planner keeps to hours by itself")
  }
}
