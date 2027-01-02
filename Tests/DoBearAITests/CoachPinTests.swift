import XCTest
import DoBearCore
@testable import DoBearAI

/// Coach judges what has to stay put, but only at a time the owner or the event set.
final class CoachPinTests: XCTestCase {
  private let cal = Calendar.current
  private let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
  /// Monday 28 December, 9 AM.
  private var now: Date { at(28, 9) }
  private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
  }
  private func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

  private func preview(_ words: String, history: [CoachTurn] = [], waiting: [ChangeSet] = [], pinned: Bool? = nil) -> GatewayPreview {
    var data = AppData()
    data.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    if let pinned {
      let task = TaskItem(title: "Dentist", estimateMinutes: 60, now: now)
      var block = Block(title: "Dentist", taskId: task.id, start: at(30, 15), end: at(30, 16), now: now)
      block.isPinned = pinned
      data.tasks = [task]
      data.blocks = [block]
    }
    var i = CoachInput(data: data)
    i.now = now
    i.words = words
    i.history = history
    i.waiting = waiting
    i.scope = CoachScope(shares: [.goals, .tasks, .schedule])
    return ContextGateway.preview(skill: .coachChat, input: i)
  }
  private func create(_ title: String, _ start: Date, fixed: Bool?, _ p: GatewayPreview, message: String = "I’d add it.") throws -> SkillResult {
    let pin = fixed.map { #","fixed":\#($0)"# } ?? ""
    return try SkillValidator.decode(#"{"message":"\#(message)","ops":[],"edits":[{"op":"create","title":"\#(title)","minutes":60,"start":"\#(iso(start))","reason":"Asked"\#(pin)}]}"#, preview: p, log: log)
  }
  private func block(_ r: SkillResult) -> Block? { r.changeSet?.edits?.compactMap(\.block).first }

  func testAnAppointmentIsPinnedAndSaidSo() throws {
    for words in ["I have a dentist appointment on Wednesday at 7pm", "book the dentist Wednesday 7pm", "dentist wed 7pm",
      "I have the dentist Wednesday at 7pm, it can’t move", "dentist Wednesday 7pm and that can't be changed", "don’t let me forget the dentist Wednesday at 7pm"] {
      let r = try create("Dentist", at(30, 19), fixed: true, preview(words))
      XCTAssertEqual(block(r)?.isPinned, true, words)
      XCTAssertTrue(r.message.contains("pin"), r.message)
    }
    let earlier = preview("about an hour", history: [CoachTurn(.user, "I have a dentist appointment on Wednesday at 7pm"), CoachTurn(.coach, "How long is it?")])
    XCTAssertEqual(block(try create("Dentist", at(30, 19), fixed: true, earlier))?.isPinned, true, "the time came one message earlier")
  }

  func testWorkStaysMovable() throws {
    let r = try create("Gym", at(29, 18), fixed: nil, preview("book gym tomorrow at 6pm"))
    XCTAssertEqual(block(r)?.isPinned, false)
    XCTAssertFalse(r.message.contains("pin"), r.message)
  }

  func testATimeCoachPickedIsNeverPinned() throws {
    for words in ["book the dentist sometime Wednesday", "the dentist is on Tuesday at 10am", "the dentist form is due Wednesday at 10am", "I can’t do the dentist Wednesday at 10am"] {
      XCTAssertNotEqual((try? create("Dentist", at(30, 10), fixed: true, preview(words))).flatMap(block)?.isPinned, true, words)
    }
  }

  func testYesPinsWhatIsWaiting() throws {
    let first = try create("Dinner with Sam", at(30, 19), fixed: nil, preview("dinner with Sam Wednesday 7pm"), message: "I’d add it. Should I pin it?")
    XCTAssertEqual(block(first)?.isPinned, false)
    let p = preview("yes", history: [CoachTurn(.user, "dinner with Sam Wednesday 7pm"), CoachTurn(.coach, first.message)], waiting: [try XCTUnwrap(first.changeSet)])
    XCTAssertEqual(block(try create("Dinner with Sam", at(30, 19), fixed: true, p))?.isPinned, true)
  }

  private func pin(_ fixed: Bool, _ p: GatewayPreview) throws -> ChangeOp? {
    let ref = try XCTUnwrap(p.blockRefs.first?.key)
    return try SkillValidator.decode(#"{"message":"Done.","ops":[],"edits":[{"op":"pin","block":"\#(ref)","fixed":\#(fixed),"reason":"Asked"}]}"#, preview: p, log: log).changeSet?.ops.first
  }

  func testPinThatAtATimeCoachOffered() throws {
    let r = try create("Read chapter 4", at(29, 15), fixed: true, preview("pin that please"), message: "I’d pin it.")
    XCTAssertEqual(block(r)?.isPinned, true)
    let no = try create("Read chapter 4", at(29, 15), fixed: true, preview("read chapter 4 tomorrow"), message: "I’d book it and pin it.")
    XCTAssertEqual(block(no)?.isPinned, false)
    XCTAssertTrue(no.message.contains("isn’t pinned"), no.message)
    XCTAssertFalse(OwnerWords.asksToPin("don’t pin it"))
  }

  func testPinAndUnpinABooking() throws {
    let on = try XCTUnwrap(pin(true, preview("pin the dentist", pinned: false)))
    XCTAssertEqual(on.pinsOnly, true)
    XCTAssertTrue(CoachProposalText.lines(ChangeSet(source: .ai, title: "Coach", ops: [on]))[0].hasPrefix("pin Dentist"))
    let off = try XCTUnwrap(pin(false, preview("unpin the dentist", pinned: true)))
    XCTAssertEqual(off.pinsOnly, false)
    XCTAssertNil(try? pin(true, preview("pin the dentist", pinned: true)), "already pinned")
  }

  private func move(_ words: String, to start: Date, fixed: Bool? = nil) -> Block? {
    let p = preview(words, pinned: true)
    guard let slot = p.slots.first(where: { $0.value.task.title == "Dentist" })?.key else { return nil }
    let pin = fixed.map { #","fixed":\#($0)"# } ?? ""
    return try? SkillValidator.decode(#"{"message":"I’d move it.","ops":[{"slot":"\#(slot)","start":"\#(iso(start))","end":"\#(iso(start.addingTimeInterval(3600)))","reason":"Asked"\#(pin)}],"edits":[]}"#, preview: p, log: log).changeSet?.ops.first?.after
  }

  func testAPinnedBookingMovesOnlyToATimeTheOwnerGave() {
    let moved = move("the dentist moved to 4pm on Wednesday", to: at(30, 16))
    XCTAssertEqual(moved?.start, at(30, 16))
    XCTAssertEqual(moved?.isPinned, true)
    XCTAssertNil(move("the dentist moved to 4pm on Wednesday", to: at(30, 11)), "not the time given")
    XCTAssertNil(move("the dentist moved to 4pm", to: at(31, 16)), "another day")
    XCTAssertNil(move("tidy up my Wednesday", to: at(30, 11)), "nothing said about it")
    XCTAssertEqual(move("unpin the dentist and find a better time on Wednesday", to: at(30, 11), fixed: false)?.isPinned, false)
  }
}

extension CoachPinTests {
  func testNamedEveningDoesNotAuthoriseTheSameHourOnAnotherDay() throws {
    let p = preview("book the dentist Wednesday at 9pm")
    XCTAssertEqual(block(try create("Dentist", at(30, 21), fixed: nil, p))?.start, at(30, 21))
    XCTAssertThrowsError(try create("Dentist", at(29, 21), fixed: nil, p))
  }
}

extension CoachPinTests {
  func testPinEditCannotOverrideAnExplicitRefusal() throws {
    let p = preview("move the dentist later but don't pin it", pinned: false)
    XCTAssertNotNil(p.blockRefs.first)
    XCTAssertNil(try? pin(true, p))
    let fixed = preview("tidy the week but do not unpin the dentist", pinned: true)
    XCTAssertNotNil(fixed.blockRefs.first)
    XCTAssertNil(try? pin(false, fixed))
  }
}

extension CoachPinTests {
  func testOnlyARefusalToPinCounts() {
    XCTAssertTrue(OwnerWords.refusesPin(true, "I don’t want you to pin it"))
    XCTAssertFalse(OwnerWords.refusesPin(true, "don't forget to pin it"))
    XCTAssertFalse(OwnerWords.refusesPin(true, "don't unpin it"))
    XCTAssertFalse(OwnerWords.refusesPin(false, "don't pin it"))
  }
}
