import XCTest
import DoBearCore
@testable import DoBearAI

final class CoachPermissionsTests: XCTestCase {
  func testConversationAndRevocation() {
    var settings = AISettings(enabled: true)
    var grant = ConversationGrant()
    let limited = CoachScope(shares: [.tasks], range: .today)
    XCTAssertFalse(grant.covers(limited, settings: settings))
    grant.record(limited, settings: settings)
    XCTAssertTrue(grant.covers(limited, settings: settings))
    XCTAssertFalse(grant.covers(.init(shares: [.tasks, .schedule], range: .today), settings: settings))
    XCTAssertFalse(grant.covers(.init(shares: [.tasks], range: .today, moreHistory: true), settings: settings))
    CoachAction.weekly.set(true, in: &settings)
    XCTAssertTrue(CoachAction.weekly.allowed(settings))
    XCTAssertFalse(CoachAction.daily.allowed(settings))
    settings.sharing[.journal] = .full
    XCTAssertFalse(CoachAction.weekly.allowed(settings))
    CoachAction.weekly.set(false, in: &settings)
    XCTAssertTrue(settings.standingActions?.isEmpty == true)
  }

  func testNoAutomaticContactByDefaultAndFixedFacts() {
    XCTAssertFalse(Defaults.morningBriefing)
    XCTAssertEqual(Defaults.reminderWording, .off)
    XCTAssertTrue(ReminderCopy.permits(.goalBehind, mode: .reflective))
    XCTAssertFalse(ReminderCopy.permits(.lateStart, mode: .reflective))
    XCTAssertFalse(ReminderCopy.permits(.meetingWithoutPrep, mode: .reflective))
    let n = Nudge(id: "1", kind: .lateStart, title: "Reading", detail: "15 min left at 10:30", actions: [.startFocus],
                  fact: CoachFact(text: "", plainText: ""), blockID: nil, taskID: nil, goalID: nil, weight: 0)
    XCTAssertNotNil(ReminderCopy.verified("You have 15 min left at 10:30.", for: n))
    XCTAssertNil(ReminderCopy.verified("15 min left at 10:45.", for: n))
    XCTAssertNil(ReminderCopy.verified("Cancel it. 15 min left at 10:30.", for: n))
  }

  func testPlanningRulesRespectScope() {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true)
    d.settings.ai.coachRules = "No calls after 17:00"
    var i = CoachInput(data: d)
    i.words = "Plan today"
    i.scope = CoachScope(shares: [.tasks, .schedule])
    XCTAssertTrue(ContextGateway.preview(skill: .coachChat, input: i).rawPrompt.contains("No calls after 17:00"))
    i.scope = CoachScope(shares: [])
    XCTAssertFalse(ContextGateway.preview(skill: .coachChat, input: i).rawPrompt.contains("No calls after 17:00"))
  }
}
