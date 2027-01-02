import DoBearCore
import XCTest

@testable import DoBearAI

final class R7DTests: XCTestCase {
  private func settings(journal: ShareLevel = .off) -> AISettings {
    var s = AISettings(enabled: true, provider: .codex)
    s.sharing[.journal] = journal
    return s
  }

  func testSystemPromptIsVersionedAndListsEverySkill() {
    let text = CoachSystemPrompt.text(settings: settings())
    XCTAssertTrue(text.contains("v\(CoachSystemPrompt.version)"))
    for skill in CoachSkill.allCases { XCTAssertTrue(text.contains(skill.displayName), skill.rawValue) }
    XCTAssertTrue(text.contains("ChangeSet"))
    XCTAssertTrue(text.contains("cannot"))
  }

  func testSystemPromptFollowsGatewaySettings() {
    let off = CoachSystemPrompt.text(settings: settings(journal: .off))
    XCTAssertTrue(off.contains("Turned off by the user:"))
    XCTAssertFalse(off.contains("- Journal ("))
    let on = CoachSystemPrompt.text(settings: settings(journal: .basic))
    XCTAssertTrue(on.contains("- Journal (basic)"))
  }

  func testSystemPromptIsPrependedToEveryProviderRequest() {
    var d = AppData()
    d.settings.ai = settings()
    for skill in CoachSkill.allCases {
      let preview = ContextGateway.preview(skill: skill, input: CoachInput(data: d))
      XCTAssertTrue(preview.rawPrompt.hasPrefix("[DoBear coach system prompt v"), skill.rawValue)
    }
  }

  func testEmptyOrNoOpPlanIsNothingToChange() {
    XCTAssertNil(CoachPlanHygiene.effective(nil))
    XCTAssertNil(CoachPlanHygiene.effective(ChangeSet(source: .ai, title: "x", ops: [])))
    let b = Block(title: "Write", start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600))
    let noop = ChangeOp(kind: .move, before: b, after: b, reason: "")
    XCTAssertNil(CoachPlanHygiene.effective(ChangeSet(source: .ai, title: "x", ops: [noop])))
    var moved = b
    moved.start = moved.start.addingTimeInterval(3600)
    moved.end = moved.end.addingTimeInterval(3600)
    let real = ChangeOp(kind: .move, before: b, after: moved, reason: "")
    XCTAssertEqual(CoachPlanHygiene.effective(ChangeSet(source: .ai, title: "x", ops: [noop, real]))?.ops.count, 1)
  }

  func testEveningReviewPrefillsTopThingDoneAsWin() {
    let cal = Calendar(identifier: .gregorian)
    let day = Date(timeIntervalSince1970: 86400 * 100)
    var top = TaskItem(title: "Ship the draft")
    top.topThingDay = day
    XCTAssertNil(ReviewPrefill.win(tasks: [top], day: day, calendar: cal))
    top.completedAt = day
    XCTAssertEqual(ReviewPrefill.win(tasks: [top], day: day, calendar: cal), "Win: Ship the draft")
  }
}
