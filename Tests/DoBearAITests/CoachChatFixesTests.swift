import DoBearCore
import XCTest

@testable import DoBearAI

private final class ScriptedProvider: SealedProvider, @unchecked Sendable {
  let kind: AIProviderKind = .codex
  var replies: [String]
  var requests: [SealedRequest] = []
  init(_ replies: [String]) { self.replies = replies }
  func status() async -> ProviderStatus { ProviderStatus(available: true, detail: "") }
  func complete(_ request: SealedRequest) async throws -> String {
    requests.append(request)
    return replies.removeFirst()
  }
}

final class CoachChatFixesTests: XCTestCase {
  private func data(labelsOnly: Bool) -> AppData {
    var d = AppData()
    d.settings.ai = AISettings(
      enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }),
      labelsOnly: labelsOnly)
    d.settings.ai.askBeforeSending = false
    let goal = Goal(title: "Run a marathon")
    let m = Milestone(goalId: goal.id, title: "Base phase", order: 0)
    d.goals = [goal]
    d.milestones = [m]
    d.tasks = [TaskItem(title: "Long run Sunday", goalId: goal.id, milestoneId: m.id), TaskItem(title: "Buy milk")]
    return d
  }

  func testDecodesInternalRefsAndCodesInBothModes() {
    for coded in [false, true] {
      let p = ContextGateway.preview(skill: .coachChat, input: CoachInput(data: data(labelsOnly: coded)))
      XCTAssertEqual(p.displayText("Do t1 then t2 for g1."), "Do Long run Sunday then Buy milk for Run a marathon.")
      if coded {
        XCTAssertEqual(p.displayText("G1.1.1 under G1.1 (G1); T1."), "Long run Sunday under Base phase (Run a marathon); Buy milk.")
      }
      // Whole tokens only: ordinary words, unknown refs and look-alikes stay.
      for text in ["at1 t1x t99 version 2.t1 email_t1 g10", "the s3 spec", "Sat 10am, m3 lot"] {
        XCTAssertEqual(p.displayText(text), text)
      }
    }
  }

  func testChatReplyRefsDecodedByValidator() throws {
    let p = ContextGateway.preview(skill: .coachChat, input: CoachInput(data: data(labelsOnly: false)))
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    let r = try SkillValidator.decode(#"{"message":"Start with t1.","ops":[]}"#, preview: p, log: log)
    XCTAssertEqual(r.message, "Start with Long run Sunday.")
  }

  func testTolerantParsing() throws {
    let p = ContextGateway.preview(skill: .coachChat, input: CoachInput(data: data(labelsOnly: false)))
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    let replies = [
      "```json\n{\"message\":\"Hi {there}\",\"ops\":[]}\n```",
      "Sure! Here is the plan:\n{\"message\":\"Hi {there}\",\"ops\":[]}\nHope that helps.",
      "{\"message\":\"Hi {there}\",\"ops\":[],\"confidence\":0.9}",
    ]
    for reply in replies {
      XCTAssertEqual(try SkillValidator.decode(reply, preview: p, log: log).message, "Hi {there}", reply)
    }
    // Still strict on refs and times.
    XCTAssertThrowsError(try SkillValidator.decode(
      #"{"message":"x","ops":[{"slot":"slot9","start":"2030-01-01T10:00:00Z","end":"2030-01-01T11:00:00Z","reason":"r"}]}"#,
      preview: p, log: log))
    XCTAssertThrowsError(try SkillValidator.decode("no json here", preview: p, log: log))
  }

  func testDayPlanIntentRecognizesFollowUpWithoutSwallowingConstraints() {
    for request in ["plan my day then", "Plan today!", "Could you please plan my day?", "help me plan my day"] {
      XCTAssertTrue(ChatIntent.isDayPlanRequest(request), request)
    }
    for request in ["who are you", "plan my week", "plan my day around a noon appointment", "show me my plan today"] {
      XCTAssertFalse(ChatIntent.isDayPlanRequest(request), request)
    }
  }

  func testRejectsConcatenatedAndNestedFragmentsAndLeakedJSON() {
    let p = ContextGateway.preview(skill: .coachChat, input: CoachInput(data: data(labelsOnly: false)))
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    for reply in [
      #"{"message":"I scheduled your day.","ops":[]} {"ops":[]}"#,
      #"{"response": {"message":"I scheduled your day.","ops":[]}"#,
      #"{"message":"Fitting work into your day. ops\":[]}\", {\"slot\":\"slot1\"}","ops":[]}"#,
    ] {
      XCTAssertThrowsError(try SkillValidator.decode(reply, preview: p, log: log), reply)
    }
  }

  func testLMStudioRelaxesOnlyTheExplicitlyRejectedOption() {
    let unsupported = LMStudioProvider.HTTPRejection(status: 400, detail: "reasoning_effort is unsupported for this model")
    XCTAssertTrue(unsupported.rejects("reasoning_effort"))
    XCTAssertFalse(unsupported.rejects("response_format"))
    let outOfMemory = LMStudioProvider.HTTPRejection(status: 400, detail: "Failed to load model: insufficient system resources")
    XCTAssertFalse(outOfMemory.rejects("response_format"))
    let serverError = LMStudioProvider.HTTPRejection(status: 500, detail: "response_format not supported")
    XCTAssertFalse(serverError.rejects("response_format"))
  }

  @MainActor func testRetriesOnceWithRepairNoteAndLogsBothAttempts() async throws {
    let d = data(labelsOnly: false)
    let provider = ScriptedProvider(["I think you should rest.", "```\n{\"message\":\"Rest.\",\"ops\":[]}\n```"])
    let service = CoachService(data: { d }, providers: { _ in [provider] })
    var logged: [AIRequestLogEntry] = []
    service.logSink = { logged.append($0) }
    let p = service.preview(skill: .coachChat, input: CoachInput(data: d))
    let r = try await service.send(p)
    XCTAssertEqual(r.message, "Rest.")
    XCTAssertEqual(provider.requests.count, 2)
    XCTAssertEqual(provider.requests[0].bytes, p.request.bytes)
    let second = String(decoding: provider.requests[1].bytes, as: UTF8.self)
    XCTAssertTrue(second.hasPrefix(p.rawPrompt))
    XCTAssertTrue(second.contains("only the JSON object"))
    XCTAssertEqual(logged.count, 1)
    XCTAssertTrue(logged[0].outcome.hasPrefix("Failed"))
    XCTAssertEqual(r.log.outcome, "Sent (retry)")
  }

  @MainActor func testSecondFailureThrows() async {
    let d = data(labelsOnly: false)
    let provider = ScriptedProvider(["nope", "still nope"])
    let service = CoachService(data: { d }, providers: { _ in [provider] })
    let p = service.preview(skill: .coachChat, input: CoachInput(data: d))
    do { _ = try await service.send(p); XCTFail() } catch { XCTAssertTrue(error is CoachSendFailure) }
    XCTAssertEqual(provider.requests.count, 2)
  }

  func testSmartModelAddsContextWithoutSharingPrivateGoalsOrChangingProvider() throws {
    var snapshot = data(labelsOnly: false)
    snapshot.settings.ai.smartModel = true
    var hidden = Goal(title: "Unshared-private-project")
    hidden.isPrivate = true
    snapshot.goals.append(hidden)
    var input = CoachInput(data: snapshot)
    input.words = "plan my day then"
    input.history = (1...15).map { CoachTurn(.user, "Turn-\($0)-Zebu") }
    input.scope = CoachScope.suggested(for: input.words, goals: snapshot.goals)
    let preview = ContextGateway.preview(skill: .coachChat, input: input)
    XCTAssertEqual(input.scope?.range, .today)
    XCTAssertEqual(preview.destination, .codex)
    XCTAssertTrue(preview.sharedSummary.contains("Smart Model"))
    XCTAssertTrue(preview.sharedSummary.contains("Conversation: 3 messages"))
    XCTAssertTrue(preview.rawPrompt.contains("Plan the remaining workday only"))
    XCTAssertTrue(preview.rawPrompt.contains("Turn-13-Zebu"))
    XCTAssertFalse(preview.rawPrompt.contains("Turn-12-Zebu"))
    XCTAssertFalse(preview.rawPrompt.contains("Unshared-private-project"))

    input.data.settings.ai.labelsOnly = true
    let coded = ContextGateway.preview(skill: .coachChat, input: input)
    XCTAssertFalse(coded.rawPrompt.contains("Turn-4-Zebu"))
    XCTAssertFalse(coded.rawPrompt.contains("plan my day then"))
  }

  func testChatHistoryCappedAtThree() {
    var input = CoachInput(data: data(labelsOnly: false))
    input.history = (1...6).map { CoachTurn($0 % 2 == 1 ? .user : .coach, "Turn-\($0)-Zebu") }
    let p = ContextGateway.preview(skill: .coachChat, input: input)
    for i in 1...3 { XCTAssertFalse(p.rawPrompt.contains("Turn-\(i)-Zebu")) }
    for i in 4...6 { XCTAssertTrue(p.rawPrompt.contains("Turn-\(i)-Zebu")) }
    XCTAssertTrue(p.sharedSummary.contains("Conversation: 3 messages"))
  }

  func testNonSmartLocalAnswerRetriesIncompleteReplyBeforeUsingFallback() throws {
    var d = data(labelsOnly: false)
    d.settings.ai.provider = .lmStudio
    var input = CoachInput(data: d)
    input.words = "who are you"
    let p = ContextGateway.preview(skill: .coachChat, input: input)
    let log = AIRequestLogEntry(skill: "coachChat", provider: .lmStudio, sharedSummary: [], characterCount: 0, outcome: "")
    let stub = #"{"message":"Here are the details: see below.","ops":[]}"#
    XCTAssertThrowsError(try SkillValidator.decode(stub, preview: p, log: log))
    let result = try SkillValidator.decode(stub, preview: p, log: log, allowIncompleteFallback: true)
    XCTAssertEqual(result.message, CoachAnswerQuality.missingContext)
    XCTAssertNil(result.changeSet)
  }

  func testSmartModelKeepsItsAnswerOnlyReply() throws {
    var d = data(labelsOnly: false)
    d.settings.ai.smartModel = true
    let p = ContextGateway.preview(skill: .coachChat, input: CoachInput(data: d))
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    let result = try SkillValidator.decode(#"{"message":"See below.","ops":[]}"#, preview: p, log: log)
    XCTAssertEqual(result.message, "See below.")
  }
}

extension CoachChatFixesTests {
  func testEnergyQuestionCannotScheduleEvenWithAutomaticMoves() throws {
    let words = "my energy is up, how can i replan my week to do everything today"
    XCTAssertFalse(ChatIntent.isDayPlanRequest(words))
    XCTAssertFalse(ChatIntent.wantsChanges(words))
    for automatic in [true, false] {
      var d = data(labelsOnly: false)
      d.settings.autoApply.replanMissedAutomatically = automatic
      var input = CoachInput(data: d)
      input.words = words
      let preview = ContextGateway.preview(skill: .coachChat, input: input)
      XCTAssertTrue(preview.slots.isEmpty)
      let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
      let reply = try SkillValidator.decode(#"{"message":"Try moving one task.","ops":[{"slot":"slot1","reason":"Move it"}]}"#, preview: preview, log: log)
      XCTAssertTrue(reply.changeSet?.isEmpty ?? true)
    }
  }

  func testChatCountsBothTaskLinksWithoutSendingNoteText() {
    var d = data(labelsOnly: false)
    var n = Note(text: "never send this standalone note")
    n.links = d.tasks.map { .task($0.id) }
    d.noteList = [n]
    let prompt = ContextGateway.preview(skill: .coachChat, input: CoachInput(data: d)).rawPrompt
    XCTAssertEqual(prompt.components(separatedBy: "linkedNoteCount").count, 3)
    XCTAssertFalse(prompt.contains(n.text))
  }
}

extension CoachChatFixesTests {
  func testLocalAndAIPlansRequireKeepOfCurrentProposalOnCoach() {
    for source in [ChangeSource.rule, .ai] {
      for title in ["Replan", "Plan my week", "Plan today", "Book slot"] {
        let plan = ChangeSet(source: source, title: title, ops: [])
        XCTAssertFalse(CoachPlanHygiene.canCommit(plan, pending: nil, kept: false, inCoach: true))
        XCTAssertFalse(CoachPlanHygiene.canCommit(plan, pending: plan.id, kept: false, inCoach: true))
        XCTAssertFalse(CoachPlanHygiene.canCommit(plan, pending: UUID(), kept: true, inCoach: true))
        XCTAssertTrue(CoachPlanHygiene.canCommit(plan, pending: plan.id, kept: true, inCoach: true))
      }
    }
  }
}
