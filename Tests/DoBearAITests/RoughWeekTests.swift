import DoBearCore
import XCTest

@testable import DoBearAI

/// "I'm having a bad week": Claude Code or Codex may lighten this week, and only with what the app offers.
final class RoughWeekTests: XCTestCase {
  private var now: Date {
    // Monday 09:00 of a normal week, so the rest of the week is ahead.
    let cal = AppCalendar.current
    let week = cal.dateInterval(of: .weekOfYear, for: Date(timeIntervalSince1970: 1_768_400_000))!
    return week.start.addingTimeInterval(9 * 3600)
  }
  private func preview(_ words: String, smart: Bool = true, provider: AIProviderKind = .claudeCode, history: [CoachTurn] = []) -> (GatewayPreview, Block, Block) {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: provider,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.ai.smartModel = smart
    var goal = Goal(title: "Learn Spanish"); goal.priority = .worth
    let due = TaskItem(title: "Hand in essay", estimateMinutes: 60, dueDate: now.addingTimeInterval(3 * 86400))
    let loose = Block(title: "Learn Spanish", goalId: goal.id, start: now.addingTimeInterval(86400), end: now.addingTimeInterval(86400 + 3600))
    let fixed = Block(title: "Hand in essay", taskId: due.id, start: now.addingTimeInterval(2 * 86400), end: now.addingTimeInterval(2 * 86400 + 3600))
    d.goals = [goal]; d.tasks = [due]; d.blocks = [loose, fixed]
    var input = CoachInput(data: d)
    input.now = now; input.words = words; input.history = history
    return (ContextGateway.preview(skill: .coachChat, input: input), loose, fixed)
  }
  private func reply(_ p: GatewayPreview, _ block: Block, op: String = "unschedule") throws -> SkillResult {
    let ref = try XCTUnwrap(p.blockRefs.first { $0.value.id == block.id }?.key)
    let log = AIRequestLogEntry(skill: "coachChat", provider: .claudeCode, sharedSummary: [], characterCount: 0, outcome: "")
    return try SkillValidator.decode(#"{"message":"Take it easy.","ops":[],"edits":[{"op":"\#(op)","block":"\#(ref)","reason":"Lighter week"}]}"#,
      preview: p, log: log, allowIncompleteFallback: true)
  }

  func testWords() {
    for t in ["I'm having a bad week", "I’m having a really rough week", "this week is too much", "it's been a tough week", "I'm overwhelmed this week",
      "Next week is going to be hard", "make this a lighter week", "can you lighten my week"] { XCTAssertTrue(OwnerWords.roughWeek(t), t) }
    for t in ["I had a bad week last week", "not a bad week", "last week was rough", "plan my week", "I'm having a bad day", "bad week, but don't change anything",
      "this isn't a bad week", "what's on this week?"] { XCTAssertFalse(OwnerWords.roughWeek(t), t) }
  }

  func testTooMuchWithoutTheWordWeek() {
    for t in ["I have too much work for the next 2-3 days", "I've got too much going on, sort everything out", "I’m so overwhelmed", "I can't do it all",
      "too many tasks today", "my day is way too packed", "lighten my load please"] { XCTAssertTrue(OwnerWords.tooMuch(t), t) }
    for t in ["I don't have too much work", "am I overbooked?", "do I have too much on this week?", "I was swamped yesterday", "too much salt", "I'm not overwhelmed",
      "I have too much work, just tell me what matters", "plan my day"] { XCTAssertFalse(OwnerWords.tooMuch(t), t) }
    XCTAssertEqual(OwnerWords.daysAhead("the next 2-3 days"), 3)
    XCTAssertEqual(OwnerWords.daysAhead("the next 5 days"), 5)
    let (p, loose, _) = preview("I have too much work for the next 2-3 days")
    XCTAssertEqual(p.easeable, [loose.id])
    XCTAssertTrue(p.rawPrompt.contains("Too much on"))
  }

  /// Coach offered to take blocks off and the owner said "sort it all out": that is a yes to all of it.
  func testSortItAllOutAcceptsTheOffer() throws {
    let offer = "I'd move the essay, and take the nine overdue Workout blocks off the calendar; want me to propose both changes?"
    for yes in ["sort it all out", "Sort everything out please", "do both", "fix it all", "all of it"] {
      let (p, _, fixed) = preview(yes, history: [CoachTurn(.user, "how is today?"), CoachTurn(.coach, offer)])
      XCTAssertTrue(p.mayRemove, yes)
      XCTAssertEqual(try reply(p, fixed).changeSet?.ops.map(\.kind), [.remove], yes)
    }
    let taking = preview("sort it all out", history: [CoachTurn(.user, "hi"), CoachTurn(.coach, "I'd keep one Workout, taking the other 22 overdue Workout blocks off the calendar.")]).0
    XCTAssertTrue(taking.mayRemove)
    XCTAssertFalse(preview("sort it all out", history: [CoachTurn(.user, "hi"), CoachTurn(.coach, "Shall I move the essay to Friday?")]).0.mayRemove)
    for no in ["fix it to 3pm", "make it 90 minutes", "sort my notes out"] { XCTAssertFalse(OwnerWords.agrees(no), no) }
  }

  func testOffersOnlyFlexibleBlocks() throws {
    let (p, loose, fixed) = preview("I'm having a bad week")
    XCTAssertEqual(p.easeable, [loose.id])
    XCTAssertTrue(p.rawPrompt.contains("Too much on"))
    XCTAssertEqual(try reply(p, loose).changeSet?.ops.map(\.kind), [.remove])
    let kept = try reply(p, fixed)
    XCTAssertNil(kept.changeSet)
    XCTAssertTrue(kept.message.contains("it should stay this week"))
  }

  func testWorksWithoutSmartModelOnClaudeAndCodex() {
    XCTAssertFalse(preview("I'm having a bad week", smart: false).0.easeable.isEmpty)
    XCTAssertTrue(preview("I'm having a bad week", provider: .lmStudio).0.easeable.isEmpty)
    XCTAssertFalse(preview("I'm having a bad week", provider: .codex).0.easeable.isEmpty)
    XCTAssertTrue(preview("How is my week looking?").0.easeable.isEmpty)
  }

  func testFollowUpStillWorks() {
    let history = [CoachTurn(.user, "I'm having a bad week"), CoachTurn(.coach, "I'd take Spanish off.")]
    XCTAssertFalse(preview("yes, but keep the essay", history: history).0.easeable.isEmpty)
  }
}

extension RoughWeekTests {
  func testAcceptedCalendarOfferIncludesFlexibleBlocks() {
    let p = preview("sort it all out", provider: .codex, history: [CoachTurn(.coach, "I’d take the overdue Workout blocks off the calendar.")]).0
    XCTAssertFalse(p.easeable.isEmpty)
    XCTAssertTrue(p.rawPrompt.contains("does not request catchUp"))
  }
}
