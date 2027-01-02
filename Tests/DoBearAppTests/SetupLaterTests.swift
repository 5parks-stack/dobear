@testable import DoBearAI
import DoBearCore
import XCTest

@testable import DoBear

/// Setup can be left at any step and continued later. Continuing never deletes, restores or overwrites what the user
/// did in the app in between.
@MainActor final class SetupLaterTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-setup-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.showOnboarding = true
  }
  override func tearDown() async throws {
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }

  private func open() -> OnboardingFlow {
    env.showOnboarding = true
    let flow = OnboardingFlow()
    flow.attach(env)
    return flow
  }

  /// Setup up to the letter, so its season, goals, milestones and tasks are saved.
  private func planned() -> OnboardingFlow {
    let flow = open()
    store.updateSettings { $0.userName = "Sam" }
    flow.journey.welcomed = true
    flow.advance()
    flow.journey.coachChosen = true
    flow.journey.ramble = "Run a 10k. Build a portfolio website. Learn Spanish basics"
    for _ in 0..<4 { flow.advance() }
    XCTAssertEqual(flow.journey.step, .promise)
    return flow
  }

  /// Pretend setup was left an hour ago, so edits made now count as later.
  private func leave(_ flow: OnboardingFlow) throws {
    flow.setUpLater()
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: SetupDraft.url(store).path)
  }

  private func commit(_ flow: OnboardingFlow) { flow.commitSeason(); flow.commitMilestones() }

  func testSkippingOpensABlankAppAndOffersToContinue() {
    let flow = open()
    XCTAssertTrue(flow.welcoming)
    flow.setUpLater()
    XCTAssertTrue(store.settings.onboardingCompleted)
    XCTAssertFalse(env.showOnboarding)
    XCTAssertTrue(env.setupWaiting)
    XCTAssertTrue(store.data.seasons.isEmpty)
    XCTAssertTrue(store.goals.isEmpty)
    XCTAssertFalse(open().welcoming)
    XCTAssertFalse(env.setupWaiting)
  }

  func testAnUnfinishedWelcomeShowsAgainOnTheNextLaunch() {
    _ = open()
    XCTAssertTrue(open().welcoming)
  }

  func testGoalsAddedWhileAwayJoinThePlan() throws {
    try leave(open())
    let season = Season(title: "Winter", start: AppCalendar.today(), end: AppCalendar.today().addingTimeInterval(45 * 86400))
    store.upsert(season, in: \.seasons)
    let mine = Goal(seasonId: season.id, title: "Mine"), loose = Goal(title: "Loose")
    store.upsert(mine, in: \.goals)
    store.upsert(loose, in: \.goals)
    let step = Milestone(goalId: mine.id, title: "My step")
    store.upsert(step, in: \.milestones)

    let flow = open()
    XCTAssertEqual(flow.journey.seasonID, season.id)
    XCTAssertEqual(flow.journey.seasonTitle, "Winter")
    XCTAssertEqual(Set(flow.journey.goals.map(\.id)), [mine.id, loose.id])
    commit(flow)
    XCTAssertEqual(store.data.seasons.filter { !$0.isDeleted }.map(\.end), [season.end])
    XCTAssertEqual(Set(store.goals.map(\.id)), [mine.id, loose.id])
    XCTAssertTrue(store.milestones.contains { $0.id == step.id })

    // Taking them out of the plan leaves them in the app.
    flow.journey.goals = []
    commit(flow)
    XCTAssertEqual(Set(store.goals.map(\.id)), [mine.id, loose.id])
  }

  func testDeletedAndFinishedWorkStaysThatWay() throws {
    let flow = planned()
    let goals = flow.journey.goals
    let mark = try XCTUnwrap(flow.journey.milestones(for: goals[2].id).first)
    try leave(flow)
    store.mutate { d in
      for i in d.goals.indices where d.goals[i].id == goals[0].id { d.goals[i].deletedAt = Date(); d.goals[i].updatedAt = Date() }
      for i in d.goals.indices where d.goals[i].id == goals[1].id { d.goals[i].completedAt = Date(); d.goals[i].updatedAt = Date() }
      for i in d.milestones.indices where d.milestones[i].id == mark.id { d.milestones[i].deletedAt = Date(); d.milestones[i].updatedAt = Date() }
    }
    let back = open()
    XCTAssertEqual(back.journey.goals.map(\.id), [goals[2].id])
    commit(back)
    XCTAssertEqual(Set(store.goals.map(\.id)), [goals[1].id, goals[2].id])
    XCTAssertNotNil(store.data.goals.first { $0.id == goals[1].id }?.completedAt)
    XCTAssertFalse(store.milestones.contains { $0.id == mark.id })
  }

  func testEditsMadeInTheAppWin() throws {
    let flow = planned()
    let goal = flow.journey.goals[0]
    let mark = try XCTUnwrap(flow.journey.milestones(for: goal.id).first)
    let task = try XCTUnwrap(mark.tasks.first)
    try leave(flow)
    let due = AppCalendar.today().addingTimeInterval(10 * 86400)
    let extra = TaskItem(title: "Extra", goalId: goal.id, milestoneId: mark.id)
    store.mutate { d in
      for i in d.goals.indices where d.goals[i].id == goal.id { d.goals[i].title = "Renamed"; d.goals[i].notes = "My notes"; d.goals[i].updatedAt = Date() }
      for i in d.milestones.indices where d.milestones[i].id == mark.id { d.milestones[i].title = "New step"; d.milestones[i].dueDate = due; d.milestones[i].updatedAt = Date() }
      for i in d.tasks.indices where d.tasks[i].id == task.id { d.tasks[i].title = "New task"; d.tasks[i].updatedAt = Date() }
      d.tasks.append(extra)
    }
    let back = open()
    commit(back)
    let saved = try XCTUnwrap(store.goals.first { $0.id == goal.id })
    XCTAssertEqual(saved.title, "Renamed")
    XCTAssertEqual(saved.notes, "My notes")
    XCTAssertEqual(store.milestones.first { $0.id == mark.id }?.title, "New step")
    XCTAssertEqual(store.milestones.first { $0.id == mark.id }?.dueDate, due)
    XCTAssertEqual(store.tasks.first { $0.id == task.id }?.title, "New task")
    XCTAssertTrue(store.tasks.contains { $0.id == extra.id })
  }

  func testRemovingADraftedGoalStillRemovesIt() throws {
    try leave(planned())
    let back = open()
    let gone = back.journey.goals.removeLast()
    back.journey.milestones.removeAll { $0.goalID == gone.id }
    commit(back)
    XCTAssertFalse(store.goals.contains { $0.id == gone.id })
    XCTAssertEqual(store.goals.count, back.journey.goals.count)
  }

  func testAnEndedSeasonStartsAFreshSetup() throws {
    let flow = planned()
    let old = flow.journey.seasonID
    try leave(flow)
    store.mutate { d in
      for i in d.seasons.indices { d.seasons[i].start = Date().addingTimeInterval(-90 * 86400); d.seasons[i].end = Date().addingTimeInterval(-6 * 86400) }
    }
    let back = open()
    XCTAssertNotEqual(back.journey.seasonID, old)
    XCTAssertTrue(back.isNewSeason)
  }

  func testHoursShownAreTheHoursSaved() throws {
    let flow = planned()
    var goal = flow.journey.goals[0]
    goal.weekSessions = 3; goal.sessionLength = 60; goal.weeklyHours = 6
    XCTAssertEqual(goal.weekText, "3 × 1 h · 3 h")
    goal.stepWeek(1)
    XCTAssertEqual(goal.savedWeeklyHours, 4)
    for _ in 0..<9 { goal.stepWeek(1) }
    XCTAssertEqual(goal.weekCount, 7)
    for _ in 0..<9 { goal.stepWeek(-1) }
    XCTAssertEqual(goal.weekCount, 1)
    flow.updateDraftGoal(goal)
    commit(flow)
    XCTAssertEqual(store.goals.first { $0.id == goal.id }?.weeklyHours, 1)
    goal.weekSessions = 0; goal.weeklyHours = 6
    goal.stepWeek(1)
    XCTAssertEqual(goal.savedWeeklyHours, 6.5)
    XCTAssertEqual(goal.weekText, "6 h 30 min")
  }

  func testRenamingAMilestoneKeepsItsTasksUntilAsked() throws {
    let flow = planned()
    let i = 0, before = flow.journey.milestones[i]
    XCTAssertFalse(before.tasksOutdated)
    flow.journey.milestones[i].title = "First 10 customers"
    XCTAssertTrue(flow.journey.milestones[i].tasksOutdated)
    XCTAssertEqual(flow.journey.milestones[i].tasks, before.tasks)
    flow.updateTasks(of: before.id)
    XCTAssertFalse(flow.journey.milestones[i].tasksOutdated)
    XCTAssertTrue(flow.journey.milestones[i].tasks[0].title.contains("First 10 customers"))
    XCTAssertNil(try JSONDecoder().decode(DraftMilestone.self, from: Data(#"{"id":"\#(UUID())","goalID":"\#(UUID())","title":"Old","tasks":[]}"#.utf8)).tasksFor)
  }

  func testAnswersToTheReworkedQuestionsAreRead() {
    let goals = [DraftGoal(title: "Pass the CFA exam", kind: .outcome), DraftGoal(title: "Write a book", kind: .project), DraftGoal(title: "Learn Spanish", kind: .standard)]
    let flow = OnboardingFlow(journey: SeasonJourney(), fixture: true)
    flow.journey.goals = goals
    flow.journey.questions = JourneyFallbacks.questions(for: goals)
    for q in flow.journey.questions {
      if q.prompt.contains("exam or result") { flow.journey.notes[q.prompt] = "20 March" }
      if q.prompt.contains("finished look like") { flow.journey.notes[q.prompt] = "Draft sent" }
    }
    XCTAssertEqual(flow.journey.questions.map(\.shownPrompt), ["When is the exam or result?", "How far through the material are you?",
      "What does finished look like?", "What usually stops you?"], "nothing is asked that the plan can’t use")
    flow.localPlan()
    XCTAssertNotNil(flow.journey.goals[0].resultDue)
    XCTAssertEqual(flow.journey.goals[1].doneDefinition, "Draft sent")
    XCTAssertEqual(flow.journey.milestones(for: goals[1].id).last?.title, "Draft sent")
  }

  private func asks(_ flow: OnboardingFlow, _ skill: CoachSkill = .draftSeasonGoals) -> Bool {
    flow.needsApproval(skill, destination: store.settings.ai.provider, settings: store.settings.ai)
  }

  func testApprovalCoversThisSetupForTheSameProviderOnly() throws {
    store.updateSettings { $0.ai.provider = .claudeCode }
    let flow = open()
    XCTAssertTrue(asks(flow, .seasonInterview))
    flow.journey.approveSending(to: .claudeCode)
    for skill in [CoachSkill.seasonInterview, .draftSeasonGoals, .draftMilestones, .draftManifesto] { XCTAssertFalse(asks(flow, skill)) }
    store.updateSettings { $0.ai.provider = .codex }
    XCTAssertTrue(asks(flow))

    let saved = try JSONDecoder().decode(SeasonJourney.self, from: JSONEncoder().encode(flow.journey))
    XCTAssertTrue(saved.sendingApproved(to: .claudeCode))
    XCTAssertFalse(saved.sendingApproved(to: .codex))

    store.updateSettings { $0.ai.provider = .claudeCode }
    flow.begin(.newSeason)
    XCTAssertTrue(asks(flow))
  }

  func testADraftWithoutAnApprovedProviderAsksAgain() throws {
    var journey = SeasonJourney()
    journey.sendApproved = true
    let data = try JSONEncoder().encode(journey)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("approvedProvider"))
    let old = try JSONDecoder().decode(SeasonJourney.self, from: data)
    XCTAssertTrue(old.sendApproved)
    for provider in AIProviderKind.allCases { XCTAssertFalse(old.sendingApproved(to: provider)) }
  }

  func testSkippingOrAStandingPermissionIsNotApproval() {
    store.updateSettings { $0.ai.enabled = true; $0.ai.provider = .claudeCode; $0.ai.providerChosen = true }
    let flow = open()
    var fellBack = false
    flow.ask(.seasonInterview, words: "Run a 10k", fallback: { fellBack = true }, completion: { _ in })
    XCTAssertNotNil(flow.pendingPreview)
    flow.skipCoach()
    XCTAssertTrue(fellBack)
    XCTAssertFalse(flow.journey.sendApproved)
    XCTAssertTrue(asks(flow))

    store.updateSettings { CoachAction.week.set(true, in: &$0.ai) }
    XCTAssertFalse(asks(flow, .planWeek))
    XCTAssertTrue(asks(flow))
  }

  func testPrivateGoalsStayLocalWithoutAsking() {
    store.updateSettings { $0.ai.enabled = true; $0.ai.provider = .claudeCode; $0.ai.providerChosen = true }
    let flow = open()
    let goal = DraftGoal(title: "Private")
    flow.journey.goals = [goal]
    store.updateSettings { $0.ai.privateGoalIds = [goal.id] }
    var fellBack = false
    flow.ask(.draftSeasonGoals, words: "Private", fallback: { fellBack = true }, completion: { _ in })
    XCTAssertTrue(fellBack)
    XCTAssertNil(flow.pendingPreview)
    XCTAssertNil(flow.busySkill)
  }

  func testFinishingRemovesTheDraft() {
    let flow = planned()
    flow.journey.drawSignature = false
    flow.journey.signature = "Sam"
    flow.advance()
    flow.advance()
    XCTAssertFalse(env.showOnboarding)
    XCTAssertFalse(env.setupWaiting)
    XCTAssertFalse(SetupDraft.exists(store))
  }

  // MARK: Going back to the goals

  /// On the big picture page with Claude Code chosen and approved. `replies` answers each request in turn.
  private func reading(_ words: String, ai: Bool = true, approved: Bool = true, _ replies: [String] = []) -> (OnboardingFlow, () -> [String]) {
    store.updateSettings { $0.userName = "Sam"; $0.ai.enabled = ai; $0.ai.provider = .claudeCode; $0.ai.providerChosen = true }
    let flow = open()
    flow.journey.welcomed = true
    flow.advance()
    flow.journey.coachChosen = true
    flow.journey.ramble = words
    if approved { flow.journey.approveSending(to: .claudeCode) }
    var sent: [String] = []
    flow.answer = { preview in
      sent.append(String(decoding: preview.request.bytes, as: UTF8.self))
      let log = AIRequestLogEntry(skill: "test", provider: .claudeCode, sharedSummary: [], characterCount: 0, outcome: "Sent")
      return try SkillValidator.decode(replies[min(sent.count, replies.count) - 1], preview: preview, log: log)
    }
    return (flow, { sent })
  }
  private func reply(_ titles: [String]) -> String {
    let goals = titles.map { #"{"title":"\#($0)","kind":"standard"}"# }.joined(separator: ",")
    let questions = ["one", "two", "three"].map { #"{"prompt":"Coach \#($0) \#(titles.count)?","goal":null,"options":[]}"# }.joined(separator: ",")
    return #"{"goals":[\#(goals)],"questions":[\#(questions)]}"#
  }
  private func settle(_ flow: OnboardingFlow) async {
    for _ in 0..<200 where flow.busySkill != nil { try? await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertNil(flow.busySkill)
  }

  func testAGoalAddedAfterGoingBackIsRead() {
    let (flow, _) = reading("Learn the piano\nGo to gym 4x a week", ai: false)
    flow.advance()
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Learn the piano", "Go to gym 4x a week"])
    let ids = flow.journey.goals.map(\.id)
    flow.journey.goals[1].title = "Gym four times a week"
    let q = flow.journey.questions[0]
    flow.journey.notes[q.prompt] = "Beginner"
    flow.back()
    flow.journey.ramble += "\nGet good marks in my college exams"
    flow.advance()
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Learn the piano", "Gym four times a week", "Get good marks in my college exams"])
    XCTAssertEqual(Array(flow.journey.goals.map(\.id).prefix(2)), ids)
    XCTAssertEqual(flow.journey.answer(for: q), "Beginner")
    XCTAssertTrue(flow.journey.questions.contains { $0.goal == "Get good marks in my college exams" })

    flow.removeGoal(ids[0])
    flow.back()
    flow.journey.ramble = "Learn the piano\nGo to gym 4x a week\nRead ten books"
    flow.advance()
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Gym four times a week", "Read ten books"])
  }

  func testLongAndManyGoalsAreNotDropped() {
    let long = "Get good marks in my college exams while also keeping up with the reading list every single week"
    let goals = JourneyFallbacks.goals(from: ["Run a 10k", "Learn Spanish", "Read ten books", "Save money", "Cook more", "Paint", long].joined(separator: "\n"))
    XCTAssertEqual(goals.count, 7)
    XCTAssertTrue(goals[6].title.count <= 70 && long.hasPrefix(goals[6].title))
  }

  func testContinueAsksTheCoachAgainOnlyWhenSomethingChanged() async {
    let (flow, sent) = reading("piano\ngym", [reply(["Learn to play the piano", "Go to the gym"]),
                                              reply(["Learn to play the piano", "Go to the gym", "Pass my college exams"])])
    flow.advance(); await settle(flow)
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Learn to play the piano", "Go to the gym"])
    XCTAssertTrue(flow.journey.questionsFromCoach)
    flow.back(); flow.advance(); await settle(flow)
    XCTAssertEqual(sent().count, 1)
    flow.back()
    flow.journey.ramble += "\ncollege exams"
    flow.advance(); await settle(flow)
    XCTAssertEqual(sent().count, 2)
    XCTAssertTrue(sent()[1].contains("Learn to play the piano"))
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Learn to play the piano", "Go to the gym", "Pass my college exams"])
  }

  func testGoingBackBeforeTheAnswerAsksAgain() async {
    let (flow, sent) = reading("piano\ngym", approved: false, [reply(["Learn to play the piano", "Go to the gym"])])
    flow.advance()
    XCTAssertNotNil(flow.pendingPreview)
    flow.back()
    XCTAssertTrue(flow.journey.goals.isEmpty)
    flow.advance()
    guard let preview = flow.pendingPreview else { return XCTFail("the coach wasn’t asked again") }
    flow.approve(preview)
    flow.back()
    XCTAssertNil(flow.busySkill)
    flow.advance(); await settle(flow)
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Learn to play the piano", "Go to the gym"])
    XCTAssertTrue(flow.journey.questionsFromCoach)
    XCTAssertLessThanOrEqual(sent().count, 2)
  }

  func testTurningTheCoachOnLaterReadsAndRewordsTheGoals() async {
    let (flow, sent) = reading("piano\ngym", ai: false, [reply(["Learn to play the piano", "Go to the gym"])])
    flow.advance()
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Piano", "Gym"])
    let q = flow.journey.questions[0]
    flow.journey.notes[q.prompt] = "Beginner"
    flow.back()
    store.updateSettings { $0.ai.enabled = true }
    flow.advance(); await settle(flow)
    XCTAssertEqual(sent().count, 1)
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Learn to play the piano", "Go to the gym"])
    XCTAssertTrue(flow.journey.planText.contains("Beginner"))
    XCTAssertFalse(flow.planWords.contains("Not doing"))
    flow.notDoing.wrappedValue = "New side projects\nWork after 8 pm"
    XCTAssertTrue(flow.planWords.hasSuffix("Not doing this season: New side projects; Work after 8 pm"))
  }

  func testNotSendingIsRememberedUntilTheWordsChange() {
    let (flow, _) = reading("piano\ngym", approved: false)
    flow.advance(); flow.skipCoach()
    XCTAssertEqual(flow.journey.goals.count, 2)
    flow.back(); flow.advance()
    XCTAssertNil(flow.pendingPreview)
    flow.back()
    flow.journey.ramble += "\nexams"
    flow.advance()
    XCTAssertNotNil(flow.pendingPreview)
  }

  func testAGoalAddedAfterThePlanGetsItsOwn() {
    let flow = planned()
    flow.journey.milestones[0].title = "My own milestone"
    let before = flow.journey.milestones
    while flow.journey.step != .dream { flow.back() }
    flow.journey.ramble += ". Read ten books"
    while flow.journey.step != .goals { flow.advance() }
    let new = flow.journey.goals.last!
    XCTAssertEqual(new.title, "Read ten books")
    XCTAssertFalse(flow.journey.milestones(for: new.id).isEmpty)
    XCTAssertEqual(flow.journey.milestones.filter { $0.goalID != new.id }, before)
  }

  func testAGoalLineChangedAfterTheStarterPlanReplacesTheOldGoal() throws {
    let (flow, _) = reading("Pass my exam\nRun a 10k", ai: false, [])
    while flow.journey.step != .goals { flow.advance() }
    let run = flow.journey.goals.last!
    let kept = flow.journey.milestones(for: run.id)
    while flow.journey.step != .dream { flow.back() }
    flow.journey.ramble = "Pass my economics exam\nRun a 10k"
    while flow.journey.step != .goals { flow.advance() }
    XCTAssertEqual(Set(flow.journey.goals.map(\.title)), ["Pass my economics exam", "Run a 10k"])
    XCTAssertEqual(flow.journey.milestones(for: run.id), kept)
  }

  func testADraftFromAnOlderVersionIsReadAgain() async throws {
    let (flow, sent) = reading("piano\ngym", ai: false, [reply(["Learn to play the piano", "Go to the gym"])])
    flow.advance()
    flow.journey.readText = nil
    for i in flow.journey.goals.indices { flow.journey.goals[i].heard = nil }
    store.updateSettings { $0.ai.enabled = true }
    flow.enter(.questions); await settle(flow)
    XCTAssertEqual(sent().count, 1)
    XCTAssertEqual(flow.journey.goals.map(\.title), ["Learn to play the piano", "Go to the gym"])
  }
}
