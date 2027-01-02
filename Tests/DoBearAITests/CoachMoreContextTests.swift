import DoBearCore
import XCTest

@testable import DoBearAI

/// Opt-in "Earlier messages": off by default, visible in "What's shared", and never past the privacy rules.
final class CoachMoreContextTests: XCTestCase {
  private func data(provider: AIProviderKind = .codex, labelsOnly: Bool = false) -> AppData {
    var d = AppData()
    d.settings.ai = AISettings(
      enabled: true, provider: provider,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }), labelsOnly: labelsOnly)
    return d
  }
  private func input(_ d: AppData, more: Bool?, turns: Int = 20) -> CoachInput {
    var i = CoachInput(data: d)
    i.words = "and what about that?"
    i.history = (1...turns).map { CoachTurn($0 % 2 == 1 ? .user : .coach, "Turn-\($0)-Okapi") }
    if let more { i.scope = CoachScope(shares: [], moreHistory: more) }
    return i
  }

  func testDefaultsUnchanged() {
    XCTAssertFalse(CoachScope(shares: []).moreHistory)
    XCTAssertFalse(CoachScope.suggested(for: "how's my week going?", goals: []).moreHistory)
    XCTAssertEqual(CoachScope.historyLimit(base: 3, smart: false, compact: false, more: false), 3)
    XCTAssertEqual(CoachScope.historyLimit(base: 3, smart: true, compact: false, more: false), 3)
    XCTAssertEqual(CoachScope.historyLimit(base: 3, smart: false, compact: true, more: false), 3)
    for more in [nil, false] as [Bool?] {
      let p = ContextGateway.preview(skill: .coachChat, input: input(data(), more: more))
      XCTAssertTrue(p.sharedSummary.contains("Conversation: 3 messages"), "\(p.sharedSummary)")
      XCTAssertFalse(p.rawPrompt.contains("Turn-17-Okapi"))
      XCTAssertTrue(p.rawPrompt.contains("Turn-18-Okapi"))
    }
  }

  func testOptInSendsEarlierMessagesAndSaysSo() {
    let p = ContextGateway.preview(skill: .coachChat, input: input(data(), more: true))
    XCTAssertTrue(p.sharedSummary.contains("Conversation: 12 messages · earlier messages included"), "\(p.sharedSummary)")
    XCTAssertTrue(p.rawPrompt.contains("Turn-9-Okapi"))
    XCTAssertFalse(p.rawPrompt.contains("Turn-8-Okapi"))
    XCTAssertEqual(p.destination, .codex)  // provider unchanged
  }

  func testCompactLocalModelGetsSmallerCap() {
    XCTAssertEqual(CoachScope.historyLimit(base: 3, smart: false, compact: true, more: true), 6)
    let p = ContextGateway.preview(skill: .coachChat, input: input(data(provider: .lmStudio), more: true))
    XCTAssertTrue(p.sharedSummary.contains("Conversation: 6 messages · earlier messages included"), "\(p.sharedSummary)")
    XCTAssertTrue(p.rawPrompt.contains("Turn-15-Okapi"))
    XCTAssertFalse(p.rawPrompt.contains("Turn-14-Okapi"))
    XCTAssertEqual(p.destination, .lmStudio)
  }

  func testSmartModelNeverLowered() {
    XCTAssertEqual(CoachScope.historyLimit(base: 3, smart: true, compact: true, more: true), 12)
    XCTAssertEqual(CoachScope.historyLimit(base: 20, smart: true, compact: false, more: true), 20)
  }

  func testShortChatDoesNotClaimEarlierMessages() {
    let p = ContextGateway.preview(skill: .coachChat, input: input(data(), more: true, turns: 2))
    XCTAssertTrue(p.sharedSummary.contains("Conversation: 2 messages"), "\(p.sharedSummary)")
    XCTAssertFalse(p.sharedSummary.contains { $0.contains("earlier messages") })
  }

  func testLabelsOnlyStillWithholdsConversation() {
    let p = ContextGateway.preview(skill: .coachChat, input: input(data(labelsOnly: true), more: true))
    XCTAssertFalse(p.rawPrompt.contains("Okapi"))
    XCTAssertTrue(p.hiddenItems.contains("Conversation (labels only)"))
  }

  func testOtherSkillsIgnoreTheOption() {
    var i = input(data(), more: true)
    i.words = ""
    let p = ContextGateway.preview(skill: .planWeek, input: i)
    XCTAssertFalse(p.rawPrompt.contains("Okapi"))
  }
}

final class CoachProposalTextTests: XCTestCase {
  private func estimate(_ before: String, _ after: Int, reason: String = "") -> EditOp {
    var e = EditOp(kind: .estimate, subject: "Draft report", before: before, after: "\(after) min", reason: reason)
    e.minutes = after
    return e
  }

  func testEstimateReductionShowsBothAndAsksForACheck() {
    let e = estimate("60 min", 30)
    XCTAssertTrue(CoachProposalText.isReduction(e))
    XCTAssertEqual(CoachProposalText.estimateDelta(e), -30)
    XCTAssertEqual(CoachProposalText.change(e), "60 min → 30 min")
    XCTAssertEqual(CoachProposalText.reason(e), "Check that 30 min is enough time.")
    XCTAssertEqual(CoachProposalText.reason(estimate("60 min", 30, reason: "Fits before lunch.")),
                   "Fits before lunch.")
    XCTAssertEqual(CoachProposalText.reason(estimate("60 min", 30, reason: "You asked for half an hour.")),
                   "You asked for half an hour.")
  }

  func testEstimateIncreaseAndHourText() {
    let e = estimate("1 h 30 min", 120, reason: "Past sessions ran long.")
    XCTAssertEqual(CoachProposalText.estimateDelta(e), 30)
    XCTAssertEqual(CoachProposalText.change(e), "1 h 30 min → 120 min")
    XCTAssertEqual(CoachProposalText.reason(e), "Past sessions ran long.")
    XCTAssertFalse(CoachProposalText.isReduction(e))
  }

  func testEmptyReasonsShowNothing() {
    XCTAssertNil(CoachProposalText.reason(EditOp(kind: .due, subject: "x", before: "", after: "", reason: " ")), "no stock reason")
    let op = ChangeOp(kind: .remove, before: nil, after: nil, reason: "")
    XCTAssertNil(CoachProposalText.reason(op), "no stock reason")
    XCTAssertEqual(CoachProposalText.reason(ChangeOp(kind: .add, before: nil, after: nil, reason: "Morning focus")), "Morning focus")
    let rename = EditOp(kind: .rename, subject: "a", before: "a", after: "b", reason: "")
    XCTAssertEqual(CoachProposalText.change(rename), "a → b")
  }

  func testDecisionsComeFirstAndOrderIsStable() {
    let add1 = ChangeOp(kind: .add, before: nil, after: nil, reason: "a1")
    let move = ChangeOp(kind: .move, before: nil, after: nil, reason: "m")
    let remove = ChangeOp(kind: .remove, before: nil, after: nil, reason: "r")
    let add2 = ChangeOp(kind: .add, before: nil, after: nil, reason: "a2")
    let longer = estimate("30 min", 45)
    let shorter = estimate("60 min", 30)
    let due = EditOp(kind: .due, subject: "x", before: "", after: "Fri", reason: "")
    let rename = EditOp(kind: .rename, subject: "x", before: "x", after: "y", reason: "")
    var plan = ChangeSet(source: .ai, title: "Plan", ops: [add1, move, remove, add2])
    plan.edits = [rename, longer, due, shorter]
    let ids = CoachProposalText.ordered(plan).map(\.id)
    XCTAssertEqual(ids, [remove.id, shorter.id, due.id, rename.id, longer.id, move.id, add1.id, add2.id])
  }
}
