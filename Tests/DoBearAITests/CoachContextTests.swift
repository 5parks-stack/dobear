import DoBearCore
import XCTest

@testable import DoBearAI

/// Context completeness, redaction and the coachChat → ChangeSet path.
final class CoachContextTests: XCTestCase {
  private let cal = Calendar.current
  private var now: Date { cal.date(bySettingHour: 10, minute: 0, second: 0, of: cal.date(from: DateComponents(year: 2026, month: 11, day: 24))!)! }

  private func fixture(labelsOnly: Bool = false, share: ShareLevel = .full) -> CoachInput {
    var d = AppData()
    d.settings.ai = AISettings(
      enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, share) }), labelsOnly: labelsOnly)
    d.settings.planner.workDays = Set(1...7)
    d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 18 * 60)
    d.settings.planner.freezeHorizonMinutes = 0
    d.settings.planner.rules = ["No meetings before 10"]
    d.settings.planner.restDays = [cal.date(byAdding: .day, value: 3, to: cal.startOfDay(for: now))!]
    let season = Season(title: "Autumn push", start: now.addingTimeInterval(-10 * 86400), end: now.addingTimeInterval(80 * 86400))
    d.seasons = [season]
    var goal = Goal(title: "Ship the thesis")
    goal.seasonId = season.id
    goal.priority = .must
    let secret = Goal(title: "Secret goal", isPrivate: true)
    let m = Milestone(goalId: goal.id, title: "Draft chapter 2", dueDate: now.addingTimeInterval(5 * 86400), order: 0)
    d.goals = [goal, secret]
    d.milestones = [m]
    var top = TaskItem(title: "Write intro", goalId: goal.id, milestoneId: m.id, estimateMinutes: 90)
    top.topThingDay = cal.startOfDay(for: now)
    top.progress = 0.5
    var waiting = TaskItem(title: "Get feedback", goalId: goal.id)
    waiting.status = .waiting
    let prereq = TaskItem(title: "Collect data", estimateMinutes: 60)
    var locked = TaskItem(title: "Analyse data")
    locked.dependsOn = [prereq.id]
    let hidden = TaskItem(title: "Hidden thing", goalId: secret.id)
    let done = TaskItem(title: "Old done task", completedAt: now.addingTimeInterval(-40 * 86400))
    d.tasks = [top, waiting, prereq, locked, hidden, done]
    d.blocks = [Block(title: "Collect data", taskId: prereq.id, start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200))]
    d.habits = [Habit(title: "Morning walk")]
    var input = CoachInput(data: d)
    input.now = now
    input.seasonID = season.id
    input.words = "Move collect data to tomorrow"
    return input
  }

  private func payload(_ p: GatewayPreview) -> [String: Any] {
    let raw = p.rawPrompt
    let body = raw.components(separatedBy: "<data>\n").last!.components(separatedBy: "\n</data>").first!
    return try! JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
  }

  /// A goal block without a task once got a stand-in stamped "now", so the rebuilt request never matched and every
  /// message failed with "The context changed".
  func testGoalBlockWithoutATaskCanBeSent() {
    var input = fixture()
    input.data.blocks.append(Block(title: "Ship the thesis", goalId: input.data.goals[0].id, start: now.addingTimeInterval(10_800), end: now.addingTimeInterval(14_400)))
    let first = ContextGateway.preview(skill: .coachChat, input: input)
    Thread.sleep(forTimeInterval: 0.01)
    let second = ContextGateway.preview(skill: .coachChat, input: input)
    XCTAssertTrue(first.slots.values.contains { $0.task.title == "Ship the thesis" })
    XCTAssertEqual(first.slots, second.slots)
    XCTAssertEqual(first.request.sha256, second.request.sha256)
  }

  /// "Make part 2 longer and move it to Friday" works while part 1 is booked, but never puts part 2 first.
  func testALaterStepCanMoveWhileTheOneBeforeIsBooked() throws {
    var input = fixture()
    let first = input.data.tasks[2], second = input.data.tasks[3]
    input.data.blocks.append(Block(title: second.title, taskId: second.id, start: now.addingTimeInterval(86_400), end: now.addingTimeInterval(88_200)))
    let p = ContextGateway.preview(skill: .coachChat, input: input)
    let slot = try XCTUnwrap(p.slots.values.first { $0.task.id == second.id })
    let firstEnds = try XCTUnwrap(input.data.blocks.first { $0.taskId == first.id }?.end)
    XCTAssertFalse(slot.free.isEmpty)
    XCTAssertTrue(slot.free.allSatisfy { $0.start >= firstEnds })
    let row = try XCTUnwrap((payload(p)["tasks"] as? [[String: Any]])?.first { $0["title"] as? String == second.title })
    XCTAssertNil(row["locked"])
    XCTAssertNotNil(row["notBefore"])
    // Nothing booked before it: still locked.
    input.data.blocks.removeAll { $0.taskId == first.id }
    XCTAssertFalse(ContextGateway.preview(skill: .coachChat, input: input).slots.values.contains { $0.task.id == second.id })
  }

  func testTimingsAndPartsRespectTaskSharing() throws {
    var input = fixture()
    var task = input.data.tasks[0]
    var done = Subtask(title: "Read secret footnote", estimateMinutes: 15, completedAt: now)
    done.progressRole = .doneSoFar
    var remaining = Subtask(title: "Write revision", estimateMinutes: 45)
    remaining.progressRole = .remaining
    task.subtasks = [done, remaining]
    task.progress = nil
    input.data.tasks[0] = task

    let full = payload(ContextGateway.preview(skill: .coachChat, input: input))
    let fullRows = try XCTUnwrap(full["tasks"] as? [[String: Any]])
    let row = try XCTUnwrap(fullRows.first { $0["title"] as? String == task.title })
    XCTAssertEqual(row["minutes"] as? Int, 45)
    XCTAssertEqual(row["progress"] as? Int, 25)
    let parts = try XCTUnwrap(row["subtasks"] as? [[String: Any]])
    XCTAssertEqual(parts.compactMap { $0["minutes"] as? Int }, [15, 45])
    XCTAssertEqual(parts.compactMap { $0["done"] as? Bool }, [true, false])

    input.data.settings.ai.labelsOnly = true
    let coded = ContextGateway.preview(skill: .coachChat, input: input)
    XCTAssertFalse(coded.rawPrompt.contains(done.title))
    XCTAssertFalse(coded.rawPrompt.contains(remaining.title))
  }

  func testMainSkillsGetCompleteContext() {
    let expected: [CoachSkill: Set<String>] = [
      .planWeek: ["now", "season", "goals", "tasks", "topThing", "habits", "planner", "calendar", "candidates", "freeWindows", "focusEnergy"],
      .replanDay: ["now", "season", "goals", "tasks", "topThing", "habits", "planner", "calendar", "candidates", "freeWindows"],
      .coachChat: ["now", "season", "goals", "tasks", "topThing", "habits", "planner", "calendar", "candidates", "freeWindows", "message"],
      .catchUp: ["now", "goals", "tasks", "planner", "candidates", "freeWindows"],
      .suggestFocus: ["now", "tasks", "topThing", "planner", "candidates"],
      .restDay: ["now", "tasks", "planner", "candidates"],
      .weeklyReviewSummary: ["now", "season", "goals", "tasks", "habits", "planner", "focusEnergy"],
      .dailyReviewSummary: ["now", "goals", "tasks", "habits", "planner"],
      .nudge: ["now", "goals", "tasks", "planner"],
      .breakDownGoal: ["now", "goals", "tasks"],
      .brainDump: ["now", "goals"],
    ]
    for (skill, keys) in expected {
      var input = fixture()
      if skill == .breakDownGoal { input.selectedOnboardingGoal = input.data.goals[0].id }
      let json = payload(ContextGateway.preview(skill: skill, input: input))
      XCTAssertTrue(keys.isSubset(of: Set(json.keys)), "\(skill): missing \(keys.subtracting(json.keys))")
    }
  }

  /// Review answers go with the request the user makes from the review, saved or not and whatever the journal setting is.
  func testReviewAnswersReachTheCoach() throws {
    for skill in [CoachSkill.weeklyReviewSummary, .reviewAdvice, .planWeek] {
      var input = fixture()
      input.data.settings.ai.sharing[.journal] = .off
      XCTAssertNil(payload(ContextGateway.preview(skill: skill, input: input))["review"], "\(skill)")
      input.review = [ReviewAnswer("What helped?", " Mornings "), ReviewAnswer("What got in the way?", "Late nights"), ReviewAnswer("How did the week go?", "  ")]
      let preview = ContextGateway.preview(skill: skill, input: input)
      XCTAssertEqual(payload(preview)["review"] as? [[String: String]],
                     [["question": "What helped?", "answer": "Mornings"], ["question": "What got in the way?", "answer": "Late nights"]])
      XCTAssertTrue(preview.sharedSummary.contains("Your review answers: 2"))
      input.data.settings.ai.labelsOnly = true
      let coded = ContextGateway.preview(skill: skill, input: input)
      XCTAssertNil(payload(coded)["review"])
      XCTAssertFalse(coded.rawPrompt.contains("Late nights"))
    }
  }

  func testReviewAdviceReply() throws {
    let preview = ContextGateway.preview(skill: .reviewAdvice, input: fixture())
    let log = AIRequestLogEntry(skill: "test", provider: .claudeCode, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let result = try SkillValidator.decode(#"{"summary":"You kept going.","recommendations":["Stop at ten."]}"#, preview: preview, log: log)
    XCTAssertEqual(result.message, "You kept going.")
    XCTAssertEqual(result.recommendations, ["Stop at ten."])
    XCTAssertNil(result.changeSet)
    XCTAssertThrowsError(try SkillValidator.decode(#"{"summary":"Hi","recommendations":[]}"#, preview: preview, log: log))
  }

  /// Someone who let the weekly summary run without asking agreed before answers were part of it, so it asks again.
  func testReviewAnswersAreNamedInWhatIsAllowed() {
    let ai = AISettings(enabled: true, provider: .claudeCode)
    for action in [CoachAction.weekly, .daily, .week] { XCTAssertTrue(action.detail(ai).contains("Review answers")) }
    XCTAssertFalse(CoachAction.morning.detail(ai).contains("Review answers"))
    XCTAssertEqual(CoachAction(skill: .reviewAdvice), .weekly)
  }

  /// "Not doing this season" reaches the Coach, unless goals aren't fully shared or the line names a private goal.
  func testNotDoingIsSharedWithinTheGoalSetting() {
    func sent(_ change: (inout CoachInput) -> Void) -> [String]? {
      var input = fixture()
      for i in input.data.seasons.indices { input.data.seasons[i].notDoing = ["New side projects", "Work on Secret thing"] }
      change(&input)
      return (payload(ContextGateway.preview(skill: .planWeek, input: input))["season"] as? [String: Any])?["notDoing"] as? [String]
    }
    XCTAssertEqual(sent { _ in }, ["New side projects", "Work on Secret thing"])
    XCTAssertEqual(sent { input in
      var goal = input.data.goals[0]
      goal.id = UUID(); goal.title = "Secret thing"; goal.isPrivate = true
      input.data.goals.append(goal)
    }, ["New side projects"])
    XCTAssertNil(sent { $0.data.settings.ai.labelsOnly = true })
    XCTAssertNil(sent { input in for i in input.data.seasons.indices { input.data.seasons[i].notDoing = [] } })
  }

  func testFieldsArePresentAndCompact() {
    let p = ContextGateway.preview(skill: .planWeek, input: fixture())
    let json = payload(p)
    let planner = json["planner"] as! [String: Any]
    XCTAssertEqual((planner["workHours"] as! [String: Any])["start"] as? String, "09:00")
    XCTAssertEqual((planner["restDays"] as! [String]).count, 1)
    XCTAssertEqual(planner["rules"] as? [String], ["No meetings before 10"])
    XCTAssertEqual((planner["days"] as! [[String: Any]]).filter { $0["rest"] as? Bool == true }.count, 1)
    XCTAssertNotNil((json["now"] as! [String: String])["timeZone"])
    XCTAssertEqual((json["season"] as! [String: Any])["day"] as? Int, 11)
    let goal = (json["goals"] as! [[String: Any]])[0]
    XCTAssertEqual(goal["priority"] as? String, "must")
    XCTAssertNotNil(goal["progress"])
    XCTAssertEqual(((goal["milestones"] as! [[String: Any]])[0])["title"] as? String, "Draft chapter 2")
    let tasks = json["tasks"] as! [[String: Any]]
    let byTitle = Dictionary(uniqueKeysWithValues: tasks.map { ($0["title"] as! String, $0) })
    XCTAssertEqual(byTitle["Write intro"]?["topThing"] as? Bool, true)
    XCTAssertEqual(byTitle["Write intro"]?["minutes"] as? Int, 45)
    XCTAssertEqual(byTitle["Write intro"]?["progress"] as? Int, 50)
    XCTAssertEqual(byTitle["Get feedback"]?["status"] as? String, "waiting")
    XCTAssertEqual(byTitle["Analyse data"]?["locked"] as? Bool, true)
    XCTAssertNotNil(byTitle["Collect data"]?["scheduled"])
    XCTAssertNil(byTitle["Old done task"], "done tasks outside the window are not dumped")
    XCTAssertFalse(p.rawPrompt.contains("Hidden thing"))
    XCTAssertFalse(p.rawPrompt.contains("Secret goal"))
    XCTAssertTrue(p.sharedSummary.contains { $0.hasPrefix("Top Thing") })
    XCTAssertTrue(p.sharedSummary.contains { $0.hasPrefix("Planner: work hours") })
  }

  func testLabelsOnlyRedactsNewFields() {
    let p = ContextGateway.preview(skill: .coachChat, input: fixture(labelsOnly: true))
    for secret in ["Write intro", "Ship the thesis", "Autumn push", "Morning walk", "No meetings", "Draft chapter 2"] {
      XCTAssertFalse(p.rawPrompt.contains(secret), secret)
    }
    let json = payload(p)
    XCTAssertEqual((json["habits"] as! [[String: Any]])[0]["title"] as? String, "H1")
    XCTAssertEqual(p.displayText("Do H1"), "Do Morning walk")
    XCTAssertEqual(json["topThing"] as? String, "G1.1.1")
  }

  func testOffCategoriesStayOff() {
    var input = fixture()
    input.data.settings.ai.sharing[.tasks] = .off
    input.data.settings.ai.sharing[.calendar] = .off
    let json = payload(ContextGateway.preview(skill: .coachChat, input: input))
    for key in ["tasks", "topThing", "habits", "planner", "calendar", "candidates", "freeWindows"] { XCTAssertNil(json[key], key) }
  }

  func testChatCanMoveExistingBlockAndScheduleUnscheduledTask() throws {
    let p = ContextGateway.preview(skill: .coachChat, input: fixture())
    let rows = payload(p)["candidates"] as! [[String: String]]
    let move = try XCTUnwrap(rows.first { $0["action"] == "move" })
    let tasks = payload(p)["tasks"] as! [[String: Any]]
    let add = try XCTUnwrap(tasks.first { $0["slot"] != nil && $0["ref"] as? String == "t1" })
    XCTAssertFalse(rows.contains { $0["task"] == "t2" || $0["task"] == "t4" }
      || tasks.contains { $0["slot"] != nil && ["t2", "t4"].contains($0["ref"] as? String) }, "waiting and locked tasks get no slot")
    let f = ISO8601DateFormatter()
    let tomorrow = cal.date(byAdding: .day, value: 1, to: now)!
    let reply = """
      {"message":"Moved it to tomorrow.","ops":[
      {"slot":"\(move["slot"]!)","start":"\(f.string(from: tomorrow))","end":"\(f.string(from: tomorrow.addingTimeInterval(3600)))","reason":"You asked for tomorrow"},
      {"slot":"\(add["slot"]!)","start":"\(f.string(from: tomorrow.addingTimeInterval(7200)))","end":"\(f.string(from: tomorrow.addingTimeInterval(7200 + 45 * 60)))","reason":"Top Thing first"}]}
      """
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    let r = try SkillValidator.decode(reply, preview: p, log: log)
    let cs = try XCTUnwrap(r.changeSet)
    XCTAssertEqual(cs.source, .ai)
    XCTAssertEqual(cs.ops.map(\.kind), [.move, .add])
    XCTAssertEqual(cs.ops[0].before?.title, "Collect data")
    XCTAssertEqual(cs.ops[1].after?.title, "Write intro")
    // Outside work hours (3 AM) is not a free window: rejected.
    let night = cal.date(bySettingHour: 3, minute: 0, second: 0, of: tomorrow)!
    let bad = """
      {"message":"x","ops":[{"slot":"\(move["slot"]!)","start":"\(f.string(from: night))","end":"\(f.string(from: night.addingTimeInterval(3600)))","reason":"x"}]}
      """
    XCTAssertThrowsError(try SkillValidator.decode(bad, preview: p, log: log))
  }

  func testEmptyOpsIsAdviceOnly() throws {
    let p = ContextGateway.preview(skill: .coachChat, input: fixture())
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    XCTAssertNil(try SkillValidator.decode(#"{"message":"Nothing to change.","ops":[]}"#, preview: p, log: log).changeSet)
  }

  func testSystemPromptContents() {
    var s = AISettings(enabled: true, provider: .codex)
    let text = CoachSystemPrompt.text(settings: s)
    XCTAssertLessThanOrEqual(text.count + CoachSkill.chatInstructions.count, 17600)
    XCTAssertEqual(CoachSystemPrompt.version, "3.2")
    XCTAssertLessThanOrEqual(text.components(separatedBy: "\n").count, 60)
    for phrase in [
      "Top Thing", "Core goals", "work hours", "rest days", "80%", "Batch small tasks", "deep-work window",
      "Prefer moving over deleting", "exactly the JSON", "Never invent", "8 words or fewer", "empty ops list",
      "Never ask for or guess hidden data", "ChangeSet", "never preachy", "user's own task", "cannot",
    ] { XCTAssertTrue(text.contains(phrase), phrase) }
    s.labelsOnly = true
    XCTAssertTrue(CoachSystemPrompt.text(settings: s).contains("item codes"))
  }
}
