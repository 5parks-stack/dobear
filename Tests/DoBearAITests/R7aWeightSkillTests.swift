import XCTest
import DoBearCore
@testable import DoBearAI

/// Round 7a: the coach's milestone-weight proposal goes through the gateway and is validated strictly.
final class R7aWeightSkillTests: XCTestCase {
  func testSuggestMilestoneWeights() throws {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true)
    let g = Goal(title: "Run 6 miles"), other = Goal(title: "Secret", isPrivate: true)
    let m1 = Milestone(goalId: g.id, title: "First 3 miles", order: 0), m2 = Milestone(goalId: g.id, title: "First 6 miles", order: 1)
    d.goals = [g, other]
    d.milestones = [m1, m2, Milestone(goalId: other.id, title: "Hidden")]
    var input = CoachInput(data: d)
    input.selectedOnboardingGoal = g.id
    let preview = ContextGateway.preview(skill: .suggestMilestoneWeights, input: input)
    XCTAssertTrue(preview.rawPrompt.contains("First 3 miles"))
    XCTAssertFalse(preview.rawPrompt.contains("Hidden"))
    let log = AIRequestLogEntry(skill: "x", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let ok = try SkillValidator.decode(#"{"message":"Later is harder.","weights":[{"milestone":"m1","weight":35},{"milestone":"m2","weight":65}]}"#,
                                       preview: preview, log: log)
    XCTAssertEqual(ok.milestoneWeights[m1.id], 35)
    XCTAssertEqual(ok.milestoneWeights[m2.id], 65)
    // Missing a ref, unknown ref, out of range, or extra keys are rejected.
    XCTAssertThrowsError(try SkillValidator.decode(#"{"message":"x","weights":[{"milestone":"m1","weight":100}]}"#, preview: preview, log: log))
    XCTAssertThrowsError(try SkillValidator.decode(#"{"message":"x","weights":[{"milestone":"m1","weight":50},{"milestone":"m9","weight":50}]}"#, preview: preview, log: log))
    XCTAssertThrowsError(try SkillValidator.decode(#"{"message":"x","weights":[{"milestone":"m1","weight":150},{"milestone":"m2","weight":0}]}"#, preview: preview, log: log))
    XCTAssertThrowsError(try SkillValidator.decode(#"{"message":"x","weights":[],"extra":1}"#, preview: preview, log: log))
  }
}
